// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
#if MARCO_OTA_TEST || (SWIFT_PACKAGE && DEBUG)
import Foundation

/// Private to the test build. Pin the existing public release independently of the live update feed.
/// No URL pasted by a tester can replace the gateway, download host, file name, size or digest.
public struct UpdateLab: Sendable {
    public enum Route: String, CaseIterable, Sendable {
        case drive = "夸克转存与下载"
        case sponsor = "赞助镜像直连"
        case automatic = "自动降级"
        case resume = "赞助镜像断点续传"
    }
    public let release: AppUpdateRelease
    public var file: String { release.channels?.file ?? "" }
    public var hasShare: Bool { release.channels?.selectingDrive("quark") != nil }

    public init(share: String = "", passcode: String = "",
                compat: Bool = AppUpdateService.prefersIos14CompatPackage()) throws {
        let version = "0.9.4"
        let name = AppUpdateService.expectedIosAssetNames(version: version, preferIos14: compat)[0]
        let digest = compat ? "fe3d59bb51c0b868c5bc7d8f837d76f548e2d55841b521acf6bef381a8a10773"
                            : "eeae37c16e166baea38e713350ca4184462343c95eb2ae24a54c14e4b5db78bb"
        let link = share.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = passcode.trimmingCharacters(in: .whitespacesAndNewlines)
        let row = ["provider":"quark", "shareUrl":link, "passcode":pin, "archive":"zip", "entry":name]
        let manifest: [String:Any] = [
            "platform":"ios", "versionName":version, "size":compat ? 70_962_087 : 68_403_460,
            "sha256":digest,
            "sponsorUrl":"https://marcotv.wlj9919.top/movie/api/ota-download",
            "panShares":link.isEmpty ? [] : [row]
        ]
        release = try AppUpdateService.parseReleaseJson(JSONSerialization.data(withJSONObject: manifest),
                                                        preferIos14: compat)
        guard release.channels?.offersSponsor == true,
              link.isEmpty || hasShare else { throw MarcoError.invalidFormat("请填写夸克分享链接") }
    }

    // Only compiled into the OTA lab and the Swift package test build.
    init(fixture: AppUpdateRelease) { release = fixture }

    public static var directory: URL {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("MarcoMovie-OTA-Test", isDirectory: true)
    }

    public static func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    public func checkArchive(_ archive: URL) async throws {
        guard let target = release.channels else { throw MarcoError.invalidFormat("缺少校验信息") }
        let access = archive.startAccessingSecurityScopedResource()
        defer { if access { archive.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let output = Self.directory.appendingPathComponent(UUID().uuidString + ".ipa")
        defer { try? FileManager.default.removeItem(at: output) }
        try StoredIPA.extract(archive, to: output, file: file, size: target.size, digest: release.sha256)
    }

    public func run(_ route: Route, service: AppUpdateService, storage: IOSStorageManager,
                    passes: DevicePasses = .shared,
                    event: @escaping @Sendable (String) -> Void,
                    progress: @escaping @Sendable (UpdateDownloadProgress) -> Void) async throws -> String {
        guard let package = release.channels else {
            throw MarcoError.invalidFormat("测试包配置错误")
        }
        var selected = release
        let logged = NetdiskSessionValidator.isUsable(driveKey: "quark", credential: storage.netdiskCredential(for: "quark"))
        switch route {
        case .drive:
            guard logged, let drive = package.selectingDrive("quark") else {
                throw MarcoError.invalidFormat("需要夸克登录和分享链接")
            }
            selected.channels = drive
        case .sponsor, .resume:
            guard passes.currentSponsor != nil else { throw MarcoError.invalidFormat("需要有效赞助密钥") }
            selected.channels = UpdateChannels(size: package.size, file: file, sponsorUrl: package.sponsorUrl,
                                               panShares: [])
        case .automatic:
            guard passes.currentSponsor != nil, logged, hasShare else {
                throw MarcoError.invalidFormat("请准备有效的赞助密钥、夸克登录和分享链接")
            }
        }
        // Every run starts empty, including fallbacks. Never use Documents/Updates or return
        // this file to the install / signing actions.
        let folder = Self.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let trace = Trace()
        if route == .resume {
            let length = min(1_048_576, package.size / 2)
            guard length > 0 else { throw MarcoError.invalidFormat("测试包过小") }
            guard let sponsor = package.sponsorUrl else { throw MarcoError.invalidFormat("缺少赞助镜像地址") }
            event("赞助镜像 · 读取第一段 \(length) 字节")
            var request = URLRequest(url: sponsor, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.allHTTPHeaderFields = try passes.sponsorHeaders()
            request.httpShouldHandleCookies = false
            request.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (prefix, http) = try await service.probe(request)
            event("第一段 HTTP \(http.statusCode)")
            guard http.statusCode == 206, Int64(prefix.count) == length,
                  http.value(forHTTPHeaderField: "Content-Range") == "bytes 0-\(length-1)/\(package.size)" else {
                throw MarcoError.invalidFormat("首段未返回正确的 HTTP 206")
            }
            let part = AppUpdateService.deterministicPartUrl(in: folder, fileName: file, expectedSha: release.sha256)
            try prefix.write(to: part, options: .atomic)
        }

        let output = try await service.downloadRouted(selected, to: folder, storage: storage, passes: passes,
            strict: route != .automatic,
            onResponse: { code, offset in
                trace.response(code, offset)
                event(offset > 0 ? "HTTP \(code) · 请求偏移 \(offset) 字节" : "HTTP \(code)")
            }, testProgress: event, onChannel: { stage in
                trace.stage(stage)
                event(stage)
            }, onProgress: progress)
        try Task.checkCancellation()
        event("核对 \(package.size) 字节和 SHA-256")
        guard AppUpdateService.fileByteSize(at: output) == package.size,
              try AppUpdateService.verifySha256(fileUrl: output, expectedHex: release.sha256) else {
            throw MarcoError.invalidFormat("安装包大小或 SHA-256 不符")
        }
        return try trace.result(route)
    }

    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var sources = [String]()
        private var resumed = false
        private var received = false
        func stage(_ name: String) {
            lock.lock(); defer { lock.unlock() }
            if name.contains("解包") { return }
            sources.append(name.contains("夸克") ? "夸克" : "赞助镜像")
            received = false
        }
        func response(_ code: Int, _ offset: Int64) {
            lock.lock(); defer { lock.unlock() }
            received = code == 200 || code == 206
            resumed = code == 206 && offset > 0
        }
        func result(_ route: Route) throws -> String {
            lock.lock(); defer { lock.unlock() }
            guard received, !sources.isEmpty else { throw MarcoError.networkFailure("未记录到有效下载响应") }
            if route == .resume && !resumed { throw MarcoError.networkFailure("服务器重新发送了整个文件，未完成续传") }
            let path = sources.joined(separator: " → ")
            if route == .automatic && sources.count == 1 { return "\(path) · 下载成功，未触发降级" }
            return "\(path) · \(route == .resume ? "续传" : "下载")及校验通过"
        }
    }
}
#endif
