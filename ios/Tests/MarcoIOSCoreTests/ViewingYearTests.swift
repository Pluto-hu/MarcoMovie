// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import MarcoIOSCore

final class ViewingYearTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let newYear = Date(timeIntervalSince1970: 1_767_225_600)
    private let one = ViewingCredits(workID: "a", genres: ["剧情", "动作", "剧情"], actors: ["甲", "乙", "甲"], directors: ["林"])

    func testClockDoesNotCountResumeSeekStallOrPause() {
        var clock = ViewingClock()
        func tick(_ pos: Int64, _ time: Double, playing: Bool = true) -> Int {
            clock.sample(position: pos, time: time, speed: 1, playing: playing)
        }
        XCTAssertEqual(tick(1_500_000, 0), 0)
        XCTAssertEqual(tick(1_501_000, 1), 1000)
        XCTAssertEqual(tick(1_501_000, 2), 0)
        XCTAssertEqual(tick(1_501_000, 3), 0)
        XCTAssertEqual(tick(1_601_000, 4), 0)
        XCTAssertEqual(tick(120_000, 5), 0)
        XCTAssertEqual(tick(121_000, 6, playing: false), 0)
        XCTAssertEqual(tick(122_000, 7), 0)
        XCTAssertEqual(tick(142_000, 27), 0)
        XCTAssertEqual(tick(143_000, 28), 1000)
        clock.interrupt()
        XCTAssertEqual(tick(144_000, 29), 0)
    }

    func testSpeedAndDuplicateProgressCallbacksDoNotInflateTime() {
        for speed in [0.5, 1, 1.25, 2, 4] {
            var clock = ViewingClock()
            var sum = 0
            for tick in 0...100 {
                let t = Double(tick) / 10
                for _ in 0..<2 {
                    sum += clock.sample(position: Int64((t * 1000 * speed).rounded()), time: t, speed: speed, playing: true)
                }
            }
            XCTAssertEqual(sum, 10_000)
        }
    }

    func testClockRejectsBadInputs() {
        var clock = ViewingClock()
        for value: Double in [.infinity, .nan, -1, -.infinity] {
            XCTAssertEqual(clock.sample(position: 0, time: value, speed: 1, playing: true), 0)
            XCTAssertEqual(clock.sample(position: 0, time: 10, speed: value, playing: true), 0)
        }
        for position: Int64 in [.max, .min, -1] {
            XCTAssertEqual(clock.sample(position: position, time: 15, speed: 1, playing: true), 0)
        }
    }

    func testMidnightIsSplitAtLocalYearBoundary() throws {
        var journal = ViewingJournal()
        journal.append(key: "m", credits: one, milliseconds: 10_000, ending: newYear.addingTimeInterval(4), timeZone: utc)
        XCTAssertEqual(journal.years, [2026, 2025])
        XCTAssertEqual(journal.report(year: 2025).monthly[11], 6000)
        XCTAssertEqual(journal.report(year: 2026).monthly[0], 4000)
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        journal.append(key: "m", credits: one, milliseconds: 2000, ending: newYear.addingTimeInterval(-28800), timeZone: shanghai)
        XCTAssertEqual(journal.report(year: 2025).total, 8000)
        XCTAssertEqual(journal.report(year: 2026).activeDays, 1)
    }

    func testDistinctWorksAcrossSourcesAndRemoval() throws {
        var journal = ViewingJournal()
        let two = ViewingCredits(workID: "b", genres: ["动作"], actors: ["乙"], directors: ["林", "张"])
        for (index, credit) in [one, one, two].enumerated() {
            journal.append(key: "\(index)", credits: credit, milliseconds: 12_000,
                           ending: newYear.addingTimeInterval(120 + 86400 * Double(index)), timeZone: utc)
        }
        var restored = try JSONDecoder().decode(ViewingJournal.self, from: JSONEncoder().encode(journal))
        let report = restored.report(year: 2026)
        XCTAssertEqual(report.workCount, 2)
        XCTAssertEqual(report.activeDays, 3)
        XCTAssertEqual(report.total, 36_000)
        XCTAssertEqual(report.genres.first?.name, "动作")
        XCTAssertEqual(report.actors.first?.name, "乙")
        XCTAssertEqual(report.actors.first?.milliseconds, 36_000)
        XCTAssertEqual(report.actors.last?.works, 1)
        XCTAssertEqual(report.directors.first?.name, "林")
        XCTAssertTrue(restored.retain(["0"]))
        XCTAssertEqual(restored.report(year: 2026).total, 12_000)
        restored.retain([])
        XCTAssertTrue(restored.years.isEmpty)
    }

    func testCreditsAndImplausibleDurationsAreRejected() {
        let bad = ViewingCredits(workID: "opaque", genres: ["未知", "剧情", "剧情"], actors: ["https://test.invalid/", "内详", "x=secret", "周杰伦"], directors: [])
        XCTAssertEqual(bad.actors, ["周杰伦"])
        XCTAssertEqual(bad.genres, ["剧情"])
        var journal = ViewingJournal()
        for duration in [Int.max, Int.min, 0, -1] {
            journal.append(key: "a", credits: bad, milliseconds: duration, ending: newYear)
        }
        XCTAssertTrue(journal.isEmpty)
    }

    func testPosterMotionStaysWithinOverscanAndSettles() {
        for size in [CGSize(width: 320, height: 550), CGSize(width: 1366, height: 400)] {
            for n in -90...90 {
                let gesture = CGPoint(x: n, y: -n)
                let pose = PosterDepthMotion(tilt: gesture, size: size, enabled: true)
                XCTAssertLessThanOrEqual(abs(pose.background.x), size.width * (pose.scale - 1) / 2)
                XCTAssertLessThanOrEqual(abs(pose.background.y), size.height * (pose.scale - 1) / 2)
                XCTAssertEqual(pose.subject.x, -2 * pose.background.x, accuracy: 0.0001)
                XCTAssertLessThanOrEqual(hypot(pose.subject.x, pose.subject.y), 3.25)
            }
            XCTAssertEqual(PosterDepthMotion(tilt: .zero, size: size, enabled: true).scale, 1)
            XCTAssertEqual(PosterDepthMotion(tilt: CGPoint(x: 1, y: 2), size: size, enabled: false).subject, .zero)
            XCTAssertEqual(PosterDepthMotion(tilt: CGPoint(x: CGFloat.nan, y: 1), size: size, enabled: true).scale, 1)
        }
    }

    func testMultiPeriodReportsWeekMonthQuarterYearAndAvailablePeriods() throws {
        var journal = ViewingJournal()
        let sciFi = ViewingCredits(workID: "scifi_1", genres: ["科幻", "悬疑"], actors: ["丙"], directors: ["诺兰"])
        func appendMinutes(_ minutes: Int, key: String, credits: ViewingCredits, start: Date) {
            for idx in 0..<minutes {
                journal.append(
                    key: key,
                    credits: credits,
                    milliseconds: 60_000,
                    ending: start.addingTimeInterval(Double(idx + 1) * 60),
                    timeZone: utc
                )
            }
        }
        // 2026-01-01 is Thursday (ISO week Monday = 2025-12-29)
        let jan1Noon = newYear.addingTimeInterval(12 * 3600)
        let jan2Noon = jan1Noon.addingTimeInterval(86_400)
        let apr15Noon = newYear.addingTimeInterval(104 * 86_400 + 12 * 3600)

        appendMinutes(30, key: "w1", credits: sciFi, start: jan1Noon)
        appendMinutes(20, key: "w2", credits: one, start: jan2Noon)
        appendMinutes(60, key: "w3", credits: sciFi, start: apr15Noon)

        let weekKey = try XCTUnwrap(ViewingPeriodKey.containing(dayID: 20_260_101, granularity: .week, timeZone: utc))
        XCTAssertEqual(weekKey, .week(mondayDayID: 20_251_229))
        XCTAssertEqual(weekKey.periodLabel(timeZone: utc), "2025 年 12 月 29 日 – 2026 年 1 月 4 日")
        XCTAssertTrue(weekKey.menuTitle(timeZone: utc).contains("2025/12/29"))
        let weekReport = journal.report(for: weekKey, timeZone: utc)
        XCTAssertEqual(weekReport.buckets.count, 7)
        XCTAssertEqual(weekReport.buckets[3], 1_800_000) // Thursday
        XCTAssertEqual(weekReport.buckets[4], 1_200_000) // Friday
        XCTAssertEqual(weekReport.total, 3_000_000)
        XCTAssertEqual(weekReport.workCount, 2)
        XCTAssertEqual(weekReport.activeDays, 2)
        XCTAssertEqual(Set(weekReport.genres.prefix(2).map(\.name)), ["科幻", "悬疑"])
        XCTAssertEqual(weekReport.genres.first?.milliseconds, 1_800_000)

        // Y2K boundary (2000-01-01 Saturday -> ISO Monday 1999-12-27) & leap February 2024
        let y2kWeek = try XCTUnwrap(ViewingPeriodKey.containing(dayID: 20_000_101, granularity: .week, timeZone: utc))
        XCTAssertEqual(y2kWeek, .week(mondayDayID: 19_991_227))
        let leapFeb = journal.report(for: .month(year: 2024, month: 2), timeZone: utc)
        XCTAssertEqual(leapFeb.buckets.count, 29)

        let janReport = journal.report(for: .month(year: 2026, month: 1), timeZone: utc)
        XCTAssertEqual(janReport.buckets.count, 31)
        XCTAssertEqual(janReport.buckets[0], 1_800_000)
        XCTAssertEqual(janReport.buckets[1], 1_200_000)
        XCTAssertEqual(janReport.total, 3_000_000)

        let q1Report = journal.report(for: .quarter(year: 2026, quarter: 1), timeZone: utc)
        XCTAssertEqual(q1Report.buckets, [3_000_000, 0, 0])
        let q2Report = journal.report(for: .quarter(year: 2026, quarter: 2), timeZone: utc)
        XCTAssertEqual(q2Report.buckets, [3_600_000, 0, 0])

        let yearReport = journal.report(for: .year(2026), timeZone: utc)
        XCTAssertEqual(yearReport.buckets.count, 12)
        XCTAssertEqual(yearReport.total, 6_600_000)

        let months = journal.availablePeriods(for: .month, referenceDate: apr15Noon, timeZone: utc)
        XCTAssertEqual(months.first, .month(year: 2026, month: 4))
        XCTAssertTrue(months.contains(.month(year: 2026, month: 1)))
    }

    #if DEBUG
    func testOriginalShareSurvivesTenLinkDetailLimit() throws {
        let client = CmsClient(timeoutSeconds: 6)
        let links = (1...16).map { "https://pan.quark.cn/s/fixture000\($0)" }
        var video = CmsVideo(id: "many-shares", title: "多线路")
        video.lines = [CmsLine(id: "q", name: "夸克", episodes: links.map { CmsEpisode(name: "正片", url: $0) })]
        let original = client.shareOrderForTesting(video, historyLineID: "")
        XCTAssertEqual(original.count, 10)
        let omitted = try XCTUnwrap(links.first { !original.contains($0) })
        let pinned = client.shareOrderForTesting(video, historyLineID: "q|" + omitted)
        XCTAssertEqual(pinned.first, omitted)
        XCTAssertEqual(pinned.count, 10)
        let stale = client.shareOrderForTesting(video, historyLineID: "q|https://pan.quark.cn/s/stale")
        XCTAssertTrue(stale.allSatisfy { links.contains($0) })
    }
    #endif

    func testOriginalSiteAndRouteResumeResolution() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("marco_resume_test_\(UUID().uuidString)")
        let suite = "marco_resume_suite_\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let storage = IOSStorageManager(storageDirectory: tempRoot, keychain: InMemoryKeychainStore(), defaults: defaults)
        defer {
            storage.flushPendingDiskWrites()
            try? FileManager.default.removeItem(at: tempRoot)
            defaults.removePersistentDomain(forName: suite)
        }

        let siteDepotA = CmsSite(
            key: "subA::wogg",
            rawKey: "wogg",
            name: "玩偶哥哥(甲仓)",
            type: 3,
            api: "csp_WoggA",
            subscriptionId: "subA"
        )
        let siteDepotB = CmsSite(
            key: "subB::wogg",
            rawKey: "wogg",
            name: "玩偶哥哥(乙仓)",
            type: 3,
            api: "csp_WoggB",
            subscriptionId: "subB"
        )

        let histB = WatchHistoryItem(
            site: "subB::wogg",
            id: "vod_99",
            title: "星际穿越",
            line: "夸克 2",
            lineId: "quark_share_2",
            episode: "4K原盘E02",
            episodeMediaId: WatchHistoryItem.mediaIdentityForUrl("mmquark://share2?fid=ep2"),
            subscriptionId: "subB",
            sourceKey: "wogg",
            sourceApi: "csp_WoggB",
            index: 1,
            position: 125_000,
            duration: 3_600_000
        )
        var pinned = histB
        let depot = "depot|subB|warehouse/depot-B?secret=private"
        pinned.depotFingerprint = WatchHistoryItem.fingerprint(depot)
        XCTAssertTrue(pinned.matchesOrigin(siteDepotB, depotID: depot))
        XCTAssertFalse(pinned.matchesOrigin(siteDepotA, depotID: depot))
        XCTAssertFalse(pinned.matchesOrigin(siteDepotB, depotID: "depot|subB|other"))
        XCTAssertTrue(histB.matchesOrigin(siteDepotB, depotID: nil))
        let legacy = WatchHistoryItem(site: "wogg_subB", id: histB.id, title: histB.title)
        XCTAssertTrue(legacy.matchesOrigin(siteDepotB, depotID: nil))
        XCTAssertFalse(legacy.matchesOrigin(siteDepotA, depotID: nil))
        let encoded = try JSONEncoder().encode(pinned)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("secret"))
        XCTAssertEqual(try JSONDecoder().decode(WatchHistoryItem.self, from: encoded).depotFingerprint, pinned.depotFingerprint)
        let correct = CmsLine(id: histB.lineId, name: histB.line, episodes: [
            CmsEpisode(name: histB.episode, url: "mmquark://share2?fid=ep2")
        ])
        let other = CmsLine(id: "wrong", name: "其他站点", episodes: correct.episodes)
        let target = PlaybackLineSelectionResolver.resumeTarget(in: [other, correct], history: pinned)
        XCTAssertEqual(target?.line, 1)
        XCTAssertEqual(target?.episode, 0)
        XCTAssertNil(PlaybackLineSelectionResolver.resumeTarget(in: [other], history: pinned))
        XCTAssertNil(PlaybackLineSelectionResolver.resumeTarget(in: [correct, correct], history: pinned))
        let resolvedB = storage.resolveHistorySite(for: histB, in: [siteDepotA, siteDepotB])
        XCTAssertEqual(resolvedB?.key, "subB::wogg")
        XCTAssertEqual(resolvedB?.api, "csp_WoggB")

        let histInactiveSub = WatchHistoryItem(
            site: "subC::bdys",
            id: "vod_100",
            title: "盗梦空间",
            subscriptionId: "subC",
            sourceKey: "bdys",
            sourceApi: "https://cms.example.invalid/api.php/provide/vod/",
            sourceExt: "{\"token\":\"ok\"}"
        )
        let reconstructed = try XCTUnwrap(storage.resolveHistorySite(for: histInactiveSub, in: [siteDepotA]))
        XCTAssertEqual(reconstructed.subscriptionId, "subC")
        XCTAssertEqual(reconstructed.api, "https://cms.example.invalid/api.php/provide/vod/")
        XCTAssertEqual(reconstructed.ext, "{\"token\":\"ok\"}")

        let line1 = CmsLine(id: "m3u8_fast", name: "极速M3U8", episodes: [
            CmsEpisode(name: "第01集", url: "https://cdn.example.invalid/1.m3u8"),
        ])
        let quark1 = CmsLine(id: "quark_share_1", name: "夸克 1", episodes: [
            CmsEpisode(name: "4K原盘E01", url: "mmquark://share1?fid=ep1"),
        ])
        let quark2 = CmsLine(id: "quark_share_2", name: "夸克 2", episodes: [
            CmsEpisode(name: "4K原盘E01", url: "mmquark://share2?fid=ep1"),
            CmsEpisode(name: "4K原盘E02", url: "mmquark://share2?fid=ep2"),
        ])
        let lines = [line1, quark1, quark2]
        let stage1FallbackSnap = SelectedLineSnapshot(
            id: "m3u8_fast",
            name: "极速M3U8",
            fallbackIndex: 0
        )
        let chosenLineIdx = PlaybackLineSelectionResolver.resolveLineIndex(
            in: lines,
            currentIndex: 0,
            userExplicitlySelected: false,
            explicitSnapshot: nil,
            preferredInitialSnapshot: stage1FallbackSnap,
            historyLineId: "quark_share",
            historyLineName: "夸克",
            historyEpisodeMediaId: histB.episodeMediaId,
            historyEpisodeName: histB.episode,
            prioritizeWatchHistoryOverInitialSnapshot: true,
            loggedInDrives: ["quark"]
        )
        XCTAssertEqual(chosenLineIdx, 2)
        let chosenEpIdx = PlaybackLineSelectionResolver.resolveHistoryEpisodeIndex(
            in: lines[chosenLineIdx],
            historyEpisodeMediaId: histB.episodeMediaId,
            historyEpisodeName: histB.episode,
            historyEpisodeIndex: 0
        )
        XCTAssertEqual(chosenEpIdx, 1)
    }

    func testFavoritesReorderSyncTimestampsUndoJournalAndAiFenceExtraction() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("marco_hub_test_\(UUID().uuidString)")
        let suite = "marco_hub_suite_\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let storage = IOSStorageManager(storageDirectory: tempRoot, keychain: InMemoryKeychainStore(), defaults: defaults)
        defer {
            storage.flushPendingDiskWrites()
            try? FileManager.default.removeItem(at: tempRoot)
            defaults.removePersistentDomain(forName: suite)
        }

        var cfg = CmsConfig()
        cfg.sites = [
            CmsSite(key: "pub_a", name: "公网甲", type: 1, api: "https://a.invalid/vod"),
            CmsSite(key: "priv_s", name: "私密源", type: 1, api: "https://p.invalid/vod", group: "私密分组", isPrivate: true),
        ]

        let fav1 = FavoriteItem(site: "pub_a", id: "1", title: "甲", updated: 1000)
        let fav2 = FavoriteItem(site: "pub_a", id: "2", title: "乙", updated: 2000)
        let favPriv = FavoriteItem(site: "priv_s", id: "9", title: "密", updated: 3000)
        let favUnloaded = FavoriteItem(site: "unloaded_depot::x", id: "8", title: "未挂载", updated: 2500)
        storage.saveFavoritesRaw([fav2, fav1, favPriv, favUnloaded])

        // Fail-closed: only confirmed public site favorites are visible in normal mode
        let visible = storage.visiblePublicFavorites(for: cfg)
        XCTAssertEqual(visible.map(\.id), ["2", "1"])

        // Reorder [1, 2] stamps strictly decreasing timestamps & add:<key> tombstones while preserving hidden entries
        storage.reorderPublicFavorites([fav1, fav2], config: cfg, nowMs: 50_000)
        let reorderedVisible = storage.visiblePublicFavorites(for: cfg)
        XCTAssertEqual(reorderedVisible.map(\.id), ["1", "2"])
        XCTAssertGreaterThan(reorderedVisible[0].updated, reorderedVisible[1].updated)
        let tombs = storage.tombstones()
        XCTAssertEqual(tombs["add:\(fav1.key)"], reorderedVisible[0].updated)
        XCTAssertEqual(tombs["add:\(fav2.key)"], reorderedVisible[1].updated)
        XCTAssertEqual(storage.favorites().count, 4)

        // Undo-capable history removal hides hours while deleted, restores them on undo, and erases permanently when finalized
        let hist = WatchHistoryItem(site: "pub_a", id: "1", title: "甲", position: 30_000, duration: 90_000)
        let mid2026 = Date(timeIntervalSince1970: 1_780_000_000)
        storage.upsertWatchHistory(hist)
        storage.recordViewing(hist, credits: one, milliseconds: 45_000, ending: mid2026, config: cfg)
        XCTAssertEqual(storage.visibleViewingJournal(for: cfg).report(year: 2026).total, 45_000)
        storage.removeWatchHistory(site: hist.site, id: hist.id, pruneViewingJournal: false)
        XCTAssertEqual(storage.visibleViewingJournal(for: cfg).report(year: 2026).total, 0)
        storage.upsertWatchHistory(hist)
        XCTAssertEqual(storage.visibleViewingJournal(for: cfg).report(year: 2026).total, 45_000)
        storage.removeWatchHistory(site: hist.site, id: hist.id, pruneViewingJournal: true)
        storage.upsertWatchHistory(hist)
        XCTAssertEqual(storage.visibleViewingJournal(for: cfg).report(year: 2026).total, 0)

        // AI fenced JSON extraction skips non-JSON prose braces before fenced payload
        let wrapped = "以下是为您总结的{2026年4月}观影报告：\n```json\n{\"personaTitle\":\"深夜科幻迷\",\"summary\":\"偏爱硬核太空叙事\",\"favoriteGenres\":[\"科幻\"],\"picks\":[{\"title\":\"《火星救援》\",\"year\":\"2015\",\"genre\":\"科幻\",\"reason\":\"硬核求生\"}]}\n```"
        let slice = try XCTUnwrap(AiService.extractJsonObjectSlice(wrapped))
        XCTAssertTrue(slice.contains("\"personaTitle\":\"深夜科幻迷\""))
    }
}
