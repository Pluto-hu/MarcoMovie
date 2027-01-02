// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import MarcoIOSCore

final class MascotProgressTests: XCTestCase {
    func testPlainGhostAndFixedWardrobeMilestones() throws {
        let ids = MascotProgress.wardrobeIDs
        XCTAssertTrue(Set(UserProfile.presetAvatarIds).isSubset(of: Set(ids)))
        XCTAssertEqual(Set(ids).count, 24)
        XCTAssertEqual(BuddyItem.all.map(\.slot).sorted(), Array(2...24))
        XCTAssertEqual(Set(BuddyItem.all.map(\.hours)), Set([10, 50, 100, 200, 300, 500, 888]))
        XCTAssertEqual(ids[1], "avatar_punk_6")
        var fresh = MascotProgress()
        XCTAssertNil(fresh.selected)
        XCTAssertFalse(fresh.choose(ids[0]))
        XCTAssertEqual(fresh.drawStarter(), MascotProgress.plainID)
        XCTAssertEqual(fresh.drawStarter(), ids[0])
        XCTAssertEqual(ids.filter { fresh.canChoose($0) }, [ids[0]])
        XCTAssertNil(fresh.hoursRequired(for: ids[0]))
        XCTAssertTrue(fresh.equipped.isEmpty)
        for item in BuddyItem.all {
            let hours = item.hours
            var state = MascotProgress(milliseconds: hours * 3_600_000 - 1)
            XCTAssertEqual(state.drawStarter(), ids[0])
            let id = item.id
            XCTAssertEqual(state.hoursRequired(for: id), hours)
            XCTAssertFalse(state.choose(id))
            state.record(milliseconds: 1)
            XCTAssertTrue(state.choose(id))
            XCTAssertEqual(state.drawStarter(), ids[0])
            XCTAssertEqual(state.selected, id)
            let saved = try JSONEncoder().encode(state)
            let restored = try JSONDecoder().decode(MascotProgress.self, from: saved)
            XCTAssertEqual(restored, state)
            XCTAssertEqual(ids.filter { restored.canChoose($0) }, [ids[0]] + BuddyItem.all.filter { $0.hours <= hours }.map(\.id))
            XCTAssertTrue(state.choose(ids[0]))
            let privateState = restored.snapshot(privateChoice: state)
            XCTAssertEqual(privateState.milliseconds, 0)
            XCTAssertEqual(privateState.selected, ids[0])
            XCTAssertTrue(privateState.canChoose(id))
        }
    }

    func testIndependentItemsPersistAndOnlyChangeTheirOwnCategory() throws {
        var state = MascotProgress(milliseconds: 500 * 3_600_000)
        _ = state.drawStarter()
        let mix = ["avatar_punk_6", "buddy_piece_19", "buddy_piece_17", "buddy_piece_22"]
        XCTAssertTrue(state.equip(mix))
        XCTAssertFalse(state.equip(mix + ["avatar_punk_5"]))
        XCTAssertFalse(state.equip(["avatar_punk_6", "avatar_punk_5"]))
        XCTAssertFalse(state.equip(["buddy_piece_17", "buddy_piece_17"]))
        XCTAssertFalse(state.equip(["buddy_piece_24", "unknown"]))
        XCTAssertFalse(state.equip(["avatar_punk_8", "buddy_piece_17"]))
        XCTAssertFalse(state.equip([MascotProgress.plainID]))
        XCTAssertEqual(state.equipped, mix)
        var reloaded = try JSONDecoder().decode(MascotProgress.self, from: JSONEncoder().encode(state))
        reloaded.restore(.init(starter: MascotProgress.plainID, bonus: nil))
        XCTAssertEqual(reloaded.snapshot().equipped, mix)
        XCTAssertTrue(reloaded.choose("buddy_piece_10"))
        XCTAssertEqual(reloaded.equipped, Array(mix.dropFirst()) + ["buddy_piece_10"])
        let withoutGlasses = BuddyItem.replacing(.eyes, in: reloaded.equipped, with: nil)
        XCTAssertTrue(reloaded.equip(withoutGlasses))
        XCTAssertEqual(reloaded.equipped, ["buddy_piece_17", "buddy_piece_22", "buddy_piece_10"])
        try reloaded.grant("buddy_piece_16")
        XCTAssertEqual(reloaded.equipped, ["buddy_piece_22", "buddy_piece_10", "buddy_piece_16"])
        XCTAssertThrowsError(try reloaded.grant("avatar_punk_8"))
        XCTAssertTrue(reloaded.equip([]))
        XCTAssertTrue(reloaded.equipped.isEmpty)
        XCTAssertEqual(reloaded.selected, MascotProgress.plainID)
        XCTAssertTrue(reloaded.canChoose("buddy_piece_16"))
    }

    func testMigrationPreservesPreviouslyEarnedOutfitsOnlyOnce() throws {
        let ids = UserProfile.presetAvatarIds
        for first in ids {
            let earned = Array(ids.filter { $0 != first }.prefix(2))
            let selected = earned[1]
            let legacy = #"{"starter":"\#(first)","selected":"\#(selected)","milliseconds":180000000}"#
            var state = try JSONDecoder().decode(MascotProgress.self, from: Data(legacy.utf8)).snapshot()
            XCTAssertEqual(state.selected, selected)
            XCTAssertEqual(state.drawStarter(), first)
            XCTAssertTrue(state.canChoose(MascotProgress.plainID))
            XCTAssertTrue(earned.allSatisfy { state.canChoose($0) })
            XCTAssertFalse(state.canChoose("unknown"))
            let saved = try JSONEncoder().encode(state)
            XCTAssertEqual(try JSONDecoder().decode(MascotProgress.self, from: saved), state)
        }
    }

    func testStorageRejectsStaleOrPrivatePlaybackAndPersistsChoice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = IOSStorageManager(storageDirectory: directory, keychain: InMemoryKeychainStore(), defaults: defaults)
        defer {
            store.flushPendingDiskWrites()
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let config = CmsConfig()
        let item = WatchHistoryItem(site: "emby://public", id: "series", title: "Movie", position: 4_000_000)
        let credits = ViewingCredits(workID: "work", genres: [], actors: [], directors: [])
        func sample() {
            store.recordViewing(item, credits: credits, milliseconds: 60_000, ending: Date(),
                                config: config)
        }
        let ids = UserProfile.presetAvatarIds
        sample()
        let first = try XCTUnwrap(store.drawMascot(config: config, inPrivateSpace: false))
        XCTAssertNil(store.drawMascot(config: config, inPrivateSpace: false))
        XCTAssertTrue(store.chooseMascot(first, config: config, inPrivateSpace: false))
        store.upsertWatchHistory(item)
        sample()
        store.setActiveSpace(isPrivate: true)
        sample()
        XCTAssertFalse(store.chooseMascot(ids[0], config: config, inPrivateSpace: false))
        XCTAssertEqual(store.mascotProgress(config: config).selected, first)
        XCTAssertNil(store.drawMascot(config: config, inPrivateSpace: true))
        XCTAssertEqual(store.mascotProgress(config: config).milliseconds, 0)
        store.setActiveSpace(isPrivate: false)
        store.clearWatchHistory()
        store.loadFromDisk()
        XCTAssertEqual(store.mascotProgress(config: config).selected, first)
        XCTAssertEqual(store.mascotProgress(config: config).milliseconds, 60_000)
    }
}
