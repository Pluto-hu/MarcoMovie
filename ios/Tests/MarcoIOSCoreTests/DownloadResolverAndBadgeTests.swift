// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation
import MarcoIOSCore
import XCTest

private final class MockDownloadResolverURLProtocol: URLProtocol {
    static var responseBodyByURL: [String: Data] = [:]
    static var contentTypeByURL: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.absoluteString ?? ""
        let file = request.url?.lastPathComponent
        var body = Self.responseBodyByURL[key] ?? Data("mock-video-bytes".utf8)
        let ct = Self.contentTypeByURL[key] ?? "video/mp4"
        var headers: [String: String] = [
            "Content-Type": ct,
            "Content-Length": "\(body.count)",
        ]
        var code = file == "expired.mp4" ? 403 : 200
        if file == "capped.mp4" || file == "wrong-range.mp4" {
            code = 206
            let range = request.value(forHTTPHeaderField: "Range")
            let offset = range == "bytes=4-" ? 4 : 0
            body = Data((offset == 0 ? "abcd" : "efgh").utf8)
            headers["Content-Length"] = "4"
            headers["Content-Range"] = file == "wrong-range.mp4" || (range != nil && offset == 0)
                ? "bytes 2-5/8" : "bytes \(offset)-\(offset + 3)/8"
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: code,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.httpMethod?.uppercased() != "HEAD" {
            client?.urlProtocol(self, didLoad: body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class DownloadResolverAndBadgeTests: XCTestCase {
    private func makeTempStorage() throws -> (IOSStorageManager, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("marco_dl_resolve_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storage = IOSStorageManager(storageDirectory: dir)
        return (storage, dir)
    }

    func testParseDownloadURLHandlesProtocolRelativeUnicodeAndRejectsSpiderIds() {
        XCTAssertNil(DownloadManager.parseDownloadURL("123456-1-1"))
        XCTAssertNil(DownloadManager.parseDownloadURL("quark://share/abc"))
        XCTAssertEqual(
            DownloadManager.parseDownloadURL("//cdn.example/video/ep1.m3u8")?.absoluteString,
            "https://cdn.example/video/ep1.m3u8"
        )
        XCTAssertNotNil(
            DownloadManager.parseDownloadURL("https://cdn.example/电影/第 1 集.mp4?token=abc")
        )
    }

    func testShouldResolveBeforeDirectDownloadDetectsSpidersWebPagesAndDirectStreams() {
        let spiderSite = CmsSite(key: "sp1", name: "Spider", type: 3, api: "csp_Demo")
        let spiderTask = DownloadTask(
            id: "t1",
            siteKey: "sp1",
            siteName: "Spider",
            videoId: "v1",
            title: "Demo",
            episodeName: "第1集",
            episodeIndex: 0,
            sourceUrl: "998877-1-1",
            sourceSite: spiderSite
        )
        XCTAssertTrue(DownloadManager.shouldResolveBeforeDirectDownload(task: spiderTask))

        let directSite = CmsSite(key: "cms1", name: "CMS", type: 1, api: "https://cms.example/api.php")
        let directM3u8Task = DownloadTask(
            id: "t2",
            siteKey: "cms1",
            siteName: "CMS",
            videoId: "v2",
            title: "Direct",
            episodeName: "第1集",
            episodeIndex: 0,
            sourceUrl: "https://cdn.example/stream/index.m3u8",
            sourceSite: directSite
        )
        XCTAssertFalse(DownloadManager.shouldResolveBeforeDirectDownload(task: directM3u8Task))

        let webPageTask = DownloadTask(
            id: "t3",
            siteKey: "cms1",
            siteName: "CMS",
            videoId: "v3",
            title: "Web",
            episodeName: "第1集",
            episodeIndex: 0,
            sourceUrl: "https://play.example/watch/123.html",
            sourceSite: directSite
        )
        XCTAssertTrue(DownloadManager.shouldResolveBeforeDirectDownload(task: webPageTask))
    }

    func testFirstPartialResponseContinuesAndWrongOffsetNeverCompletes() async throws {
        let (storage, dir) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockDownloadResolverURLProtocol.self]
        let manager = DownloadManager(storage: storage, downloadsDirectory: dir, session: URLSession(configuration: cfg))
        for name in ["capped", "wrong-range"] {
            let task = DownloadTask(id: name, siteKey: "cms", siteName: "CMS", videoId: name, title: name,
                                    episodeName: "EP01", sourceUrl: "https://cdn.example/\(name).mp4",
                                    headers: ["Range": "bytes=0-1"])
            _ = await manager.enqueue(task)
            await manager.waitUntilFinished(taskId: task.id)
            let result = try XCTUnwrap(storage.downloadTasks().first { $0.id == task.id })
            if name == "capped" {
                XCTAssertEqual(result.status, .completed)
                XCTAssertEqual(result.receivedBytes, 8)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: result.filePath)), Data("abcdefgh".utf8))
            } else {
                XCTAssertEqual(result.status, .failed)
                XCTAssertTrue(result.filePath.isEmpty)
            }
        }
    }

    func testCloudLinkRefreshHTMLRejectionAndOneShotRetry() async throws {
        actor Attempts {
            var count = 0
            func next() -> String {
                count += 1
                return count == 1 ? "https://cdn.example/expired.mp4" : "https://cdn.example/fresh.mp4"
            }
        }
        let attempts = Attempts()
        let (storage, dir) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockDownloadResolverURLProtocol.self]
        let manager = DownloadManager(storage: storage, downloadsDirectory: dir, session: URLSession(configuration: cfg),
                                      streamResolver: { _ in DownloadResolvedStream(url: await attempts.next()) })
        let task = DownloadTask(id: "link", siteKey: "uc", siteName: "UC", videoId: "v", title: "Series",
                                episodeName: "第1集", episodeIndex: 0, sourceUrl: "mmcloud://uc?pwd_id=abc&fid=one")
        _ = await manager.enqueue(task)
        await manager.waitUntilFinished(taskId: task.id)
        let count = await attempts.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(storage.downloadTasks().first?.status, .completed)

        let share = DownloadTask(id: "share", siteKey: "uc", siteName: "UC", videoId: "v", title: "Series",
                                 episodeName: "第2集", episodeIndex: 1, sourceUrl: "https://drive.uc.cn/s/missing")
        await manager.setStreamResolver { _ in throw MarcoError.networkFailure("missing episode") }
        _ = await manager.enqueue(share)
        await manager.waitUntilFinished(taskId: share.id)
        XCTAssertEqual(storage.downloadTasks().first(where: { $0.id == share.id })?.status, .failed)
        let htmlURL = "https://cdn.example/login.mp4"
        MockDownloadResolverURLProtocol.contentTypeByURL[htmlURL] = "text/html"
        defer { MockDownloadResolverURLProtocol.contentTypeByURL[htmlURL] = nil }
        await manager.resume(taskId: share.id) { _ in DownloadResolvedStream(url: htmlURL) }
        await manager.waitUntilFinished(taskId: share.id)
        let failed = try XCTUnwrap(storage.downloadTasks().first { $0.id == share.id })
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(failed.error.contains("网页"))
        await manager.resume(taskId: share.id)
        await manager.waitUntilFinished(taskId: share.id)
        let retried = try XCTUnwrap(storage.downloadTasks().first { $0.id == share.id })
        XCTAssertTrue(retried.error.contains("missing episode"))
    }

    func testSpiderEpisodeResolvesViaStreamResolverAndDeleteEmitsBadgeSyncEvent() async throws {
        final class EventCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [DownloadProgressEvent] = []
            func append(_ ev: DownloadProgressEvent) {
                lock.lock()
                items.append(ev)
                lock.unlock()
            }
            func containsDeleteMarker(taskId: String) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return items.contains {
                    $0.taskId == taskId && $0.error == DownloadManager.deletedEventMarker
                }
            }
        }

        let (storage, dir) = try makeTempStorage()
        defer { try? FileManager.default.removeItem(at: dir) }

        let resolvedMediaUrl = "https://cdn.example/resolved/ep01.mp4"
        MockDownloadResolverURLProtocol.responseBodyByURL[resolvedMediaUrl] = Data(repeating: 0x5A, count: 2048)
        MockDownloadResolverURLProtocol.contentTypeByURL[resolvedMediaUrl] = "video/mp4"

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockDownloadResolverURLProtocol.self]
        let session = URLSession(configuration: cfg)
        let collector = EventCollector()

        let manager = DownloadManager(
            storage: storage,
            downloadsDirectory: dir.appendingPathComponent("dl", isDirectory: true),
            session: session,
            onProgress: { ev in
                collector.append(ev)
            },
            streamResolver: { task in
                XCTAssertEqual(task.sourceUrl, "spider-play-id-01")
                return DownloadResolvedStream(
                    url: resolvedMediaUrl,
                    headers: ["Referer": "https://cdn.example/"]
                )
            }
        )

        let spiderSite = CmsSite(key: "sp", name: "Spider", type: 3, api: "csp_Test")
        let task = DownloadTask(
            id: "sp_v1_l0_0",
            siteKey: "sp",
            siteName: "Spider",
            videoId: "v1",
            title: "TestShow",
            episodeName: "第01集",
            episodeIndex: 0,
            sourceUrl: "spider-play-id-01",
            sourceSite: spiderSite
        )

        let queued = await manager.enqueue(task)
        XCTAssertEqual(queued.status, .queued)
        await manager.waitUntilFinished(taskId: task.id)

        let afterDone = await manager.allTasks(includePrivate: false)
        XCTAssertEqual(afterDone.count, 1)
        XCTAssertEqual(afterDone[0].status, .completed)
        XCTAssertEqual(afterDone[0].error, "")
        XCTAssertEqual(afterDone[0].receivedBytes, 2048)

        // Delete task and confirm deletedEventMarker fires and task count drops to 0 immediately
        await manager.delete(taskId: task.id, removeFiles: true)
        let afterDelete = await manager.allTasks(includePrivate: false)
        XCTAssertTrue(afterDelete.isEmpty)
        XCTAssertTrue(storage.downloadTasks().isEmpty)

        XCTAssertTrue(
            collector.containsDeleteMarker(taskId: task.id),
            "DownloadManager.delete must emit deletedEventMarker so Library badge updates immediately"
        )
    }
}
