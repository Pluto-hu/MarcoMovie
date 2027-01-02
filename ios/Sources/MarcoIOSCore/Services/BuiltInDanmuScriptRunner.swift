// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — Clean-Room Built-In QuickJS Multi-Platform Danmaku Script Runner
// Executes bundled ES2020 danmaku search & extraction scripts inside QuickJSBridge across
// Tencent Video (腾讯视频), iQiyi (爱奇艺), MangoTV (芒果TV), and Bilibili (哔哩哔哩),
// plus optional user-imported custom QuickJS danmaku scripts.

import Foundation

public struct BuiltInDanmuScriptQuery: Codable, Equatable, Sendable {
    public let keywords: [String]
    public let canonicalTitle: String
    public let seasonNumber: Int?
    public let episodeIndex: Int
    public let episodeName: String
    public let year: String
    public let expectedDurationSeconds: Int

    public init(
        keywords: [String],
        canonicalTitle: String,
        seasonNumber: Int? = nil,
        episodeIndex: Int = 1,
        episodeName: String = "",
        year: String = "",
        expectedDurationSeconds: Int = 0
    ) {
        self.keywords = keywords
        self.canonicalTitle = canonicalTitle
        self.seasonNumber = seasonNumber
        self.episodeIndex = max(1, episodeIndex)
        self.episodeName = episodeName
        self.year = year
        self.expectedDurationSeconds = max(0, expectedDurationSeconds)
    }
}

public struct BuiltInDanmuScriptHit: Codable, Equatable, Sendable {
    public let platform: String
    public let targetToken: String
    public let mediaTitle: String
    public let episodeTitle: String
    public let episodeNumber: Int
    public let durationSeconds: Int
    public let estimatedCount: Int

    public init(
        platform: String,
        targetToken: String,
        mediaTitle: String,
        episodeTitle: String,
        episodeNumber: Int,
        durationSeconds: Int = 0,
        estimatedCount: Int = 0
    ) {
        self.platform = platform
        self.targetToken = targetToken
        self.mediaTitle = mediaTitle
        self.episodeTitle = episodeTitle
        self.episodeNumber = episodeNumber
        self.durationSeconds = durationSeconds
        self.estimatedCount = estimatedCount
    }
}

public final class BuiltInDanmuScriptRunner: @unchecked Sendable {
    private let httpTransport: JsHttpTransport?
    private let customScriptsProvider: (@Sendable () -> [String])?

    public init(
        httpTransport: JsHttpTransport? = nil,
        customScriptsProvider: (@Sendable () -> [String])? = nil
    ) {
        self.httpTransport = httpTransport
        self.customScriptsProvider = customScriptsProvider
    }

    public func searchCandidates(
        query: BuiltInDanmuScriptQuery,
        isPrivateSpace: Bool = false
    ) async throws -> [BuiltInDanmuScriptHit] {
        guard !isPrivateSpace else {
            throw MarcoError.unsupported("隐私空间安全熔断：已禁止外部弹幕脚本联网检索")
        }
        let cleanKeywords = query.keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanKeywords.isEmpty || !query.canonicalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let bridge = try QuickJSBridge(
            memoryLimitBytes: 48 * 1024 * 1024,
            httpTransport: httpTransport,
            isPrivate: false
        )
        defer { bridge.close() }

        _ = try await bridge.evaluateAsync(
            Self.builtInMultiPlatformScript,
            filename: "marco-builtin-danmu.js",
            timeoutSeconds: 14.0
        )

        if let customList = customScriptsProvider?() {
            for (idx, src) in customList.enumerated() where !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try? await bridge.evaluateAsync(
                    src,
                    filename: "marco-custom-danmu-\(idx).js",
                    timeoutSeconds: 6.0
                )
            }
        }

        let payloadData = try JSONEncoder().encode(query)
        let payloadJson = String(decoding: payloadData, as: UTF8.self)
        let escapedArg = Self.jsStringLiteral(payloadJson)

        var allHits: [BuiltInDanmuScriptHit] = []
        for platform in ["tencent", "iqiyi", "mgtv", "bilibili", "custom"] {
            try Task.checkCancellation()
            bridge.resetOperationRequestGuard()
            let platformLit = Self.jsStringLiteral(platform)
            let expr = "globalThis.__marcoDanmuSearchPlatform(\(platformLit), \(escapedArg))"
            guard let rawJson = try? await bridge.evaluateAsync(
                expr,
                filename: "<danmu-search-\(platform)>",
                timeoutSeconds: 10.0
            ),
            let data = rawJson.data(using: .utf8),
            let hits = try? JSONDecoder().decode([BuiltInDanmuScriptHit].self, from: data)
            else {
                continue
            }
            allHits.append(contentsOf: hits)
        }
        return allHits
    }

    public func fetchComments(
        platform: String,
        targetToken: String,
        expectedDurationSeconds: Int = 0,
        settings: DanmuSettings = DanmuSettings(),
        isPrivateSpace: Bool = false
    ) async throws -> [DanmuComment] {
        guard !isPrivateSpace else {
            throw MarcoError.unsupported("隐私空间安全熔断：已禁止外部弹幕脚本联网拉取")
        }
        let cleanToken = targetToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { return [] }

        let bridge = try QuickJSBridge(
            memoryLimitBytes: 64 * 1024 * 1024,
            httpTransport: httpTransport,
            isPrivate: false
        )
        defer { bridge.close() }

        _ = try await bridge.evaluateAsync(
            Self.builtInMultiPlatformScript,
            filename: "marco-builtin-danmu.js",
            timeoutSeconds: 12.0
        )

        if platform == "custom", let customList = customScriptsProvider?() {
            for (idx, src) in customList.enumerated() where !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try? await bridge.evaluateAsync(
                    src,
                    filename: "marco-custom-danmu-\(idx).js",
                    timeoutSeconds: 6.0
                )
            }
        }

        let platformLit = Self.jsStringLiteral(platform)
        let tokenLit = Self.jsStringLiteral(cleanToken)
        let durSec = max(0, expectedDurationSeconds)

        // Chunked execution keeps each QuickJS operation well within QuickJSBridge.maxRequestsPerOperation (32).
        let maxChunks: Int
        switch platform {
        case "tencent":
            maxChunks = 3
        case "mgtv":
            maxChunks = 2
        case "iqiyi":
            maxChunks = 2
        default:
            maxChunks = 1
        }

        var parsedComments: [DanmuComment] = []
        parsedComments.reserveCapacity(1_024)
        let filter = DanmuBlockFilter(rules: settings.blockRules)

        for chunkIdx in 0..<maxChunks {
            try Task.checkCancellation()
            bridge.resetOperationRequestGuard()
            let expr = "globalThis.__marcoDanmuFetchChunk(\(platformLit), \(tokenLit), \(chunkIdx), \(durSec))"
            guard let rawJson = try? await bridge.evaluateAsync(
                expr,
                filename: "<danmu-fetch-\(platform)-\(chunkIdx)>",
                timeoutSeconds: 14.0
            ),
            let data = rawJson.data(using: .utf8),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else {
                break
            }

            let rows = (root["items"] as? [[Any]]) ?? []
            for (rowIdx, row) in rows.enumerated() {
                guard row.count >= 4 else { continue }
                let timeMs: Int
                if let n = row[0] as? NSNumber {
                    timeMs = max(0, n.intValue)
                } else {
                    timeMs = max(0, Int(String(describing: row[0])) ?? 0)
                }
                let rawMode = (row[1] as? NSNumber)?.intValue ?? 1
                let mode: DanmuMode
                switch rawMode {
                case 4: mode = .bottom
                case 5: mode = .top
                default: mode = .scroll
                }
                let colorRgb: UInt32
                if let n = row[2] as? NSNumber {
                    colorRgb = UInt32(n.intValue & 0x00FF_FFFF)
                } else {
                    colorRgb = 0x00FF_FFFF
                }
                let text = String(describing: row[3]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if !filter.isEmpty && filter.shouldBlock(text) {
                    continue
                }
                parsedComments.append(
                    DanmuComment(
                        id: "\(platform)_\(chunkIdx)_\(rowIdx)_\(timeMs)",
                        timeMs: timeMs,
                        mode: mode,
                        colorRgb: colorRgb,
                        text: text
                    )
                )
            }

            let hasMore = (root["hasMore"] as? Bool) ?? false
            if !hasMore {
                break
            }
        }

        parsedComments.sort { lhs, rhs in
            if lhs.timeMs != rhs.timeMs { return lhs.timeMs < rhs.timeMs }
            return lhs.id < rhs.id
        }
        return parsedComments
    }

    private static func jsStringLiteral(_ value: String) -> String {
        if let encoded = try? JSONSerialization.data(withJSONObject: [value]),
           let arrStr = String(data: encoded, encoding: .utf8),
           arrStr.count >= 2
        {
            return String(arrStr.dropFirst().dropLast())
        }
        return "\"\""
    }

    // MARK: - Clean-Room Bundled Multi-Platform Danmaku QuickJS Script

    public static let builtInMultiPlatformScript: String = #"""
    (function() {
        "use strict";

        var DESKTOP_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
        var BILI_BUVID = "MARCO88A-71C2-4D9E-9A11-6B3C8D9E0F1216789infoc";

        var B64_MAP = new Int16Array(128).fill(-1);
        var B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (var bi = 0; bi < B64_CHARS.length; bi++) {
            B64_MAP[B64_CHARS.charCodeAt(bi)] = bi;
        }
        B64_MAP[45] = 62;
        B64_MAP[95] = 63;

        function b64ToUtf8(b64) {
            if (!b64) return "";
            var s = String(b64);
            var bytes = [];
            var bits = 0, count = 0;
            for (var i = 0; i < s.length; i++) {
                var c = s.charCodeAt(i);
                if (c === 61) break;
                var v = c < 128 ? B64_MAP[c] : -1;
                if (v < 0) continue;
                bits = (bits << 6) | v;
                count += 6;
                if (count >= 8) {
                    count -= 8;
                    bytes.push((bits >> count) & 0xff);
                }
            }
            var u8 = new Uint8Array(bytes);
            if (typeof TextDecoder === "function") {
                try { return new TextDecoder("utf-8").decode(u8); } catch (_) {}
            }
            var chunks = [], part = "";
            for (var j = 0; j < u8.length; ) {
                var b0 = u8[j++];
                if (b0 < 0x80) {
                    part += String.fromCharCode(b0);
                } else if ((b0 & 0xe0) === 0xc0 && j < u8.length) {
                    var cp2 = ((b0 & 0x1f) << 6) | (u8[j++] & 0x3f);
                    part += String.fromCharCode(cp2);
                } else if ((b0 & 0xf0) === 0xe0 && j + 1 < u8.length) {
                    var cp3 = ((b0 & 0x0f) << 12) | ((u8[j++] & 0x3f) << 6) | (u8[j++] & 0x3f);
                    part += String.fromCharCode(cp3);
                } else if ((b0 & 0xf8) === 0xf0 && j + 2 < u8.length) {
                    var cp4 = ((b0 & 0x07) << 18) | ((u8[j++] & 0x3f) << 12) | ((u8[j++] & 0x3f) << 6) | (u8[j++] & 0x3f) - 0x10000;
                    part += String.fromCharCode(0xd800 | (cp4 >> 10), 0xdc00 | (cp4 & 0x3ff));
                }
                if (part.length >= 4096) {
                    chunks.push(part);
                    part = "";
                }
            }
            chunks.push(part);
            return chunks.join("");
        }

        function stripTags(s) {
            return String(s || "").replace(/<[^>]+>/g, "").trim();
        }

        function unescapeXml(s) {
            if (!s) return "";
            var out = String(s);
            if (out.indexOf("<![CDATA[") >= 0) {
                out = out.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1");
            }
            return out
                .replace(/&lt;/g, "<")
                .replace(/&gt;/g, ">")
                .replace(/&quot;/g, "\"")
                .replace(/&apos;/g, "'")
                .replace(/&#39;/g, "'")
                .replace(/&#x([0-9a-fA-F]+);/g, function(_, h) { return String.fromCodePoint(parseInt(h, 16) || 32); })
                .replace(/&#(\d+);/g, function(_, d) { return String.fromCodePoint(parseInt(d, 10) || 32); })
                .replace(/&amp;/g, "&")
                .trim();
        }

        function safeJsonParse(raw) {
            if (!raw) return null;
            try { return JSON.parse(String(raw)); } catch (_) { return null; }
        }

        function parseHexColor(hexStr) {
            if (!hexStr) return 0xffffff;
            var cleaned = String(hexStr).replace(/^#/, "").trim();
            var n = parseInt(cleaned, 16);
            return (isFinite(n) && n >= 0) ? (n & 0xffffff) : 0xffffff;
        }

        function parseEpisodeNum(str, fallback) {
            var s = String(str || "").trim();
            if (!s) return fallback;
            if (/^\d{1,4}$/.test(s)) return parseInt(s, 10);
            var m = s.match(/第\s*0?(\d{1,4})\s*[集话話回期]/);
            if (m) return parseInt(m[1], 10);
            m = s.match(/(?:^|[^A-Za-z0-9])E(?:P)?\s*0?(\d{1,4})(?:$|[^A-Za-z0-9])/i);
            if (m) return parseInt(m[1], 10);
            m = s.match(/(?:^|\s)0?(\d{1,4})(?:\s|$)/);
            if (m) return parseInt(m[1], 10);
            return fallback;
        }

        function parseDurationText(raw) {
            if (typeof raw === "number" && isFinite(raw)) return Math.max(0, Math.round(raw));
            var s = String(raw || "").trim();
            if (!s) return 0;
            if (/^\d+$/.test(s)) return parseInt(s, 10);
            var parts = s.split(":").map(function(p) { return parseInt(p, 10) || 0; });
            if (parts.length === 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
            if (parts.length === 2) return parts[0] * 60 + parts[1];
            return 0;
        }

        function extractSeasonHint(title) {
            var s = String(title || "");
            var m = s.match(/第\s*([一二三四五六七八九十\d]+)\s*[季部]/);
            if (m) {
                var map = { "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10 };
                if (map[m[1]]) return map[m[1]];
                var v = parseInt(m[1], 10);
                if (v > 0) return v;
            }
            m = s.match(/(?:Season\s*|S)0?(\d{1,2})\b/i);
            return m ? (parseInt(m[1], 10) || 0) : 0;
        }

        // ==================== 1. Tencent Video (腾讯视频) ====================

        function searchTencent(q) {
            var kw = (q.keywords && q.keywords[0]) || q.canonicalTitle || "";
            if (!kw) return [];
            var targetEp = Math.max(1, q.episodeIndex || 1);
            var targetSeason = q.seasonNumber || extractSeasonHint(kw) || 1;
            var body = {
                version: "24072901",
                clientType: 1,
                filterValue: "",
                uuid: "00000000-0000-4000-8000-000000000001",
                retry: 0,
                query: kw,
                pagenum: 0,
                pagesize: 12,
                queryFrom: 0,
                searchDatakey: "",
                transInfo: "",
                isneedQc: true,
                preQid: "",
                adClientInfo: "",
                extraInfo: { isNewMarkLabel: "1", multi_terminal_pc: "1" }
            };
            var res = req("https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2", {
                method: "POST",
                headers: {
                    "Content-Type": "application/json",
                    "User-Agent": DESKTOP_UA,
                    "Referer": "https://v.qq.com/",
                    "Origin": "https://v.qq.com"
                },
                data: body,
                timeout: 8000
            });
            var root = safeJsonParse(res && res.content);
            var items = (((root || {}).data || {}).normalList || {}).itemList || [];
            var albums = [];
            var seenCid = {};
            for (var i = 0; i < items.length && albums.length < 4; i++) {
                var box = items[i] || {};
                var doc = box.doc || {};
                var vi = box.videoInfo || {};
                var cid = String(doc.id || vi.cid || "").trim();
                var title = stripTags(vi.title || "");
                if (!cid || cid.length < 10 || !title || seenCid[cid]) continue;
                seenCid[cid] = true;
                var boxSeason = extractSeasonHint(title);
                var rank = 0;
                if (boxSeason > 0 && boxSeason === targetSeason) rank += 20;
                else if (boxSeason === 0 && targetSeason === 1) rank += 12;
                else if (boxSeason > 0 && boxSeason !== targetSeason) rank -= 15;
                if (q.year && String(vi.year || "") === String(q.year)) rank += 10;
                albums.push({ cid: cid, title: title, rank: rank });
            }
            albums.sort(function(a, b) { return b.rank - a.rank; });

            var out = [];
            for (var aIdx = 0; aIdx < Math.min(2, albums.length); aIdx++) {
                var alb = albums[aIdx];
                var pageReq = {
                    page_params: {
                        req_from: "web_vsite",
                        page_id: "vsite_episode_list",
                        page_type: "detail_operation",
                        id_type: "1",
                        page_size: "100",
                        cid: alb.cid,
                        vid: "",
                        lid: "",
                        page_num: "",
                        page_context: "",
                        detail_page_type: "1"
                    },
                    has_cache: 1
                };
                var pRes = req("https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData?video_appid=3000010&vplatform=2", {
                    method: "POST",
                    headers: {
                        "Content-Type": "application/json",
                        "User-Agent": DESKTOP_UA,
                        "Referer": "https://v.qq.com/",
                        "Origin": "https://v.qq.com"
                    },
                    data: pageReq,
                    timeout: 8000
                });
                var pRoot = safeJsonParse(pRes && pRes.content);
                var mods = (((pRoot || {}).data || {}).module_list_datas) || [];
                var eps = [];
                for (var mi = 0; mi < mods.length; mi++) {
                    var mds = (mods[mi] || {}).module_datas || [];
                    for (var mdi = 0; mdi < mds.length; mdi++) {
                        var idatas = (((mds[mdi] || {}).item_data_lists || {}).item_datas) || [];
                        for (var ii = 0; ii < idatas.length; ii++) {
                            var ip = (idatas[ii] || {}).item_params || {};
                            var vid = String(ip.vid || "").trim();
                            if (!vid) continue;
                            if (String(ip.is_trailer || "0") === "1") continue;
                            var rawTitle = stripTags(ip.union_title || ip.play_title || ip.title || "");
                            if (/预告|花絮|彩蛋|特辑|看点|纯享|直拍/.test(rawTitle) && !/正片/.test(rawTitle)) continue;
                            var epNo = parseEpisodeNum(ip.title || rawTitle, eps.length + 1);
                            var dur = parseDurationText(ip.duration);
                            eps.push({
                                vid: vid,
                                epNo: epNo,
                                epTitle: rawTitle || ("第 " + epNo + " 集"),
                                duration: dur
                            });
                        }
                    }
                }
                for (var ei = 0; ei < eps.length; ei++) {
                    var ep = eps[ei];
                    if (Math.abs(ep.epNo - targetEp) <= 2 || eps.length <= 6) {
                        out.push({
                            platform: "tencent",
                            targetToken: ep.vid,
                            mediaTitle: alb.title,
                            episodeTitle: ep.epTitle,
                            episodeNumber: ep.epNo,
                            durationSeconds: ep.duration,
                            estimatedCount: 1200
                        });
                    }
                }
                if (out.some(function(h) { return h.episodeNumber === targetEp; })) break;
            }
            return out;
        }

        function fetchTencentChunk(vid, chunkIdx) {
            var baseRes = req("https://dm.video.qq.com/barrage/base/" + encodeURIComponent(vid), {
                method: "GET",
                headers: { "User-Agent": DESKTOP_UA, "Referer": "https://v.qq.com/" },
                timeout: 8000
            });
            var baseObj = safeJsonParse(baseRes && baseRes.content);
            var segMap = (baseObj || {}).segment_index || {};
            var keys = Object.keys(segMap).sort(function(a, b) { return (parseInt(a, 10) || 0) - (parseInt(b, 10) || 0); });
            if (!keys.length) return { items: [], hasMore: false };

            // Select up to 60 evenly distributed segments across 3 chunks (20 segments/chunk <= 21 reqs/op).
            var maxTotalSegs = 60;
            var selectedKeys = [];
            if (keys.length <= maxTotalSegs) {
                selectedKeys = keys;
            } else {
                for (var si = 0; si < maxTotalSegs; si++) {
                    var pick = Math.min(keys.length - 1, Math.floor((si * keys.length) / maxTotalSegs));
                    selectedKeys.push(keys[pick]);
                }
            }
            var chunkSize = 20;
            var start = chunkIdx * chunkSize;
            var end = Math.min(selectedKeys.length, start + chunkSize);
            if (start >= selectedKeys.length) return { items: [], hasMore: false };

            var items = [];
            for (var kIdx = start; kIdx < end; kIdx++) {
                var entry = segMap[selectedKeys[kIdx]] || {};
                var segName = entry.segment_name;
                if (!segName) continue;
                var segRes = req("https://dm.video.qq.com/barrage/segment/" + encodeURIComponent(vid) + "/" + segName, {
                    method: "GET",
                    headers: { "User-Agent": DESKTOP_UA, "Referer": "https://v.qq.com/" },
                    timeout: 7000
                });
                var segObj = safeJsonParse(segRes && segRes.content);
                var blist = (segObj || {}).barrage_list || [];
                for (var bi = 0; bi < blist.length; bi++) {
                    var b = blist[bi] || {};
                    var txt = String(b.content || "").trim();
                    if (!txt) continue;
                    var tMs = parseInt(b.time_offset, 10) || 0;
                    var color = 0xffffff;
                    var mode = 1;
                    if (b.content_style) {
                        var cs = (typeof b.content_style === "string") ? safeJsonParse(b.content_style) : b.content_style;
                        if (cs) {
                            if (cs.color) color = parseHexColor(cs.color);
                            else if (cs.gradient_colors && cs.gradient_colors[0]) color = parseHexColor(cs.gradient_colors[0]);
                            if (cs.position === 2) mode = 5;
                            else if (cs.position === 3) mode = 4;
                        }
                    }
                    items.push([tMs, mode, color, txt]);
                }
            }
            return { items: items, hasMore: end < selectedKeys.length };
        }

        // ==================== 2. iQiyi (爱奇艺) ====================

        function searchIqiyi(q) {
            var kw = (q.keywords && q.keywords[0]) || q.canonicalTitle || "";
            if (!kw) return [];
            var targetEp = Math.max(1, q.episodeIndex || 1);
            var url = "https://mesh.if.iqiyi.com/portal/lw/search/homePageV3?key=" + encodeURIComponent(kw) +
                "&current_page=1&mode=1&source=input&suggest=&version=13.072.22293&pageNum=1&pageSize=10";
            var res = req(url, {
                method: "GET",
                headers: { "User-Agent": DESKTOP_UA, "Referer": "https://www.iqiyi.com/" },
                timeout: 8000
            });
            var root = safeJsonParse(res && res.content);
            var templates = (((root || {}).data || {}).templates) || [];
            var out = [];

            for (var ti = 0; ti < templates.length && out.length < 12; ti++) {
                var ai = (templates[ti] || {}).albumInfo;
                if (!ai) continue;
                var albumTitle = stripTags(ai.title || "");
                if (!albumTitle) continue;
                var videos = ai.videos || [];
                var foundTargetInVideos = false;

                if (videos.length > 0) {
                    for (var vi = 0; vi < videos.length; vi++) {
                        var v = videos[vi] || {};
                        var tvid = String(v.qipuId || v.tvId || "").trim();
                        if (!tvid || tvid === "0") continue;
                        var epNo = parseEpisodeNum(v.number || v.title, vi + 1);
                        if (epNo === targetEp) foundTargetInVideos = true;
                        if (Math.abs(epNo - targetEp) <= 2 || videos.length <= 4) {
                            out.push({
                                platform: "iqiyi",
                                targetToken: tvid,
                                mediaTitle: albumTitle,
                                episodeTitle: stripTags(v.title || ("第 " + epNo + " 集")),
                                episodeNumber: epNo,
                                durationSeconds: parseDurationText(v.duration),
                                estimatedCount: 1100
                            });
                        }
                    }
                } else if (ai.qipuId && targetEp === 1) {
                    out.push({
                        platform: "iqiyi",
                        targetToken: String(ai.qipuId),
                        mediaTitle: albumTitle,
                        episodeTitle: "正片",
                        episodeNumber: 1,
                        durationSeconds: parseDurationText(ai.duration),
                        estimatedCount: 950
                    });
                    foundTargetInVideos = true;
                }

                if (!foundTargetInVideos && ai.qipuId && videos.length > 1) {
                    var pageNo = Math.max(1, Math.ceil(targetEp / 200));
                    var listUrl = "https://pcw-api.iqiyi.com/albums/album/avlistinfo?aid=" + encodeURIComponent(String(ai.qipuId)) +
                        "&size=200&page=" + pageNo;
                    var lRes = req(listUrl, {
                        method: "GET",
                        headers: { "User-Agent": DESKTOP_UA, "Referer": "https://www.iqiyi.com/" },
                        timeout: 7000
                    });
                    var lRoot = safeJsonParse(lRes && lRes.content);
                    var epList = (((lRoot || {}).data || {}).epsodelist) || [];
                    for (var li = 0; li < epList.length; li++) {
                        var item = epList[li] || {};
                        var itemTvId = String(item.tvId || item.qipuId || "").trim();
                        if (!itemTvId) continue;
                        var ord = parseInt(item.order, 10) || (li + 1);
                        if (Math.abs(ord - targetEp) <= 1) {
                            out.push({
                                platform: "iqiyi",
                                targetToken: itemTvId,
                                mediaTitle: albumTitle,
                                episodeTitle: stripTags(item.name || item.subtitle || ("第 " + ord + " 集")),
                                episodeNumber: ord,
                                durationSeconds: parseDurationText(item.duration),
                                estimatedCount: 1100
                            });
                        }
                    }
                }
                if (out.some(function(h) { return h.episodeNumber === targetEp; })) break;
            }
            return out;
        }

        function fetchIqiyiChunk(tvIdRaw, chunkIdx, expectedDurSec) {
            var cleanId = String(tvIdRaw || "").replace(/\D/g, "");
            if (cleanId.length < 4) return { items: [], hasMore: false };
            var s1 = cleanId.slice(-4, -2);
            var s2 = cleanId.slice(-2);
            var totalParts = expectedDurSec > 300 ? Math.min(24, Math.max(4, Math.ceil(expectedDurSec / 300))) : 16;
            var chunkParts = 12;
            var startPart = chunkIdx * chunkParts + 1;
            var endPart = Math.min(totalParts, startPart + chunkParts - 1);
            if (startPart > totalParts) return { items: [], hasMore: false };

            var items = [];
            var reachedEnd = false;
            for (var part = startPart; part <= endPart; part++) {
                var zUrl = "https://cmts.iqiyi.com/bullet/" + s1 + "/" + s2 + "/" + cleanId + "_300_" + part + ".z";
                var res = req(zUrl, {
                    method: "GET",
                    buffer: 2,
                    headers: { "User-Agent": DESKTOP_UA, "Referer": "https://www.iqiyi.com/" },
                    timeout: 7000
                });
                if (!res || res.code !== 200 || !res.content) {
                    reachedEnd = true;
                    break;
                }
                var inflatedB64 = "";
                try {
                    inflatedB64 = zlibInflate("inflate", res.content);
                } catch (_) {
                    globalThis.__drpyUnsupported = null;
                    try {
                        inflatedB64 = zlibInflate("inflateRaw", res.content);
                    } catch (_2) {
                        globalThis.__drpyUnsupported = null;
                        inflatedB64 = "";
                    }
                }
                if (!inflatedB64) continue;
                var xml = b64ToUtf8(inflatedB64);
                if (!xml) continue;
                var blockRe = /<bulletInfo>([\s\S]*?)<\/bulletInfo>/g;
                var m;
                while ((m = blockRe.exec(xml)) !== null) {
                    var blk = m[1];
                    var cm = blk.match(/<content>([\s\S]*?)<\/content>/);
                    if (!cm) continue;
                    var text = unescapeXml(cm[1]);
                    if (!text) continue;
                    var tm = blk.match(/<showTime>(\d+(?:\.\d+)?)<\/showTime>/);
                    var tMs = tm ? Math.round(parseFloat(tm[1]) * 1000) : 0;
                    var colM = blk.match(/<color>([0-9a-fA-F]{6})<\/color>/);
                    var color = colM ? parseHexColor(colM[1]) : 0xffffff;
                    var posM = blk.match(/<position>(\d+)<\/position>/);
                    var posVal = posM ? parseInt(posM[1], 10) : 0;
                    var mode = (posVal === 1) ? 5 : ((posVal === 2) ? 4 : 1);
                    items.push([tMs, mode, color, text]);
                }
            }
            return { items: items, hasMore: !reachedEnd && endPart < totalParts };
        }

        // ==================== 3. MangoTV (芒果TV) ====================

        function searchMgtv(q) {
            var kw = (q.keywords && q.keywords[0]) || q.canonicalTitle || "";
            if (!kw) return [];
            var targetEp = Math.max(1, q.episodeIndex || 1);
            var url = "https://api.so.360kan.com/index?force_v=1&kw=" + encodeURIComponent(kw) +
                "&from=&pageno=1&v_ap=1&tab=all&cb=&site=imgo";
            var res = req(url, {
                method: "GET",
                headers: { "User-Agent": DESKTOP_UA, "Referer": "https://so.360kan.com/" },
                timeout: 8000
            });
            var root = safeJsonParse(res && res.content);
            var rows = ((((root || {}).data || {}).longData || {}).rows) || [];
            var out = [];

            for (var ri = 0; ri < Math.min(4, rows.length); ri++) {
                var row = rows[ri] || {};
                var showTitle = stripTags(row.titleTxt || row.title || "");
                if (!showTitle) continue;
                var pl = row.playlinks || {};
                var links = pl.imgo || row.seriesPlaylinks || [];
                if (typeof links === "string") {
                    var sm = links.match(/\/b\/(\d+)\/(\d+)\.html/);
                    if (sm) {
                        out.push({
                            platform: "mgtv",
                            targetToken: sm[1] + ":" + sm[2],
                            mediaTitle: showTitle,
                            episodeTitle: "正片",
                            episodeNumber: 1,
                            durationSeconds: 0,
                            estimatedCount: showTitle === kw ? 1100 : 750
                        });
                    }
                    continue;
                }
                if (Array.isArray(links)) {
                    for (var li = 0; li < links.length; li++) {
                        var lk = links[li] || {};
                        var u = String(lk.url || "");
                        var um = u.match(/\/b\/(\d+)\/(\d+)\.html/);
                        if (!um) continue;
                        var parsedNo = parseEpisodeNum(lk.playlink_num || lk.period_alias || lk.name, li + 1);
                        var isPosMatch = (li + 1 === targetEp);
                        if (Math.abs(parsedNo - targetEp) <= 2 || links.length <= 6 || isPosMatch) {
                            var effEpNo = (Math.abs(parsedNo - targetEp) <= 2) ? parsedNo : (isPosMatch ? targetEp : parsedNo);
                            out.push({
                                platform: "mgtv",
                                targetToken: um[1] + ":" + um[2],
                                mediaTitle: showTitle,
                                episodeTitle: stripTags(lk.period_alias || lk.name || ("第 " + effEpNo + " 期/集")),
                                episodeNumber: effEpNo,
                                durationSeconds: 0,
                                estimatedCount: showTitle === kw ? 1100 : 750
                            });
                        }
                    }
                }
            }
            return out;
        }

        function fetchMgtvChunk(token, chunkIdx, expectedDurSec) {
            var parts = String(token || "").split(":");
            if (parts.length < 2) return { items: [], hasMore: false };
            var cid = parts[0], vid = parts[1];
            var totalMins = expectedDurSec > 120 ? Math.min(90, Math.max(10, Math.ceil(expectedDurSec / 60))) : 45;
            var stride = totalMins > 40 ? Math.ceil(totalMins / 40) : 1;
            var sampleMins = [];
            for (var m = 0; m < totalMins; m += stride) sampleMins.push(m);

            var chunkSize = 20;
            var start = chunkIdx * chunkSize;
            var end = Math.min(sampleMins.length, start + chunkSize);
            if (start >= sampleMins.length) return { items: [], hasMore: false };

            var items = [];
            for (var idx = start; idx < end; idx++) {
                var timeMsParam = sampleMins[idx] * 60000;
                var url = "https://galaxy.bz.mgtv.com/cdn/opbarrage?version=3.0.0&vid=" + encodeURIComponent(vid) +
                    "&cid=" + encodeURIComponent(cid) + "&time=" + timeMsParam;
                var res = req(url, {
                    method: "GET",
                    headers: { "User-Agent": DESKTOP_UA, "Referer": "https://www.mgtv.com/" },
                    timeout: 7000
                });
                var obj = safeJsonParse(res && res.content);
                var arr = (((obj || {}).data || {}).items) || [];
                for (var ai = 0; ai < arr.length; ai++) {
                    var it = arr[ai] || {};
                    var txt = String(it.content || "").trim();
                    if (!txt) continue;
                    var tMs = parseInt(it.time, 10) || 0;
                    var mode = (it.type === 1) ? 5 : ((it.type === 2) ? 4 : 1);
                    items.push([tMs, mode, 0xffffff, txt]);
                }
            }
            return { items: items, hasMore: end < sampleMins.length };
        }

        // ==================== 4. Bilibili (哔哩哔哩 PGC + Duration-Gated UGC) ====================

        function ensureBiliBuvid() {
            if (globalThis.__marcoBiliSpiB3) return globalThis.__marcoBiliSpiB3;
            try {
                var spi = req("https://api.bilibili.com/x/frontend/finger/spi", {
                    method: "GET",
                    headers: { "User-Agent": DESKTOP_UA, "Referer": "https://www.bilibili.com/" },
                    timeout: 4000
                });
                var d = ((safeJsonParse(spi && spi.content) || {}).data) || {};
                if (d.b_3) {
                    globalThis.__marcoBiliSpiB3 = String(d.b_3);
                    return globalThis.__marcoBiliSpiB3;
                }
            } catch (_) {}
            globalThis.__marcoBiliSpiB3 = BILI_BUVID;
            return BILI_BUVID;
        }

        function biliHeaders(acceptJson) {
            return {
                "User-Agent": DESKTOP_UA,
                "Referer": "https://www.bilibili.com/",
                "Accept": acceptJson ? "application/json" : "text/xml, application/xml, */*",
                "Cookie": "buvid3=" + ensureBiliBuvid() + "; b_nut=1700000000"
            };
        }

        function searchBilibili(q) {
            var kw = (q.keywords && q.keywords[0]) || q.canonicalTitle || "";
            if (!kw) return [];
            var targetEp = Math.max(1, q.episodeIndex || 1);
            var expectedDur = q.expectedDurationSeconds || 0;
            var out = [];
            var types = ["media_bangumi", "media_ft"];

            for (var ti = 0; ti < types.length; ti++) {
                var sUrl = "https://api.bilibili.com/x/web-interface/search/type?search_type=" + types[ti] +
                    "&keyword=" + encodeURIComponent(kw);
                var sRes = req(sUrl, { method: "GET", headers: biliHeaders(true), timeout: 8000 });
                var sRoot = safeJsonParse(sRes && sRes.content);
                var list = (((sRoot || {}).data || {}).result) || [];
                for (var li = 0; li < Math.min(3, list.length); li++) {
                    var item = list[li] || {};
                    var showTitle = stripTags(item.title || "");
                    var seasonId = String(item.season_id || "").trim();
                    var eps = item.eps || [];
                    var matchedTarget = false;
                    for (var ei = 0; ei < eps.length; ei++) {
                        var ep = eps[ei] || {};
                        var cid = String(ep.cid || "").trim();
                        if (!cid) continue;
                        var epTitle = stripTags(ep.long_title || ep.title || ("第 " + (ei + 1) + " 集"));
                        var epNo = parseEpisodeNum(ep.title || epTitle, ei + 1);
                        if (epNo === targetEp) matchedTarget = true;
                        if (Math.abs(epNo - targetEp) <= 2 || eps.length <= 4) {
                            out.push({
                                platform: "bilibili",
                                targetToken: cid,
                                mediaTitle: showTitle,
                                episodeTitle: epTitle,
                                episodeNumber: epNo,
                                durationSeconds: 0,
                                estimatedCount: parseInt(ep.dm || item.danmaku || 1000, 10) || 1000
                            });
                        }
                    }
                    if (!matchedTarget && seasonId) {
                        var seaRes = req("https://api.bilibili.com/pgc/view/web/season?season_id=" + encodeURIComponent(seasonId), {
                            method: "GET",
                            headers: biliHeaders(true),
                            timeout: 8000
                        });
                        var seaRoot = safeJsonParse(seaRes && seaRes.content);
                        var seaEps = (((seaRoot || {}).result || {}).episodes) || [];
                        for (var si = 0; si < seaEps.length; si++) {
                            var sep = seaEps[si] || {};
                            var scid = String(sep.cid || "").trim();
                            if (!scid) continue;
                            var sepNo = parseEpisodeNum(sep.title || sep.long_title, si + 1);
                            if (Math.abs(sepNo - targetEp) <= 1) {
                                var st = [stripTags(sep.title), stripTags(sep.long_title)].filter(Boolean).join(" ");
                                out.push({
                                    platform: "bilibili",
                                    targetToken: scid,
                                    mediaTitle: showTitle,
                                    episodeTitle: st || ("第 " + sepNo + " 集"),
                                    episodeNumber: sepNo,
                                    durationSeconds: Math.round((parseInt(sep.duration, 10) || 0) / 1000),
                                    estimatedCount: 1200
                                });
                            }
                        }
                    }
                }
            }

            if (out.length === 0) {
                var vKw = targetEp > 1 ? (kw + " 第" + targetEp + "集") : kw;
                var vUrl = "https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword=" + encodeURIComponent(vKw);
                var vRes = req(vUrl, { method: "GET", headers: biliHeaders(true), timeout: 8000 });
                var vRoot = safeJsonParse(vRes && vRes.content);
                var vList = (((vRoot || {}).data || {}).result) || [];
                for (var vi = 0; vi < Math.min(3, vList.length); vi++) {
                    var vItem = vList[vi] || {};
                    var bvid = String(vItem.bvid || "").trim();
                    if (!bvid) continue;
                    var vTitle = stripTags(vItem.title || "");
                    if (/预告|解说|盘点|混剪|反应|reaction|吐槽/i.test(vTitle) && expectedDur >= 600) continue;
                    var vDur = parseDurationText(vItem.duration);
                    if (expectedDur >= 900 && vDur > 0 && vDur < 300) continue;
                    if (expectedDur >= 900 && vDur > 0 && Math.abs(vDur - expectedDur) > expectedDur * 0.45) continue;

                    var dRes = req("https://api.bilibili.com/x/web-interface/view?bvid=" + encodeURIComponent(bvid), {
                        method: "GET",
                        headers: biliHeaders(true),
                        timeout: 7000
                    });
                    var dData = ((safeJsonParse(dRes && dRes.content) || {}).data) || {};
                    var pages = dData.pages || [];
                    if (pages.length > 1) {
                        for (var pi = 0; pi < pages.length; pi++) {
                            var pg = pages[pi] || {};
                            var pCid = String(pg.cid || "").trim();
                            if (!pCid) continue;
                            var pNo = parseEpisodeNum(pg.part, pi + 1);
                            if (Math.abs(pNo - targetEp) <= 1 || (pi + 1 === targetEp)) {
                                out.push({
                                    platform: "bilibili",
                                    targetToken: pCid,
                                    mediaTitle: vTitle,
                                    episodeTitle: stripTags(pg.part || ("P" + (pi + 1))),
                                    episodeNumber: pNo,
                                    durationSeconds: parseInt(pg.duration, 10) || vDur,
                                    estimatedCount: parseInt(vItem.danmaku || 400, 10) || 400
                                });
                            }
                        }
                    } else if (dData.cid) {
                        out.push({
                            platform: "bilibili",
                            targetToken: String(dData.cid),
                            mediaTitle: vTitle,
                            episodeTitle: "正片",
                            episodeNumber: targetEp,
                            durationSeconds: parseInt(dData.duration, 10) || vDur,
                            estimatedCount: parseInt(vItem.danmaku || 400, 10) || 400
                        });
                    }
                }
            }
            return out;
        }

        function fetchBilibiliChunk(cid) {
            var h = biliHeaders(false);
            h["Accept-Encoding"] = "identity";
            var res = req("https://api.bilibili.com/x/v1/dm/list.so?oid=" + encodeURIComponent(String(cid)), {
                method: "GET",
                buffer: 2,
                headers: h,
                timeout: 10000
            });
            if (!res || res.code !== 200 || !res.content) return { items: [], hasMore: false };
            var xml = "";
            var direct = b64ToUtf8(res.content);
            if (direct.indexOf("<d ") >= 0 || direct.indexOf("<?xml") >= 0) {
                xml = direct;
            } else {
                try { xml = b64ToUtf8(zlibInflate("raw", res.content)); } catch (_) {}
                if (!xml) {
                    try { xml = b64ToUtf8(zlibInflate("zlib", res.content)); } catch (_) {}
                }
            }
            if (!xml) return { items: [], hasMore: false };
            var items = [];
            var re = /<d\s+p="([^"]+)"[^>]*>([\s\S]*?)<\/d>/g;
            var m;
            while ((m = re.exec(xml)) !== null) {
                var pParts = m[1].split(",");
                if (pParts.length < 4) continue;
                var txt = unescapeXml(m[2]);
                if (!txt) continue;
                var tMs = Math.max(0, Math.round((parseFloat(pParts[0]) || 0) * 1000));
                var mode = parseInt(pParts[1], 10) || 1;
                var color = (parseInt(pParts[3], 10) || 0xffffff) & 0xffffff;
                items.push([tMs, mode, color, txt]);
            }
            return { items: items, hasMore: false };
        }

        // ==================== Entry Points ====================

        globalThis.__marcoDanmuSearchPlatform = function(platform, queryJson) {
            var q = safeJsonParse(queryJson) || {};
            var hits = [];
            try {
                if (platform === "tencent") hits = searchTencent(q);
                else if (platform === "iqiyi") hits = searchIqiyi(q);
                else if (platform === "mgtv") hits = searchMgtv(q);
                else if (platform === "bilibili") hits = searchBilibili(q);
                else if (platform === "custom" && typeof globalThis.marcoCustomDanmuSearch === "function") {
                    hits = globalThis.marcoCustomDanmuSearch(q) || [];
                }
            } catch (_) {
                hits = [];
            }
            return JSON.stringify(Array.isArray(hits) ? hits : []);
        };

        globalThis.__marcoDanmuFetchChunk = function(platform, token, chunkIdx, expectedDurSec) {
            var out = { items: [], hasMore: false };
            try {
                if (platform === "tencent") out = fetchTencentChunk(token, chunkIdx || 0);
                else if (platform === "iqiyi") out = fetchIqiyiChunk(token, chunkIdx || 0, expectedDurSec || 0);
                else if (platform === "mgtv") out = fetchMgtvChunk(token, chunkIdx || 0, expectedDurSec || 0);
                else if (platform === "bilibili") out = fetchBilibiliChunk(token);
                else if (platform === "custom" && typeof globalThis.marcoCustomDanmuFetch === "function") {
                    var res = globalThis.marcoCustomDanmuFetch(token, chunkIdx || 0, expectedDurSec || 0);
                    if (res && Array.isArray(res.items)) out = res;
                }
            } catch (_) {
                out = { items: [], hasMore: false };
            }
            return JSON.stringify(out);
        };
    })();
    """#
}
