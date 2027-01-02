// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct UpdateChannels: Codable, Hashable, Sendable {
    public struct Share: Codable, Hashable, Sendable {
        public let provider: String
        let shareUrl: URL
        let passcode: String
        let entry: String
    }
    public let size: Int64
    let file: String
    let sponsorUrl: URL?
    let panShares: [Share]

    public var isIos14Package: Bool { file.hasSuffix("-ios14-unsigned.ipa") }
    public var offersSponsor: Bool { sponsorUrl != nil }
    public var hasDownloadSource: Bool { offersSponsor || !panShares.isEmpty }
    public var providers: [String] {
        panShares.contains { $0.provider == "baidu" } ? ["quark", "baidu"] : ["quark"]
    }
    public var title: String { providers.count > 1 ? "夸克 / 百度网盘极速更新" : "夸克网盘极速更新" }
    /// An explicit drive choice cannot silently switch to a different source.
    public func selectingDrive(_ key: String) -> Self? {
        guard providers.contains(key), let share = panShares.first(where: { $0.provider == key && $0.entry == file }) else { return nil }
        return Self(size: size, file: file, sponsorUrl: nil, panShares: [share])
    }

    public func needsGuide(loggedIn: Set<String>, hasSponsor: Bool) -> Bool {
        !panShares.isEmpty && !(hasSponsor && sponsorUrl != nil) &&
            !panShares.contains { loggedIn.contains($0.provider) }
    }
    static func parse(_ root: [String:Any], asset: [String:Any]?, version: String,
                      url: String, compat: Bool) throws -> Self? {
        let package = asset ?? root
        let names = AppUpdateService.expectedIosAssetNames(version: version, preferIos14: compat)
        let actual = URL(string: url)?.lastPathComponent ?? ""
        if actual.hasSuffix(".ipa") && actual.hasSuffix("-ios14-unsigned.ipa") != compat {
            throw MarcoError.invalidFormat("清单未提供当前系统的安装包")
        }
        guard let size = (package["size"] as? NSNumber)?.int64Value, size > 0, size <= 2_147_483_648 else {
            if package["panShares"] != nil || package["sponsorUrl"] != nil {
                throw MarcoError.invalidFormat("缺少安装包大小")
            }
            return nil
        }
        guard version.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}\z"#, options: .regularExpression) != nil
        else { throw MarcoError.invalidFormat("更新版本格式错误") }
        let file = names.contains(actual) ? actual : names[0]
        var sponsor: URL?
        if let source = (package["sponsorUrl"] ?? root["sponsorUrl"]) as? String,
           var parts = URLComponents(string: source), let original = parts.url,
           AppUpdateService.isTrustedAssetUrl(original), original.host?.lowercased() == "marcotv.wlj9919.top",
           parts.percentEncodedPath == "/movie/api/ota-download" {
            parts.queryItems = [URLQueryItem(name: "platform", value: "ios"),
                                URLQueryItem(name: "version", value: version),
                                URLQueryItem(name: "file", value: file)]
            sponsor = parts.url
        }
        let rows = (package["panShares"] ?? root["panShares"]) as? [[String:Any]] ?? []
        var shares = [Share]()
        for key in ["quark","baidu"] {
            for row in rows where row["provider"] as? String == key {
                guard row["archive"] as? String == "zip", row["entry"] as? String == file,
                      let raw = row["shareUrl"] as? String, let link = URL(string: raw),
                      link.scheme == "https", link.user == nil, link.password == nil,
                      link.port == nil || link.port == 443,
                      link.host == (key == "quark" ? "pan.quark.cn" : "pan.baidu.com"),
                      link.path.range(of: #"^/s/[a-zA-Z0-9_-]+/?$"#, options: .regularExpression) != nil else { continue }
                let pin = row["passcode"] as? String ?? ""
                let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems
                let pwd = query?.first(where: { $0.name == "pwd" })?.value
                shares.append(Share(provider: key, shareUrl: link, passcode: pin.isEmpty ? pwd ?? "" : pin, entry: file))
                break
            }
        }
        return Self(size: size, file: file, sponsorUrl: sponsor, panShares: shares)
    }
}

/// Narrow reader for publish_ota_channels.py output. No path supplied by the archive is ever opened.
enum StoredIPA {
    static func extract(_ archive: URL, to output: URL, file: String, size: Int64, digest: String) throws {
        let bad = MarcoError.invalidFormat("更新压缩包结构、大小或 SHA-256 不符")
        let bytes = try Data(contentsOf: archive, options: .alwaysMapped)
        let end = bytes.count - 22
        guard size > 0, size <= 2_147_483_648, end >= 46, bytes.count <= Int(size) + 2_097_152,
              file.hasSuffix(".ipa"), !file.contains("/"), !file.contains("\\") else { throw bad }
        func word(_ p: Int) -> Int { Int(bytes[p]) | Int(bytes[p+1]) << 8 }
        func long(_ p: Int) -> Int { word(p) | word(p+2) << 16 }
        let count = word(end+10)
        var p = long(end+16)
        guard long(end) == 0x06054b50, long(end+4) == 0, word(end+8) == count, (1...16).contains(count),
              word(end+20) == 0, p + long(end+12) == end else { throw bad }
        let directory = p
        var start: Int?
        var cursor = 0
        for _ in 0..<count {
            guard p+46 <= end, long(p) == 0x02014b50, word(p+8) & ~0x800 == 0,
                  word(p+10) == 0, long(p+20) == long(p+24), word(p+34) == 0,
                  word(p+40) & 0xf000 != 0xa000 else { throw bad }
            let n = word(p+28), off = long(p+42), len = long(p+24)
            let next = p+46+n+word(p+30)+word(p+32)
            guard next <= end, off == cursor, off+30+n <= directory, long(off) == 0x04034b50,
                  word(off+6) == word(p+8), word(off+8) == 0, long(off+14) == long(p+16),
                  long(off+18) == len, long(off+22) == len, word(off+26) == n,
                  bytes[(off+30)..<(off+30+n)] == bytes[(p+46)..<(p+46+n)],
                  let name = String(data: bytes[(p+46)..<(p+46+n)], encoding: .utf8),
                  !name.isEmpty, !name.contains(".."), !name.contains("/"), !name.contains("\\"),
                  !name.contains(":"), !name.contains("\0") else { throw bad }
            let payload = off + 30 + n + word(off+28)
            cursor = payload + len
            guard cursor <= directory else { throw bad }
            if name == file {
                guard start == nil, len == Int(size) else { throw bad }
                start = payload
            } else if !name.hasSuffix(".txt") || len > 1_048_576 { throw bad }
            p = next
        }
        guard let start, p == end, cursor == directory else { throw bad }
        let fm = FileManager.default
        let tmp = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw bad }
        let handle = try FileHandle(forWritingTo: tmp)
        do {
            defer { try? handle.close() }
            for offset in stride(from: 0, to: Int(size), by: 262144) {
                try Task.checkCancellation()
                try handle.write(contentsOf: bytes[(start+offset)..<(start+min(Int(size),offset+262144))])
            }
        }
        guard try AppUpdateService.verifySha256(fileUrl: tmp, expectedHex: digest) else { throw bad }
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: tmp, to: output)
    }
}
