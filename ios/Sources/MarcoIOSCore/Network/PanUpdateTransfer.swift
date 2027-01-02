// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation

private final class PanRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" && request.url?.host == response.url?.host &&
                          request.url?.port == response.url?.port ? request : nil)
    }
}

/// Short lived, one authorized share and one cookie jar per attempt. No video transcoding.
final class PanUpdateTransfer {
    typealias Row = [String: Any]
    static let directory = "/MarcoMovie更新包"
    private let share: UpdateChannels.Share
    private let testProgress: (@Sendable (String) -> Void)?
    private let session: URLSession
    private let library: PersonalNetdiskLibrary
    private let failed = MarcoError.networkFailure("网盘暂未返回可校验的更新包")
    private var jar: [String:String]
    private var stale = [String]()
    private var token = ""
    private var cookie: String { NetdiskService.formatCookieHeader(jar) }
    init(share: UpdateChannels.Share, credential: String, storage: IOSStorageManager, configuration: URLSessionConfiguration,
         testProgress: (@Sendable (String) -> Void)? = nil) {
        self.testProgress = testProgress
        self.share = share
        jar = NetdiskSessionValidator.parseCookiePairs(NetdiskSessionValidator.extractCookieHeader(
            driveKey: share.provider, credential: credential))
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration, delegate: PanRedirect(), delegateQueue: nil)
        library = PersonalNetdiskLibrary(storage: storage, session: session)
    }
    deinit { session.invalidateAndCancel() }
    static func older(_ name: String, than entry: String) -> Bool {
        let pattern = #"^MarcoMovie-([0-9]+(?:\.[0-9]+){1,3})-ios(?:14|-iphone-ipad)?-unsigned(?:-ota\.zip|\.ipa|\.zip)\z"#
        guard name.range(of: pattern, options: .regularExpression) != nil,
              let prior = name.split(separator: "-").dropFirst().first,
              let current = entry.split(separator: "-").dropFirst().first else { return false }
        return prior.compare(String(current), options: .numeric) == .orderedAscending
    }
    private func matches(_ name: String) -> Bool {
        let stem = String(share.entry.dropLast(4))
        return [stem + "-ota.zip", stem + ".zip", share.entry + ".zip"].contains(name)
    }
    private func str(_ x: Any?) -> String { (x as? String) ?? (x as? NSNumber)?.stringValue ?? "" }
    private func rows(_ obj: Row) -> [Row] { obj["list"] as? [Row] ?? [] }
    private func form(_ dict: [String:String]) -> String {
        dict.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }.joined(separator: "&")
    }
    private func request(_ path: String, _ args: [String:String] = [:], body: Row? = nil, html: Bool = false) async throws -> Row {
        try Task.checkCancellation()
        let quark = share.provider == "quark"
        let base = quark ? "https://drive-pc.quark.cn/1/clouddrive" : "https://pan.baidu.com"
        var params = quark ? ["pr":"ucpro","fr":"pc"] : ["web":"1","clienttype":"0","channel":"chunlei"]
        params.merge(args) { _,v in v }
        guard let url = URL(string: base + path + "?" + form(params)) else { throw failed }
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue(quark ? "https://pan.quark.cn/" : share.shareUrl.absoluteString, forHTTPHeaderField: "Referer")
        req.setValue(quark ? "https://pan.quark.cn" : base, forHTTPHeaderField: "Origin")
        req.setValue(quark ? QuarkDriveClient.electronUserAgent : "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpMethod = "POST"
            req.setValue(quark ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            if quark { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
            else { req.httpBody = Data(form(body.mapValues { str($0) }).utf8) }
        }
        let (data, response) = try await session.marcoData(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw failed }
        jar.merge(NetdiskService.extractSetCookies(from: http, for: url)) { _,v in v }
        if html { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? Row else { throw failed }
        if quark {
            guard ["","0","200"].contains(str(obj["code"])),
                  ["","200","0"].contains(str(obj["status"])), let payload = obj["data"] as? Row else { throw failed }
            return payload
        }
        guard str(obj["errno"]) == "0" else { throw failed }
        return obj
    }
    func transfer() async throws -> (url: URL, policy: NetdiskHeaderPolicy) {
        guard !jar.isEmpty else { throw failed }
        if share.provider == "quark" { return try await quark() }
        return try await baidu()
    }
    private func directoryRow(_ item: Row) -> Bool { (item["dir"] as? Bool) == true || str(item["file_type"]) == "0" }
    private func contents(_ id: String) async throws -> [Row] {
        var items = [Row]()
        for page in 1...30 {
            let list = rows(try await request("/file/sort", ["pdir_fid":id,"_page":String(page),"_size":"100","_fetch_total":"1","_sort":"file_type:asc,updated_at:desc"]))
            items += list
            if list.count < 100 { break }
        }
        return items
    }
    private func quark() async throws -> (URL, NetdiskHeaderPolicy) {
        let id = share.shareUrl.lastPathComponent
        let auth = try await request("/share/sharepage/token", body: ["pwd_id":id,"passcode":share.passcode])
        let key = str(auth["stoken"])
        guard !key.isEmpty else { throw failed }
        var parents = ["0"], parent = "0"
        var candidate: Row?
        while !parents.isEmpty {
            parent = parents.removeFirst()
            let list = rows(try await request("/share/sharepage/detail", ["pwd_id":id,"stoken":key,"pdir_fid":parent,
                  "force":"0","_page":"1","_size":"100","_fetch_banner":"0","_fetch_share":"0","_fetch_total":"1"]))
            candidate = list.first { !directoryRow($0) && matches(str($0["file_name"])) }
            if candidate != nil { break }
            if parent == "0" { parents += list.filter(directoryRow).map { str($0["fid"]) }.filter { !$0.isEmpty && $0 != "0" }.prefix(5) }
        }
        guard let item = candidate, !str(item["fid"]).isEmpty, !str(item["share_fid_token"]).isEmpty else { throw failed }
        let folder = testProgress == nil ? String(Self.directory.dropFirst()) : "MarcoMovie更新测试"
        let root = try await contents("0")
        var target = str(root.first { directoryRow($0) && str($0["file_name"]) == folder }?["fid"])
        if target.isEmpty {
            let created = try await request("/file", body: ["pdir_fid":"0","file_name":folder,"dir_path":"","dir_init_lock":false])
            target = str(created["fid"])
        }
        guard !target.isEmpty, target != "0" else { throw failed }
        let before = try await contents(target)
        let filename = str(item["file_name"])
        let prior = before.first { !directoryRow($0) && str($0["file_name"]) == filename }
        var owned = str(prior?["fid"])
        testProgress?(owned.isEmpty ? "正在转存到 /MarcoMovie更新测试" : "已找到同名转存包，复用网盘文件")
        if owned.isEmpty {
            var saved = try await request("/share/sharepage/save", body: [
                "fid_list":[str(item["fid"])],"fid_token_list":[str(item["share_fid_token"])],
                "to_pdir_fid":target,"pwd_id":id,"stoken":key,"pdir_fid":parent,"scene":"link"])
            let task = str(saved["task_id"])
            for n in 0..<12 {
                if let info = saved["save_as"] as? Row, let ids = info["save_as_top_fids"] as? [Any],
                   let first = ids.first { owned = str(first); break }
                if task.isEmpty || str(saved["status"]) == "2" { break }
                try await Task.sleep(nanoseconds: 400_000_000)
                saved = try await request("/task", ["task_id":task, "retry_index":String(n)])
            }
            if owned.isEmpty {
                let after = try await contents(target)
                owned = str(after.first { !directoryRow($0) && str($0["file_name"]) == filename }?["fid"])
            }
        }
        guard !owned.isEmpty else { throw failed }
        stale = before.filter { !directoryRow($0) && Self.older(str($0["file_name"]), than: share.entry) }
            .map { str($0["fid"]) }.filter { !$0.isEmpty && $0 != owned }
        testProgress?("正在获取夸克原文件下载地址")
        return try await library.resolveQuarkFile(cookie: cookie, fid: owned, archive: true)
    }

    private func baidu() async throws -> (URL, NetdiskHeaderPolicy) {
        let id = share.shareUrl.lastPathComponent
        let short = id.hasPrefix("1") ? String(id.dropFirst()) : id
        _ = try await request("/s/" + id, html: true)
        if !share.passcode.isEmpty {
            let verify = try await request("/share/verify", ["surl":short,"t":String(Int(Date().timeIntervalSince1970*1000))],
                                           body: ["pwd":share.passcode,"vcode":"","vcode_str":""])
            if let sk = verify["randsk"] as? String, !sk.isEmpty { jar["BDCLND"] = sk }
        }
        let listing = try await request("/share/list", ["root":"1","page":"1","num":"100","shorturl":short,
                                                       "desc":"1","showempty":"0","order":"time","view_mode":"1"])
        guard let item = rows(listing).first(where: { str($0["isdir"]) == "0" && matches(str($0["server_filename"])) }),
              !str(listing["uk"]).isEmpty, !str(listing["share_id"]).isEmpty, !str(item["fs_id"]).isEmpty else { throw failed }
        let meta = try await request("/api/gettemplatevariable", ["fields":"[\"bdstoken\",\"uk\"]"])
        token = str((meta["result"] as? Row)?["bdstoken"] ?? meta["bdstoken"])
        guard !token.isEmpty else { throw failed }
        let dir = Self.directory
        let params = ["dir":dir,"order":"time","desc":"1","start":"0","limit":"1000","showempty":"0"]
        let before: [Row]
        do { before = rows(try await request("/api/list", params)) }
        catch {
            _ = try await request("/api/create", ["a":"commit","app_id":"250528","bdstoken":token],
                                  body: ["path":dir,"isdir":"1","block_list":"[]"])
            before = []
        }
        let file = dir + "/" + str(item["server_filename"])
        var owned = str(before.first { str($0["path"]) == file }?["fs_id"])
        if owned.isEmpty {
            _ = try await request("/share/transfer", ["app_id":"250528","bdstoken":token,"from":str(listing["uk"]),
                     "shareid":str(listing["share_id"]),"ondup":"fail","async":"0"],
                     body: ["path":dir,"fsidlist":"[" + str(item["fs_id"]) + "]"])
            for _ in 0..<6 {
                let after = rows(try await request("/api/list", params))
                owned = str(after.first { str($0["path"]) == file }?["fs_id"])
                if !owned.isEmpty { break }
                try await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        guard !owned.isEmpty else { throw failed }
        for row in before where str(row["isdir"]) == "0" {
            let name = str(row["server_filename"])
            if Self.older(name, than: share.entry), str(row["path"]) == dir + "/" + name,
               str(row["fs_id"]) != owned { stale.append(dir + "/" + name) }
        }
        return try await library.resolveBaiduFile(cookie: cookie, fsId: owned, path: file, archive: true)
    }

    // Commit remote housekeeping only after local integrity verification.
    func pruneVerified() async {
        guard testProgress == nil else { return }
        guard !stale.isEmpty, !Task.isCancelled else { return }
        if share.provider == "quark" {
            _ = try? await request("/file/delete", body: ["action_type":2,"filelist":stale,"exclude_fids":[String]()])
        } else if let paths = try? JSONEncoder().encode(stale) {
            _ = try? await request("/api/filemanager", ["opera":"delete","async":"0","app_id":"250528","bdstoken":token],
                                   body: ["filelist":String(decoding: paths, as: UTF8.self)])
        }
    }
}
