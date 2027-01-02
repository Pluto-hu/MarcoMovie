// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
#if MARCO_OTA_TEST || (SWIFT_PACKAGE && DEBUG)
import CryptoKit
import Foundation

extension UpdateLab {
    /// No external picker, file provider, account, or installable app is required for this run.
    public static func simulateBuiltIn(compat: Bool = AppUpdateService.prefersIos14CompatPackage(),
                                       event: @escaping @Sendable (String) -> Void) async throws {
        let lab = try UpdateLab(share: "https://pan.quark.cn/s/offline", compat: compat)
        guard let channels = lab.release.channels else { throw URLError(.badURL) }
        let filename = lab.file
        var payload = Data()
        for block in 0..<33 {
            try Task.checkCancellation()
            payload.append(Data(repeating: UInt8(block), count: 65_536))
        }
        var fixture = lab.release
        fixture.sha256 = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        fixture.channels = UpdateChannels(size: Int64(payload.count), file: filename,
                                           sponsorUrl: channels.sponsorUrl, panShares: channels.panShares)
        let zip = MarcoZipArchiveReader.makeStoredZip(entries: [filename: payload])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: archive) }
        try zip.write(to: archive, options: .atomic)
        try await UpdateLab(fixture: fixture).simulate(archive: archive, event: event)
    }

    /// Use a private session at the transport boundary. Parsing, transfer, routing, file I/O,
    /// signature validation and package verification all run through the real client.
    public func simulate(archive: URL, event: @escaping @Sendable (String) -> Void) async throws {
        guard hasShare, let package = release.channels else { throw MarcoError.invalidFormat("缺少模拟清单") }
        let access = archive.startAccessingSecurityScopedResource()
        defer { if access { archive.stopAccessingSecurityScopedResource() } }
        let id = UUID().uuidString
        let root = Self.directory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let ipa = root.appendingPathComponent(file)
        try StoredIPA.extract(archive, to: ipa, file: file, size: package.size, digest: release.sha256)
        event("本机 ZIP · 解包与 SHA-256 通过")

        let suite = "MarcoMovie.OTA.Replay." + id
        guard let defaults = UserDefaults(suiteName: suite) else { throw URLError(.cannotCreateFile) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = InMemoryKeychainStore(initial: [
            NetdiskProvider.quark.keychainKey: Data(("__pus=simulation_" + id).utf8)
        ])
        let local = IOSStorageManager(storageDirectory: root, keychain: keychain, defaults: defaults, documentsDirectory: root)
        defer { local.flushPendingDiskWrites() }
        let passes = try Self.replayPasses()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReplayProtocol.self]
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = AppUpdateService(session: session)
        let cases: [(Route, String, [String])] = [
            (.sponsor, "赞助直连 200", ["direct"]),
            (.drive, "夸克转存、下载和解包", ["save", "zip"]),
            (.automatic, "直连 403 → 夸克", ["403", "save", "zip"]),
            (.automatic, "夸克坏包被拦截，停止下载", ["403", "save", "bad"]),
            (.resume, "赞助镜像续传 206 + 206", ["prefix", "resume"])
        ]
        for (route, label, expected) in cases {
            try Task.checkCancellation()
            let fixture = ReplayFixture(ipa: ipa, archive: archive, direct: route == .sponsor || route == .resume, corrupt: expected.contains("bad"))
            try ReplayProtocol.slot.mount(fixture)
            defer { ReplayProtocol.slot.unmount() }
            do {
                _ = try await run(route, service: service, storage: local, passes: passes, event: { _ in }, progress: { _ in })
                if expected.contains("bad") { throw MarcoError.networkFailure("错误接受了损坏的更新包") }
            } catch MarcoError.invalidFormat(let reason) where expected.contains("bad") && reason.contains("SHA-256") {
                // The synthetic corrupt response must fail verification with no further requests.
            }
            guard fixture.matches(expected) else { throw MarcoError.invalidFormat(label + " · 模拟路径不符") }
            event("✓ " + label)
        }
    }

    private static func replayPasses() throws -> DevicePasses {
        let key = Curve25519.Signing.PrivateKey()
        let local = DevicePasses(keychain: InMemoryKeychainStore(), publicKey: key.publicKey.rawRepresentation)
        let payload = Data(#"{"v":1,"id":"offline","iat":1,"exp":0,"max_dev":2,"plat":"ios","tag":"本机模拟"}"#.utf8)
        func encode(_ bytes: Data) -> String {
            bytes.base64EncodedString().replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        }
        let sig = try key.signature(for: Data("marco-sponsor-ota-v1:".utf8) + payload)
        try local.activate("MMSPON1." + encode(payload) + "." + encode(sig))
        return local
    }
}

// Only attached to the ephemeral session above and its downloader copies. Never register globally.
private final class ReplayProtocol: URLProtocol, @unchecked Sendable {
    final class Slot: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ReplayFixture?
        func mount(_ fixture: ReplayFixture) throws {
            lock.lock(); defer { lock.unlock() }
            guard value == nil else { throw MarcoError.invalidFormat("已有本机模拟在运行") }
            value = fixture
        }
        func unmount() { lock.lock(); value = nil; lock.unlock() }
        func current() -> ReplayFixture? { lock.lock(); defer { lock.unlock() }; return value }
    }
    static let slot = Slot()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            guard let fixture = Self.slot.current(), let url = request.url else { throw URLError(.cancelled) }
            let (code, fields, data) = try fixture.reply(request, url: url)
            var headers = fields
            headers["Content-Length"] = String(data.count)
            guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for offset in stride(from: data.startIndex, to: data.endIndex, by: 524_288) {
                client?.urlProtocol(self, didLoad: data.subdata(in: offset..<min(offset + 524_288, data.endIndex)))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

private final class ReplayFixture {
    private let ipa: URL, archive: URL
    private let direct: Bool, corrupt: Bool
    private let lock = NSLock()
    private var steps = [String]()
    init(ipa: URL, archive: URL, direct: Bool, corrupt: Bool) {
        self.ipa = ipa
        self.archive = archive
        self.direct = direct
        self.corrupt = corrupt
    }
    func matches(_ expected: [String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return steps == expected
    }
    func reply(_ request: URLRequest, url: URL) throws -> (Int, [String:String], Data) {
        lock.lock(); defer { lock.unlock() }
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let device = request.value(forHTTPHeaderField: "X-Device-Hash")
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        let unexpected = URLError(.badServerResponse)
        if url.host == "marcotv.wlj9919.top" {
            guard auth?.hasPrefix("Bearer MMSPON1.") == true, device?.count == 64, cookie == nil else { throw unexpected }
            if !direct { steps.append("403"); return (403, [:], Data()) }
            let bytes = try Data(contentsOf: ipa, options: .alwaysMapped)
            let n = min(1_048_576, bytes.count / 2)
            guard let range = request.value(forHTTPHeaderField: "Range") else {
                steps.append("direct")
                return (200, [:], bytes)
            }
            if range == "bytes=0-\(n - 1)" {
                steps.append("prefix")
                return (206, ["Content-Range":"bytes 0-\(n - 1)/\(bytes.count)"], bytes.prefix(n))
            }
            guard range == "bytes=\(n)-" else { throw unexpected }
            steps.append("resume")
            return (206, ["Content-Range":"bytes \(n)-\(bytes.count - 1)/\(bytes.count)"], bytes.dropFirst(n))
        }
        guard url.host == "drive-pc.quark.cn", auth == nil, device == nil else { throw unexpected }
        let body: Any
        switch url.lastPathComponent {
        case "token": body = ["stoken":"offline"]
        case "detail":
            let name = ipa.deletingPathExtension().lastPathComponent + "-ota.zip"
            body = ["list":[["fid":"item","file_name":name,"share_fid_token":"local"]]]
        case "sort":
            if url.query?.contains("pdir_fid=0") == true {
                body = ["list":[["fid":"test","dir":true,"file_name":"MarcoMovie更新测试"]]] as [String:Any]
            } else {
                guard url.query?.contains("pdir_fid=test") == true else { throw unexpected }
                body = ["list":[String]()]
            }
        case "save":
            steps.append("save")
            body = ["save_as":["save_as_top_fids":["new"]]]
        case "download": body = [["download_url":"https://drive-pc.quark.cn/replay.zip"]]
        case "replay.zip":
            if corrupt { steps.append("bad"); return (200, [:], Data("bad".utf8)) }
            steps.append("zip")
            return (200, [:], try Data(contentsOf: archive, options: .alwaysMapped))
        default: steps.append("unexpected"); throw unexpected
        }
        return (200, [:], try JSONSerialization.data(withJSONObject: ["code":0,"status":200,"data":body] as [String:Any]))
    }
}
#endif
