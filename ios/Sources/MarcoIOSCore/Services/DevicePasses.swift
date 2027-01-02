// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

/// These items deliberately live outside the config, backup and legacy credential purge.
public final class DevicePasses: @unchecked Sendable {
    public static let shared = DevicePasses(keychain: SystemKeychainStore(
        service: "com.pilipala.marcoMovie.device-passes.v1", deviceOnly: true))
    let keychain: KeychainStoreProtocol
    private let lock = NSLock()
    private let publicKey: Data
    static let officialKey = Data(stride(from: 0, to: 64, by: 2).map { n -> UInt8 in
        let s = "1dbeaed851b873d7c327d30d718fca0ac1509ef5ac4061b9bd1aa90c841c6929"
        return UInt8(s.dropFirst(n).prefix(2), radix: 16)!
    })
    init(keychain: KeychainStoreProtocol, publicKey: Data = DevicePasses.officialKey) {
        self.keychain = keychain
        self.publicKey = publicKey
    }
    public struct Sponsor: Decodable, Sendable {
        let v: Int, id: String, iat: Int64, plat: String
        public let tag: String, max_dev: Int, exp: Int64
    }
    private static func decode(_ raw: String) -> Data? {
        let base = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)),
              data.base64EncodedString().replacingOccurrences(of: "=", with: "") == base else { return nil }
        return data
    }
    private func verify(_ text: String, prefix: String, domain: String) throws -> (String, Data) {
        let invalid = MarcoError.invalidFormat("口令格式或签名无效")
        guard text.utf8.count <= 32768 else { throw invalid }
        let value = text.filter { !$0.isWhitespace }
        guard let range = value.range(of: prefix + #"\.[A-Za-z0-9_-]{1,8192}\.[A-Za-z0-9_-]{86}"#, options: .regularExpression)
        else { throw invalid }
        let token = String(value[range])
        let parts = token.components(separatedBy: ".")
        guard let payload = Self.decode(parts[1]), let sig = Self.decode(parts[2]),
              try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
                .isValidSignature(sig, for: Data(domain.utf8) + payload) else { throw invalid }
        return (token, payload)
    }
    func sponsor(_ input: String, now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> (String, Sponsor) {
        let (token, payload) = try verify(input, prefix: "MMSPON1", domain: "marco-sponsor-ota-v1:")
        guard let s = try? JSONDecoder().decode(Sponsor.self, from: payload),
              s.v == 1, s.id.range(of: #"^[A-Za-z0-9_-]{6,48}\z"#, options: .regularExpression) != nil,
              (1...10).contains(s.max_dev), s.iat >= 0, s.iat <= now + 300,
              ["all","ios","iphone","ipad"].contains(s.plat.lowercased()) else {
            throw MarcoError.invalidFormat("赞助密钥不适用于此设备")
        }
        guard s.exp == 0 || s.exp >= now else { throw MarcoError.invalidFormat("赞助密钥已过期") }
        return (token, s)
    }
    private let sponsorKey = "ios.sponsor.ota"
    public func activate(_ text: String) throws {
        let (token, _) = try sponsor(text)
        try keychain.setData(Data(token.utf8), forAccount: sponsorKey)
    }
    public func clearSponsor() throws { try keychain.removeData(forAccount: sponsorKey) }
    public var hasStoredSponsor: Bool { (try? keychain.data(forAccount: sponsorKey)) != nil }
    private var active: (String, Sponsor)? {
        guard let raw = try? keychain.data(forAccount: sponsorKey) else { return nil }
        return try? sponsor(String(decoding: raw, as: UTF8.self))
    }
    public var currentSponsor: Sponsor? { active?.1 }
    public func deviceHash() throws -> String {
        lock.lock()
        defer { lock.unlock() }
        let account = "install_device_id"
        let id: Data
        if let saved = try keychain.data(forAccount: account), !saved.isEmpty {
            id = saved
        } else {
            id = Data(UUID().uuidString.lowercased().utf8)
            try keychain.setData(id, forAccount: account)
        }
        return SHA256.hash(data: Data("marco-ota-device-v1:".utf8) + id)
            .map { String(format: "%02x", $0) }.joined()
    }
    func sponsorHeaders() throws -> [String:String]? {
        guard let (token, _) = active else { return nil }
        return ["Authorization": "Bearer " + token, "X-Device-Hash": try deviceHash()]
    }
    private struct Ticket: Decodable {
        let v: Int, extra: Int, exp: Int64
        let device: String?
        let id: String?
    }

    /// Preflight before the user picks a locked model. Storage verifies the
    /// same code again at commit, including expiry and the one-bonus limit.
    public func validateBuddy(_ code: String) throws {
        let (_, bytes) = try verify(code, prefix: "MMBUDDY1", domain: "marco-buddy-v1:")
        guard let ticket = try? JSONDecoder().decode(Ticket.self, from: bytes),
              ticket.extra == 1 else { throw MarcoError.invalidFormat("兑换码无效") }
        guard ticket.exp == 0 || ticket.exp >= Int64(Date().timeIntervalSince1970) else {
            throw MarcoError.invalidFormat("兑换码已过期")
        }
        switch ticket.v {
        case 1:
            // Previously issued device-bound tickets must remain device-bound.
            guard let device = ticket.device, device == (try deviceHash()) else {
                throw MarcoError.invalidFormat("原兑换码与本机不匹配")
            }
        case 2:
            guard ticket.device == nil,
                  ticket.id?.range(of: #"^[a-f0-9]{32}\z"#, options: .regularExpression) != nil else {
                throw MarcoError.invalidFormat("兑换码无效")
            }
        default:
            throw MarcoError.invalidFormat("不支持此版本的兑换码")
        }
    }
}
