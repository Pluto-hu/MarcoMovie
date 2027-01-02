// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension AppUpdateService {
    static func cleanRedirect(_ request: URLRequest, from: URL?) -> URLRequest {
        var result = request
        guard let target = request.url,
              target.host?.lowercased() == from?.host?.lowercased(), target.scheme == "https",
              target.user == nil, target.password == nil, target.port == nil || target.port == 443 else {
            for h in ["Cookie","Authorization","X-Device-Hash","Proxy-Authorization"] { result.setValue(nil, forHTTPHeaderField: h) }
            return result
        }
        return result
    }
    private func acceleratedFile(_ url: URL, headers: [String:String], path: URL, maxSize: Int64,
                                 onResponse: (@Sendable (Int, Int64) -> Void)?,
                                 progress: (@Sendable (UpdateDownloadProgress) -> Void)?) async throws {
        guard url.scheme == "https", url.user == nil, url.password == nil else { throw URLError(.badURL) }
        let fm = FileManager.default
        for attempt in 0..<4 {
            try Task.checkCancellation()
            if Self.fileByteSize(at: path) >= maxSize { try? fm.removeItem(at: path) }
            let cfg = session.configuration
            cfg.httpShouldSetCookies = false
            cfg.urlCache = nil
            cfg.httpCookieStorage = nil
            cfg.timeoutIntervalForResource = 1800
            let result = try await Self.downloadResumableSegment(url: url, partUrl: path,
                existingBytes: Self.fileByteSize(at: path), configuration: cfg, headers: headers, limit: maxSize,
                requestTimeout: 25, stallTimeout: 20, onResponse: onResponse, onProgress: progress)
            switch result {
            case .completed(let written, let total):
                if total <= 0 || written >= total { return }
            case .rangeNotSatisfiable, .restartFromZero: try? fm.removeItem(at: path)
            case .nonRetryableFailure(_, let error): throw error
            case .retryableFailure(_, _, _, let error):
                if attempt >= 2 { throw error }
                try await Task.sleep(nanoseconds: 350_000_000)
            }
        }
        throw URLError(.cannotLoadFromNetwork)
    }

    public func downloadUpdate(_ release: AppUpdateRelease, to directory: URL, storage: IOSStorageManager,
                               passes: DevicePasses = .shared,
                               onChannel: (@Sendable (String) -> Void)? = nil,
                               onProgress: (@Sendable (UpdateDownloadProgress) -> Void)? = nil) async throws -> URL {
        try await downloadRouted(release, to: directory, storage: storage, passes: passes,
                                 onChannel: onChannel, onProgress: onProgress)
    }

    func downloadRouted(_ release: AppUpdateRelease, to directory: URL, storage: IOSStorageManager,
                        passes: DevicePasses, strict: Bool = false,
                        onResponse: (@Sendable (Int, Int64) -> Void)? = nil,
                        testProgress: (@Sendable (String) -> Void)? = nil,
                        onChannel: (@Sendable (String) -> Void)?,
                        onProgress: (@Sendable (UpdateDownloadProgress) -> Void)?) async throws -> URL {
        guard let route = release.channels, route.hasDownloadSource else {
            throw MarcoError.invalidFormat("当前版本尚未提供网盘或赞助镜像更新包")
        }
        let sha = release.sha256
        let compat = route.file.hasSuffix("-ios14-unsigned.ipa")
        guard sha.range(of: #"^[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              route.file.range(of: #"^MarcoMovie-[A-Za-z0-9._-]+-unsigned\.ipa\z"#, options: .regularExpression) != nil,
              Self.expectedIosAssetNames(version: release.version, preferIos14: compat).contains(route.file),
              route.size > 0, route.size <= 2_147_483_648 else { throw MarcoError.invalidFormat("更新清单不完整") }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let final = directory.appendingPathComponent(route.file)
        let part = Self.deterministicPartUrl(in: directory, fileName: route.file, expectedSha: sha)
        func valid(_ url: URL) -> Bool {
            Self.fileByteSize(at: url) == route.size && (try? Self.verifySha256(fileUrl: url, expectedHex: sha)) == true
        }
        if testProgress == nil && valid(final) { return final }
        var lastFailure: Error?
        if let sponsor = route.sponsorUrl, Self.isTrustedAssetUrl(sponsor), sponsor.host == "marcotv.wlj9919.top",
           sponsor.path == "/movie/api/ota-download", let headers = try? passes.sponsorHeaders() {
            onChannel?("正在使用赞助者免转存加速…")
            do {
                if !valid(part) {
                    try await acceleratedFile(sponsor, headers: headers, path: part, maxSize: route.size, onResponse: onResponse, progress: onProgress)
                }
                try Task.checkCancellation()
                if valid(part) {
                    if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
                    try fm.moveItem(at: part, to: final)
                    return final
                }
                try? fm.removeItem(at: part)
                throw MarcoError.invalidFormat("直连包大小或摘要错误")
            } catch {
                try Task.checkCancellation()
                if strict { throw error }
                lastFailure = error
                testProgress?("赞助直连未成功")
            }
        }
        for share in route.panShares where share.entry == route.file {
            try Task.checkCancellation()
            let credential = storage.netdiskCredential(for: share.provider)
            guard NetdiskSessionValidator.isUsable(driveKey: share.provider, credential: credential) else { continue }
            onChannel?(share.provider == "quark" ? "正在使用夸克网盘极速更新…" : "正在使用百度网盘极速更新…")
            let transfer = PanUpdateTransfer(share: share, credential: credential, storage: storage, configuration: session.configuration,
                                             testProgress: testProgress)
            let zip = directory.appendingPathComponent(".\(route.file).\(sha.prefix(12)).\(share.provider).zip.part")
            do {
                let result = try await transfer.transfer()
                try await acceleratedFile(result.url, headers: result.policy.headers(for: result.url), path: zip,
                                          maxSize: route.size + 2_097_152, onResponse: onResponse, progress: onProgress)
                defer { try? fm.removeItem(at: zip) }
                onChannel?("正在解包并校验 SHA-256…")
                try StoredIPA.extract(zip, to: final, file: route.file, size: route.size, digest: sha)
                try? fm.removeItem(at: part)
                await transfer.pruneVerified()
                return final
            } catch {
                try Task.checkCancellation()
                if strict { throw error }
                lastFailure = error
                testProgress?("网盘下载或校验未成功")
            }
        }
        if let lastFailure { throw lastFailure }
        throw MarcoError.invalidFormat("当前通道不可用，请检查网盘登录状态或赞助密钥")
    }
}
