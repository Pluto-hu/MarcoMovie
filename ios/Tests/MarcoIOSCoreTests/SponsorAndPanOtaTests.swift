// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
import CryptoKit
import simd
@testable import MarcoIOSCore

private final class OTATransport: URLProtocol, @unchecked Sendable {
    static var reply: ((URLRequest) throws -> (Int, [String:String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, headers, bytes) = try Self.reply!(request)
            var h = headers
            h["Content-Length"] = String(bytes.count)
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: h)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !bytes.isEmpty { client?.urlProtocol(self, didLoad: bytes) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SponsorAndPanOtaTests: XCTestCase {
    private let signing = Curve25519.Signing.PrivateKey()
    private let file = "MarcoMovie-1.2.3-ios-unsigned.ipa"
    private let ipa = Data("local IPA fixture".utf8)
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var sha: String { SHA256.hash(data: ipa).map { String(format: "%02x",$0) }.joined() }
    private var service: AppUpdateService {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [OTATransport.self]
        return AppUpdateService(session: URLSession(configuration: cfg))
    }
    override func tearDown() {
        OTATransport.reply = nil
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }
    private func code(_ domain: String = "marco-sponsor-ota-v1:", plat: String = "all", buddy: String? = nil) throws -> String {
        let payload: [String:Any]
        if let buddy { payload = ["v":1,"device":buddy,"extra":1,"exp":0] }
        else { payload = ["v":1,"id":"ios_ci1","iat":100,"exp":0,"max_dev":2,"tag":"支持者","plat":plat] }
        let data = try JSONSerialization.data(withJSONObject: payload)
        func enc(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
        let sig = try signing.signature(for: Data(domain.utf8) + data)
        return (buddy == nil ? "MMSPON1." : "MMBUDDY1.") + enc(data) + "." + enc(sig)
    }
    private func passes() throws -> DevicePasses {
        let obj = DevicePasses(keychain: InMemoryKeychainStore(), publicKey: signing.publicKey.rawRepresentation)
        try obj.activate(code())
        return obj
    }
    func testDrawRestoredFromSameDeviceAndOnlyOneBonus() throws {
        let gate = try passes()
        func install(_ name: String) -> IOSStorageManager {
            let store = IOSStorageManager(storageDirectory: dir.appendingPathComponent(name),
                keychain: InMemoryKeychainStore(), buddyPasses: gate)
            store.loadFromDisk()
            return store
        }
        let config = CmsConfig()
        let first = try XCTUnwrap(install("first").drawMascot(config: config, inPrivateSpace: false))
        let fresh = install("second")
        XCTAssertNil(fresh.drawMascot(config: config, inPrivateSpace: false))
        XCTAssertEqual(fresh.mascotProgress(config: config).starter, first)
        let others = UserProfile.presetAvatarIds.filter { $0 != first }
        let ticket = try code("marco-buddy-v1:", buddy: gate.deviceHash())
        XCTAssertThrowsError(try fresh.redeemBuddy(ticket, id: first, config: config))
        let grant = try fresh.redeemBuddy(ticket, id: others[0], config: config)
        XCTAssertEqual(grant.selected, others[0])
        let third = install("third")
        XCTAssertEqual(third.mascotProgress(config: config).bonus, others[0])
        XCTAssertThrowsError(try third.redeemBuddy(ticket, id: others[1], config: config))
    }

    func testVoucherWithoutDevicePromptAndLegacyIsolation() throws {
        func make(_ id: String, v: Int = 2, exp: Int = 0, extra: Int = 1) throws -> String {
            let bytes = try JSONSerialization.data(withJSONObject: ["v":v, "id":id, "exp":exp, "extra":extra] as [String:Any])
            let sig = try signing.signature(for: Data("marco-buddy-v1:".utf8) + bytes)
            func enc(_ data: Data) -> String {
                data.base64EncodedString().replacingOccurrences(of: "=", with: "")
                    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            }
            return "MMBUDDY1." + enc(bytes) + "." + enc(sig)
        }
        let gate = try passes()
        let id = String(repeating: "6a", count: 16)
        let code = try make(id)
        try gate.validateBuddy("兑换\n" + code.prefix(20) + " \n" + code.dropFirst(20))
        XCTAssertNil(try gate.keychain.data(forAccount: "install_device_id"))
        XCTAssertThrowsError(try gate.activate(code))
        XCTAssertThrowsError(try gate.validateBuddy(make("malformed")))
        XCTAssertThrowsError(try gate.validateBuddy(make(id,v: 1)))
        XCTAssertThrowsError(try gate.validateBuddy(make(id,exp: 5)))
        XCTAssertThrowsError(try gate.validateBuddy(make(id,extra: 2)))
        XCTAssertThrowsError(try gate.validateBuddy(String(code.dropLast())))
        let store = IOSStorageManager(storageDirectory: dir.appendingPathComponent("voucher"),
            keychain: InMemoryKeychainStore(), buddyPasses: gate)
        store.loadFromDisk()
        let config = CmsConfig()
        let first = try XCTUnwrap(store.drawMascot(config: config, inPrivateSpace: false))
        let locked = UserProfile.presetAvatarIds.filter { $0 != first }
        XCTAssertThrowsError(try store.redeemBuddy(code, id: first, config: config))
        let progress = try store.redeemBuddy(code, id: locked[0], config: config)
        XCTAssertEqual(progress.starter, first)
        XCTAssertEqual(progress.selected, locked[0])
        XCTAssertEqual(progress.bonus, locked[0])
        XCTAssertThrowsError(try store.redeemBuddy(code, id: locked[1], config: config))
        XCTAssertThrowsError(try store.redeemBuddy(make(String(id.reversed())), id: locked[1], config: config))
    }

    func testReturnTurnsInStagesWithoutFlattening() {
        let rest = Array(repeating: matrix_identity_float4x4, count: 18)
        for index in 1...8 {
            let solver = BuddyDynamics(index: index)
            let early = solver.performance(rest, wake: nil, walk: 0.14)
            XCTAssertGreaterThan(early[2].columns.2.x, early[0].columns.2.x)
            for frame in 0...60 {
                let bones = solver.performance(rest, wake: nil, walk: Float(frame)/60)
                for matrix in bones {
                    XCTAssertEqual(simd_determinant(matrix), 1, accuracy: 0.001)
                    if frame == 0 || frame == 60 {
                        XCTAssertLessThan(simd_length(matrix.columns.3 - rest[0].columns.3), 0.001)
                        XCTAssertLessThan(simd_length(matrix.columns.2 - rest[0].columns.2), 0.001)
                    }
                }
            }
        }
    }

    func testSkinConservesVolumeAndFurSettles() {
        let rest = Array(repeating: matrix_identity_float4x4, count: 18)
        for i in 1...8 {
            var solver = BuddyDynamics(index: i)
            let curl = solver.performance(rest, wake: 0, walk: nil)
            XCTAssertLessThan(curl[0].columns.3.y, -10)
            _ = solver.step(rest, at: 0)
            var pose = solver.step(curl, at: 1.0/60)
            XCTAssertEqual(simd_determinant(pose.skin[3]), 1, accuracy: 0.001)
            XCTAssertNotEqual(pose.skin[3].columns.0, curl[3].columns.0)
            if i != 2 && i != 6 {
                XCTAssertGreaterThan(simd_distance(pose.tips[2].columns.3, pose.skin[2].columns.3), 0.001)
            }
            for frame in 2...60 { pose = solver.step(curl, at: Double(frame)/60) }
            XCTAssertLessThan(simd_distance(pose.tips[2].columns.3, pose.skin[2].columns.3), 0.001)
            let reset = solver.step(rest, at: 12)
            XCTAssertEqual(reset.tips[2].columns.3, rest[2].columns.3)
        }
    }

    func testSignatureIsolationDeviceAndRedirect() throws {
        let gate = try passes()
        for platform in ["ios","iphone","ipad","all"] {
            let value = try code(plat: platform)
            try gate.activate("赞助\n" + value.prefix(30) + " \n" + value.dropFirst(30) + "。")
            XCTAssertEqual(gate.currentSponsor?.max_dev, 2)
            XCTAssertEqual(AiService.desensitizeDiagnosticText(value), "MMSPON1.[REDACTED]")
        }
        XCTAssertThrowsError(try gate.activate(code(plat: "android")))
        XCTAssertThrowsError(try gate.activate(code("marco-ai-lab-v1:")))
        XCTAssertThrowsError(try gate.activate(code().replacingOccurrences(of: "MMSPON1.", with: "MMAILAB1.")))
        let id = try gate.deviceHash()
        XCTAssertEqual(id.count, 64)
        XCTAssertEqual(try DevicePasses(keychain: gate.keychain).deviceHash(), id)
        let ticket = try code("marco-buddy-v1:", buddy: id)
        try gate.validateBuddy(ticket)
        XCTAssertThrowsError(try passes().validateBuddy(ticket))
        XCTAssertThrowsError(try gate.activate(ticket))
        var req = URLRequest(url: URL(string: "https://github.com/demo")!)
        req.allHTTPHeaderFields = try gate.sponsorHeaders()
        req.setValue("bytes=4-", forHTTPHeaderField: "Range")
        let next = AppUpdateService.cleanRedirect(req, from: URL(string: "https://marcotv.wlj9919.top/movie/api/ota-download"))
        XCTAssertNil(next.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(next.value(forHTTPHeaderField: "X-Device-Hash"))
        XCTAssertEqual(next.value(forHTTPHeaderField: "Range"), "bytes=4-")
        try gate.clearSponsor()
        XCTAssertNil(gate.currentSponsor)
    }
    func testManualMigrationAndChannelOnlyPackages() throws {
        XCTAssertTrue(AppUpdateService.defaultManifestUrl.hasSuffix("/updates/ios-ota-v2.json"))
        for compat in [false, true] {
            let entry = compat ? file.replacingOccurrences(of: "-ios-", with: "-ios14-") : file
            let share = ["entry": entry, "archive": "zip", "provider": "quark",
                         "shareUrl": "https://pan.quark.cn/s/fixture"]
            let asset: [String: Any] = ["size": ipa.count, "sha256": sha, "panShares": [share]]
            var feed: [String: Any] = ["platform": "ios", "versionName": "1.2.3", "packages": [entry: asset]]
            let next = try AppUpdateService.parseReleaseJson(JSONSerialization.data(withJSONObject: feed), preferIos14: compat)
            XCTAssertTrue(next.downloadUrl.isEmpty)
            let route = try XCTUnwrap(next.channels?.selectingDrive("quark"))
            XCTAssertEqual(route.file, entry)
            XCTAssertEqual(route.isIos14Package, compat)
            feed["manualDownloadOnly"] = true
            feed["mandatory"] = true
            feed["url"] = "https://marcotv.wlj9919.top/movie/ota/" + entry
            let migration = try AppUpdateService.parseReleaseJson(JSONSerialization.data(withJSONObject: feed), preferIos14: compat)
            XCTAssertTrue(migration.mandatory)
            XCTAssertTrue(migration.downloadUrl.isEmpty)
            XCTAssertNil(migration.channels)
        }
    }

    private func release(_ both: Bool = false, compat: Bool = false) throws -> AppUpdateRelease {
        let other = file.replacingOccurrences(of: "-ios-", with: "-ios14-")
        let packages = [file,other].reduce(into: [String:Any]()) { result, name in
            result[name] = ["url":"https://github.com/Pilipala9919/MarcoMovie/releases/download/ios-v1.2.3/" + name,
                            "sha256":sha,"size":ipa.count] as [String:Any]
        }
        var rows = [[String:String]]()
        for name in [file,other] {
            for p in (both ? ["quark","baidu"] : ["quark"]) {
                let share = p == "quark" ? "https://pan.quark.cn/s/fixture" : "https://pan.baidu.com/s/1Example"
                rows.append(["entry":name,"archive":"zip","provider":p,"shareUrl":share])
            }
        }
        let feed: [String:Any] = ["versionName":"1.2.3","platform":"ios","packages":packages,
            "sponsorUrl":"https://marcotv.wlj9919.top/movie/api/ota-download?platform=ios&version=1.2.3&file="+file,
            "panShares":rows]
        return try AppUpdateService.parseReleaseJson(JSONSerialization.data(withJSONObject: feed), preferIos14: compat)
    }
    func testExternalReleaseCannotDownloadOrRedirectAndMetadataOnlyDoesNotFallback() async throws {
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        let blocked = try XCTUnwrap(URL(string: "https://github.com/Pilipala9919/MarcoMovie/releases/download/ios-v1.2.3/" + file))
        XCTAssertFalse(AppUpdateService.isTrustedAssetUrl(blocked))
        XCTAssertThrowsError(try AppUpdateService.trollStoreInstallUrl(for: blocked))
        for host in ["github.com", "api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com."] {
            let target = try XCTUnwrap(URL(string: "https://" + host + "/" + file))
            XCTAssertFalse(AppUpdateService.permitsTransfer(target))
        }
        OTATransport.reply = { _ in XCTFail("No route should trigger a request"); throw URLError(.badURL) }
        let data = try JSONSerialization.data(withJSONObject: ["versionName":"1.2.3","url":blocked.absoluteString,
            "size":ipa.count, "sha256":sha, "githubUrl":blocked.absoluteString] as [String:Any])
        let legacy = try AppUpdateService.parseReleaseJson(data, preferIos14: false)
        XCTAssertTrue(legacy.downloadUrl.isEmpty)
        XCTAssertFalse(try XCTUnwrap(legacy.channels).hasDownloadSource)
        for candidate in [legacy, AppUpdateRelease(version: "1.2.3", downloadUrl: blocked.absoluteString, sha256: sha)] {
            do {
                _ = try await service.downloadUpdate(candidate, to: dir, storage: store, passes: passes())
                XCTFail("Metadata must not become a third source")
            } catch { XCTAssertTrue(error.localizedDescription.contains("尚未提供")) }
        }
        XCTAssertThrowsError(try AppUpdateService.parseReleaseJson(Data("[]".utf8)))
    }

    func testFeedFailureDoesNotContactAnyOtherSource() async throws {
        let calls = expectation(description: "one official feed request")
        calls.assertForOverFulfill = true
        OTATransport.reply = { request in
            XCTAssertEqual(request.url?.absoluteString, AppUpdateService.defaultManifestUrl)
            calls.fulfill()
            return (503, [:], Data())
        }
        do {
            _ = try await service.checkForUpdate(currentVersion: "0.9.4", preferIos14: false)
            XCTFail("Failed feed did not propagate the error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("503")) }
        await fulfillment(of: [calls], timeout: 2)
    }

    func testDeviceLimitQuarkOfflineThenBaiduWhenAdvertised() async throws {
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        try store.setNetdiskCredential("__pus=fixture_session_01234567890123", for: "quark")
        try store.setNetdiskCredential("BDUSS=fixture_session_01234567890123", for: "baidu")
        let archive = zip(file)
        let name = "MarcoMovie-1.2.3-ios-unsigned-ota.zip"
        let old = "MarcoMovie-1.1.0-ios-unsigned-ota.zip"
        let folder = "/MarcoMovie更新包/"
        var transferred = false
        let calls = ["403","quark","save","prune"].map { expectation(description: $0) }
        OTATransport.reply = { request in
            let u = request.url!
            if u.host == "marcotv.wlj9919.top" { calls[0].fulfill(); return (403,[:], Data()) }
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if u.host?.hasSuffix("quark.cn") == true { calls[1].fulfill(); return (503,[:],Data()) }
            var body: [String:Any] = ["errno":0]
            switch u.path {
            case "/s/1Example": return (200,[:],Data("page".utf8))
            case "/share/list":
                body["uk"] = 101
                body["share_id"] = 202
                body["list"] = [["server_filename":name, "isdir":0, "fs_id":11] as [String:Any]]
            case "/api/gettemplatevariable": body["result"] = ["bdstoken":"local"]
            case "/api/list":
                let row: [String:Any] = ["server_filename":old, "path":folder+old, "isdir":0, "fs_id":33]
                let fresh: [String:Any] = ["server_filename":name, "path":folder+name, "isdir":0, "fs_id":44]
                body["list"] = transferred ? [row,fresh] : [row]
            case "/share/transfer": transferred = true; calls[2].fulfill()
            case "/api/filemetas": body["info"] = [["dlink":"https://pan.baidu.com/archive"]]
            case "/archive": return (200,[:],archive)
            case "/api/filemanager": calls[3].fulfill()
            default: XCTFail("Unexpected request \(u.path)"); throw URLError(.badURL)
            }
            return (200,[:],try JSONSerialization.data(withJSONObject: body))
        }
        let path = try await service.downloadUpdate(release(true), to: dir, storage: store, passes: passes())
        XCTAssertEqual(try Data(contentsOf: path), ipa)
        await fulfillment(of: calls, timeout: 2, enforceOrder: true)
    }

    func testConditionalBaiduAndCompat() throws {
        let regular = try XCTUnwrap(release().channels)
        XCTAssertEqual(regular.title, "夸克网盘极速更新")
        XCTAssertTrue(regular.needsGuide(loggedIn: ["baidu"], hasSponsor: false))
        let dual = try XCTUnwrap(release(true, compat: true).channels)
        XCTAssertEqual(dual.providers, ["quark","baidu"])
        XCTAssertFalse(dual.needsGuide(loggedIn: ["baidu"], hasSponsor: false))
        XCTAssertTrue(dual.panShares.allSatisfy { $0.entry.hasSuffix("-ios14-unsigned.ipa") })
        XCTAssertEqual(dual.sponsorUrl?.query, "platform=ios&version=1.2.3&file="+dual.file)
        XCTAssertNil(regular.selectingDrive("baidu"))
        XCTAssertNil(dual.selectingDrive("uc"))
        for provider in dual.providers {
            let selected = try XCTUnwrap(dual.selectingDrive(provider))
            XCTAssertNil(selected.sponsorUrl)
            XCTAssertTrue(selected.hasDownloadSource)
            XCTAssertEqual(selected.panShares.map(\.provider), [provider])
            XCTAssertEqual(selected.panShares.first?.entry, dual.file)
            XCTAssertTrue(selected.needsGuide(loggedIn: [], hasSponsor: true))
            XCTAssertFalse(selected.needsGuide(loggedIn: [provider], hasSponsor: false))
        }
    }
    // A minimal single-entry ZIP_STORED, with a real CRC and central directory.
    private func zip(_ name: String, declared: Int? = nil) -> Data {
        var bytes = Data()
        func put(_ n: Int, _ width: Int = 2) { for i in 0..<width { bytes.append(UInt8(truncatingIfNeeded: n >> (8*i))) } }
        var crc: UInt32 = 0xffffffff
        for byte in ipa {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1 == 1) ? 0xedb88320 : 0) }
        }
        func row(_ central: Bool) {
            put(central ? 0x02014b50 : 0x04034b50,4)
            if central { put(20) }
            put(20); put(0); put(0); put(0,4); put(Int(~crc),4)
            put(ipa.count,4); put(declared ?? ipa.count,4); put(name.utf8.count); put(0)
            if central { put(0); put(0); put(0); put(0,4); put(0,4) }
            bytes.append(Data(name.utf8))
        }
        row(false); bytes.append(ipa)
        let offset = bytes.count
        row(true)
        let length = bytes.count-offset
        put(0x06054b50,4); put(0,4); put(1); put(1); put(length,4); put(offset,4); put(0)
        return bytes
    }
    func testStrictStoredLimitsTraversalAndDigest() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let z = dir.appendingPathComponent("in.zip"), target = dir.appendingPathComponent(file)
        func extract(_ data: Data, hash: String) throws {
            try data.write(to: z, options: .atomic)
            try StoredIPA.extract(z, to: target, file: file, size: Int64(ipa.count), digest: hash)
        }
        XCTAssertThrowsError(try extract(zip("../"+file), hash: sha))
        XCTAssertThrowsError(try extract(zip(file, declared: 1<<30), hash: sha))
        XCTAssertThrowsError(try extract(zip(file), hash: String(repeating:"0", count:64)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        try extract(zip(file), hash: sha)
        XCTAssertEqual(try Data(contentsOf: target), ipa)
        XCTAssertTrue(PanUpdateTransfer.older("MarcoMovie-1.1.9-ios-unsigned-ota.zip", than: file))
        for name in ["MarcoMovie-1.2.3-ios-unsigned-ota.zip","MarcoMovie-1.3.0-ios-unsigned-ota.zip","MarcoMovie-photo.zip","../"+file] {
            XCTAssertFalse(PanUpdateTransfer.older(name, than: file))
        }
    }
    func testDirect200And206() async throws {
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        let pass = try passes()
        let token = try pass.sponsorHeaders()?["Authorization"]
        for offset in [0,4] {
            let folder = dir.appendingPathComponent(String(offset))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if offset > 0 {
                try ipa.prefix(offset).write(to: AppUpdateService.deterministicPartUrl(in: folder, fileName: file, expectedSha: sha))
            }
            OTATransport.reply = { [ipa] r in
                XCTAssertEqual(r.url?.host, "marcotv.wlj9919.top")
                XCTAssertEqual(r.value(forHTTPHeaderField:"Authorization"),token)
                XCTAssertEqual(r.value(forHTTPHeaderField:"X-Device-Hash")?.count,64)
                if offset == 0 { return (200,[:],ipa) }
                XCTAssertEqual(r.value(forHTTPHeaderField:"Range"),"bytes=4-")
                return (206,["Content-Range":"bytes 4-\(ipa.count-1)/\(ipa.count)"],Data(ipa.dropFirst(offset)))
            }
            let saved = try await service.downloadUpdate(release(), to: folder, storage: store, passes: pass)
            XCTAssertEqual(try Data(contentsOf:saved),ipa)
        }
    }
    func test403FallsThroughTransferAndPrune() async throws {
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        try store.setNetdiskCredential("__pus=ios_test_signed_session_0123456", for:"quark")
        let archive = zip(file)
        let name = "MarcoMovie-1.2.3-ios-unsigned-ota.zip"
        let called = expectation(description: "verified transfer pruned")
        OTATransport.reply = { r in
            let u = r.url!
            if u.host == "marcotv.wlj9919.top" { return (403,[:],Data("device_limit".utf8)) }
            XCTAssertNil(r.value(forHTTPHeaderField:"Authorization"))
            XCTAssertNil(r.value(forHTTPHeaderField:"X-Device-Hash"))
            let body: Any
            if u.path.hasSuffix("/token") { body = ["stoken":"s"] }
            else if u.path.hasSuffix("/detail") { body = ["list":[["fid":"source","file_name":name,"share_fid_token":"t"]]] }
            else if u.path.hasSuffix("/sort") {
                if u.query?.contains("pdir_fid=0") == true { body = ["list":[["fid":"dir","dir":true,"file_name":"MarcoMovie更新包"]]] as [String:Any] }
                else { body = ["list":[["fid":"old","file_name":"MarcoMovie-1.0.0-ios-unsigned-ota.zip"],["fid":"keep","file_name":"notes.txt"]]] }
            } else if u.path.hasSuffix("/save") { body = ["save_as":["save_as_top_fids":["new"]]] }
            else if u.path.hasSuffix("/download") { body = [["download_url":"https://drive-pc.quark.cn/archive"]] }
            else if u.path == "/archive" { return (200,[:],archive) }
            else if u.path.hasSuffix("/delete") { called.fulfill(); body = [String:String]() }
            else { XCTFail("Unexpected fallback \(u.path)"); throw URLError(.badURL) }
            return (200,[:],try JSONSerialization.data(withJSONObject:["data":body,"code":0,"status":200] as [String:Any]))
        }
        let output = try await service.downloadUpdate(release(), to: dir, storage: store, passes: passes())
        XCTAssertEqual(try Data(contentsOf:output),ipa)
        await fulfillment(of:[called],timeout:2)
    }

    #if SWIFT_PACKAGE && DEBUG
    func testLabOneTapReplayDoesNotNeedAnImportedFile() async throws {
        for compat in [false, true] {
            let steps = expectation(description: "built-in archive and five scenarios")
            steps.expectedFulfillmentCount = 6
            try await UpdateLab.simulateBuiltIn(compat: compat) { line in
                XCTAssertFalse(line.contains("GitHub"))
                steps.fulfill()
            }
            await fulfillment(of: [steps], timeout: 2)
        }
    }

    func testLabOfflineReplayUsesLocalZipAndIsolatedSessions() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent("sample.zip")
        for compat in [false, true] {
            let lab = UpdateLab(fixture: try release(compat: compat))
            let ready = expectation(description: "ZIP check and all five mocked paths")
            ready.expectedFulfillmentCount = 6
            try zip(lab.file).write(to: local)
            try await lab.simulate(archive: local) { _ in ready.fulfill() }
            await fulfillment(of: [ready], timeout: 2)
            XCTAssertEqual(try Data(contentsOf: local), zip(lab.file))
            try zip("../" + lab.file).write(to: local)
            do {
                try await lab.simulate(archive: local) { _ in XCTFail("Invalid ZIP cannot start replay") }
                XCTFail("Unsafe entry was accepted")
            } catch { XCTAssertTrue(error.localizedDescription.contains("SHA-256")) }
        }
    }

    func testLabPinningAndShareValidation() throws {
        for compat in [false, true] {
            let lab = try UpdateLab(share: "https://pan.quark.cn/s/fixture", compat: compat)
            XCTAssertEqual(lab.file, compat ? "MarcoMovie-0.9.4-ios14-unsigned.ipa" : "MarcoMovie-0.9.4-ios-unsigned.ipa")
            XCTAssertEqual(lab.release.channels?.size, compat ? 70_962_087 : 68_403_460)
            XCTAssertEqual(lab.release.sha256.count, 64)
            XCTAssertTrue(lab.hasShare)
            XCTAssertEqual(lab.release.channels?.sponsorUrl?.host, "marcotv.wlj9919.top")
            XCTAssertTrue(lab.release.downloadUrl.isEmpty)
        }
        XCTAssertFalse(try UpdateLab().hasShare)
        for bad in ["https://pan.baidu.com/s/fixture", "http://pan.quark.cn/s/fixture", "https://pan.quark.cn:80/s/fixture"] {
            XCTAssertThrowsError(try UpdateLab(share: bad))
        }
    }

    func testLabStrictSponsorNoFallbackAndFullAutomaticRoute() async throws {
        let lab = UpdateLab(fixture: try release())
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        try store.setNetdiskCredential("__pus=ios_test_signed_session_0123456", for: "quark")
        let pass = try passes()
        OTATransport.reply = { r in
            XCTAssertEqual(r.url?.host, "marcotv.wlj9919.top")
            return (403, [:], Data())
        }
        do {
            _ = try await lab.run(.sponsor, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
            XCTFail("Strict direct test must stop after rejection")
        } catch { XCTAssertTrue(error.localizedDescription.contains("403")) }
        let fallback = expectation(description: "only the authorized drive is attempted")
        OTATransport.reply = { req in
            if req.url?.host == "marcotv.wlj9919.top" { return (403, [:], Data()) }
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(req.url?.host, "drive-pc.quark.cn")
            fallback.fulfill()
            return (403, [:], Data())
        }
        do {
            _ = try await lab.run(.automatic, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
            XCTFail("Both channels were rejected")
        } catch { XCTAssertFalse(error is CancellationError) }
        await fulfillment(of: [fallback], timeout: 2)
        OTATransport.reply = { [ipa] req in
            XCTAssertEqual(req.url?.host, "marcotv.wlj9919.top")
            return (200, [:], ipa)
        }
        let direct = try await lab.run(.sponsor, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
        XCTAssertEqual(direct, "赞助镜像 · 下载及校验通过")
    }

    func testLabQuarkChecksArchiveWithoutPruningAndNeverFallsBack() async throws {
        let lab = UpdateLab(fixture: try release())
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        try store.setNetdiskCredential("__pus=ios_test_signed_session_0123456", for: "quark")
        let archive = zip(file)
        let local = dir.appendingPathComponent("archive.zip")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try archive.write(to: local)
        try await lab.checkArchive(local)
        let pass = try passes()
        for corrupt in [false, true] {
            OTATransport.reply = { r in
                let u = r.url!
                XCTAssertEqual(u.host, "drive-pc.quark.cn")
                XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
                let body: Any
                if u.path.hasSuffix("/token") { body = ["stoken":"s"] }
                else if u.path.hasSuffix("/detail") { body = ["list":[["fid":"source","file_name":"MarcoMovie-1.2.3-ios-unsigned-ota.zip","share_fid_token":"t"]]] }
                else if u.path.hasSuffix("/sort") {
                    if u.query?.contains("pdir_fid=0") == true {
                        body = ["list":[["fid":"test","dir":true,"file_name":"MarcoMovie更新测试"]]] as [String:Any]
                    } else {
                        XCTAssertTrue(u.query?.contains("pdir_fid=test") == true)
                        body = ["list":[["fid":"old","file_name":"MarcoMovie-1.0.0-ios-unsigned-ota.zip"]]]
                    }
                } else if u.path.hasSuffix("/save") { body = ["save_as":["save_as_top_fids":["new"]]] }
                else if u.path.hasSuffix("/download") { body = [["download_url":"https://drive-pc.quark.cn/archive"]] }
                else if u.path == "/archive" { return (200,[:],corrupt ? Data("bad".utf8) : archive) }
                else { XCTFail("Unexpected request \(u.path)"); throw URLError(.badURL) }
                return (200,[:],try JSONSerialization.data(withJSONObject:["data":body,"code":0,"status":200] as [String:Any]))
            }
            do {
                let result = try await lab.run(.drive, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
                XCTAssertFalse(corrupt)
                XCTAssertEqual(result, "夸克 · 下载及校验通过")
            } catch {
                if !corrupt { throw error }
                XCTAssertTrue(error.localizedDescription.contains("SHA-256"))
            }
        }
    }

    func testLabSponsorRealRangeRequiredAndNoCacheReuse() async throws {
        let lab = UpdateLab(fixture: try release())
        let store = IOSStorageManager(storageDirectory: dir, keychain: InMemoryKeychainStore())
        let pass = try passes()
        let split = ipa.count / 2
        for ignore in [false, true] {
            OTATransport.reply = { [ipa] request in
                XCTAssertEqual(request.url?.host, "marcotv.wlj9919.top")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer MMSPON1.") == true)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Device-Hash")?.count, 64)
                let range = request.value(forHTTPHeaderField: "Range")
                if range == "bytes=0-\(split-1)" {
                    return (206, ["Content-Range":"bytes 0-\(split-1)/\(ipa.count)"], Data(ipa.prefix(split)))
                }
                XCTAssertEqual(range, "bytes=\(split)-")
                if ignore { return (200, [:], ipa) }
                return (206, ["Content-Range":"bytes \(split)-\(ipa.count-1)/\(ipa.count)"], Data(ipa.dropFirst(split)))
            }
            do {
                let result = try await lab.run(.resume, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
                XCTAssertFalse(ignore)
                XCTAssertTrue(result.contains("续传及校验通过"))
            } catch {
                if !ignore { throw error }
                XCTAssertTrue(error.localizedDescription.contains("未完成续传"))
            }
        }
        let calls = expectation(description: "each run uses an empty directory")
        calls.expectedFulfillmentCount = 2
        OTATransport.reply = { [ipa] r in
            XCTAssertNil(r.value(forHTTPHeaderField: "Range"))
            calls.fulfill()
            return (200,[:],ipa)
        }
        for _ in 0..<2 {
            _ = try await lab.run(.sponsor, service: service, storage: store, passes: pass, event: {_ in}, progress: {_ in})
        }
        await fulfillment(of: [calls], timeout: 2)
    }
    #endif
}
