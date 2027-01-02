// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Immutable catalog. Only the first eight slot numbers are shared with the
/// old avatar list. Asset IDs never encode the order on screen.
public struct BuddyItem: Sendable, Equatable {
    public enum Category: String, CaseIterable, Sendable {
        case head = "头饰", eyes = "眼镜", coat = "服装", back = "背饰"
    }
    public let slot: Int
    public let category: Category
    public let name: String
    public let hours: Int
    public var id: String { slot <= 8 ? "avatar_punk_\(slot)" : "buddy_piece_\(slot)" }
    public static let all: [BuddyItem] = [
        .init(slot: 6, category: .head, name: "棋盘帽", hours: 10),
        .init(slot: 20, category: .eyes, name: "金丝圆镜", hours: 10),
        .init(slot: 2, category: .head, name: "月夜兜帽", hours: 50),
        .init(slot: 11, category: .coat, name: "星辉斗篷", hours: 50),
        .init(slot: 22, category: .back, name: "月光蝶翼", hours: 50),
        .init(slot: 3, category: .head, name: "爆米花冠", hours: 100),
        .init(slot: 12, category: .coat, name: "影院褶领", hours: 100),
        .init(slot: 23, category: .back, name: "飘带", hours: 100),
        .init(slot: 4, category: .head, name: "水母帽", hours: 200),
        .init(slot: 13, category: .coat, name: "潮汐披肩", hours: 200),
        .init(slot: 21, category: .eyes, name: "极光镜", hours: 200),
        .init(slot: 5, category: .head, name: "黑猫帽", hours: 300),
        .init(slot: 9, category: .head, name: "疾风发带", hours: 300),
        .init(slot: 14, category: .coat, name: "格纹披肩", hours: 300),
        .init(slot: 17, category: .coat, name: "机车夹克", hours: 300),
        .init(slot: 19, category: .eyes, name: "夜行墨镜", hours: 300),
        .init(slot: 7, category: .head, name: "飞行帽", hours: 500),
        .init(slot: 10, category: .head, name: "银翼头盔", hours: 500),
        .init(slot: 15, category: .coat, name: "青空围巾", hours: 500),
        .init(slot: 18, category: .coat, name: "银翼战衣", hours: 500),
        .init(slot: 24, category: .back, name: "晨曦羽翼", hours: 500),
        .init(slot: 8, category: .head, name: "巫师帽", hours: 888),
        .init(slot: 16, category: .coat, name: "魔法斗篷", hours: 888),
    ]

    public static func item(_ id: String) -> BuddyItem? {
        all.first { $0.id == id }
    }

    public static func replacing(_ category: Category, in outfit: [String], with id: String?) -> [String] {
        var result = outfit.filter { item($0)?.category != category }
        if let id, item(id)?.category == category { result.append(id) }
        return result
    }
}

/// One ghost per device. Outfits share its watch total. Progress counts validated playback time, never a
/// seek position or an episode count. Legacy episode fields are ignored.
public struct MascotProgress: Codable, Equatable, Sendable {
    public static let milestones = [10, 50, 100, 200, 300, 500, 888]
    // Keep existing asset IDs stable. Wardrobe order is independent of the mesh slots.
    public static let plainID = "avatar_punk_1"
    public static let wardrobeIDs = [plainID] + BuddyItem.all.map(\.id)
    private var worn: [String]?
    public var equipped: [String] {
        worn ?? selected.flatMap { BuddyItem.item($0) == nil ? nil : [$0] } ?? []
    }
    private var legacyOutfits: [String] = []
    public private(set) var starter: String?
    public private(set) var selected: String?
    public private(set) var milliseconds: Int
    public private(set) var bonus: String?
    private var inheritedTier: Int?
    private var tier: Int {
        inheritedTier ?? Self.milestones.prefix { milliseconds >= $0 * 3_600_000 }.count
    }

    public init(milliseconds: Int = 0) {
        self.milliseconds = max(0, milliseconds)
    }

    private enum CodingKeys: String, CodingKey { case starter, selected, milliseconds, bonus, legacyOutfits, worn }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(milliseconds: try values.decode(Int.self, forKey: .milliseconds))
        if let first = try values.decodeIfPresent(String.self, forKey: .starter),
           UserProfile.presetAvatarIds.contains(first) {
            starter = first
            // Pre-wardrobe saves omitted this key and skipped the random starter
            // in the unlock order. Freeze those grants once, before future playback.
            if let existing = try values.decodeIfPresent([String].self, forKey: .legacyOutfits) {
                legacyOutfits = existing.filter { Self.wardrobeIDs.contains($0) }
            } else {
                legacyOutfits = Array(UserProfile.presetAvatarIds.filter { $0 != first }.prefix(tier))
            }
            bonus = try values.decodeIfPresent(String.self, forKey: .bonus)
            selected = try values.decodeIfPresent(String.self, forKey: .selected) ?? first
            worn = try values.decodeIfPresent([String].self, forKey: .worn)
        }
    }

    // One claim per device binding. Private mode may keep a different active
    // outfit without copying the public watch total or active selection.
    func snapshot(privateChoice: Self? = nil) -> Self {
        var copy = self
        if let privateChoice {
            copy.inheritedTier = tier
            copy.milliseconds = 0
            copy.selected = privateChoice.selected
            copy.worn = privateChoice.worn
        }
        let stored = copy.equipped
        if copy.selected != nil, copy.equip(stored) { return copy }
        copy.worn = nil
        copy.selected = starter
        return copy
    }

    #if MARCO_BUDDY_FITTING_TEST
    // Project a validated snapshot only. The tier is transient and is never encoded.
    func fittingPreview(wearing items: [String]?) -> Self {
        var copy = self
        copy.inheritedTier = Self.milestones.count
        if let items { _ = copy.equip(items) }
        return copy
    }
    #endif

    public func hoursRequired(for id: String) -> Int? {
        BuddyItem.item(id)?.hours
    }

    public func canChoose(_ id: String) -> Bool {
        guard let starter, Self.wardrobeIDs.contains(id) else { return false }
        if id == Self.plainID || id == starter || id == bonus || legacyOutfits.contains(id) { return true }
        guard let hours = hoursRequired(for: id) else { return false }
        return Self.milestones.prefix(tier).contains(hours)
    }

    @discardableResult
    mutating func drawStarter() -> String? {
        if let starter { return starter }
        starter = Self.plainID
        selected = starter
        return starter
    }

    struct Binding: Codable {
        let starter: String
        let bonus: String?
    }

    mutating func restore(_ binding: Binding) {
        guard UserProfile.presetAvatarIds.contains(binding.starter) else { return }
        starter = binding.starter
        bonus = binding.bonus.flatMap { BuddyItem.item($0) != nil ? $0 : nil }
        let stored = equipped
        if selected != nil, equip(stored) { return }
        worn = nil
        selected = starter
    }

    mutating func grant(_ id: String) throws {
        guard starter != nil, bonus == nil, BuddyItem.item(id) != nil, !canChoose(id) else {
            throw MarcoError.invalidFormat("请先领取 MarcoBuddy，每台设备只能额外兑换一件未解锁的单品。")
        }
        bonus = id
        _ = choose(id)
    }

    mutating func choose(_ id: String) -> Bool {
        if id == Self.plainID { return equip([]) }
        guard let piece = BuddyItem.item(id) else { return false }
        return equip(BuddyItem.replacing(piece.category, in: equipped, with: id))
    }

    // A fitting can include locked items, but saving is all-or-nothing.
    mutating func equip(_ ids: [String]) -> Bool {
        guard starter != nil, ids.count <= BuddyItem.Category.allCases.count,
              ids.allSatisfy({ canChoose($0) }),
              Set(ids.compactMap { BuddyItem.item($0)?.category }).count == ids.count
        else { return false }
        worn = ids
        selected = ids.last ?? Self.plainID
        return true
    }

    mutating func record(milliseconds delta: Int) {
        guard (1...60_000).contains(delta), milliseconds <= Int.max - delta else { return }
        milliseconds += delta
    }
}
