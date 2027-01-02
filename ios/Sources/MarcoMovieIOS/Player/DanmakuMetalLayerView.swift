// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — RenderServer GPU-Animated Core Animation Danmaku Renderer
// Offloads all per-frame bullet motion to iOS RenderServer (`CABasicAnimation` + container
// `CAMediaTiming` pause/resume), paired with a 30Hz low-overhead spawn/recycle scheduler,
// zero synchronous Main-Thread CoreText cache-miss renders, O(1) bitmask lane admission,
// and lock-minimized generation-LRU bitmap caching.

import CoreGraphics
import CoreText
import Foundation
import MarcoIOSCore
import QuartzCore
import UIKit

// MARK: - Weak CADisplayLink Proxy & Nonisolated Lifecycle Helpers (Swift 6 Safe)

@MainActor
private final class DanmakuDisplayLinkProxy: NSObject {
    weak var target: DanmakuMetalLayerView?

    init(target: DanmakuMetalLayerView) {
        self.target = target
    }

    @objc func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard let target = target else {
            link.invalidate()
            return
        }
        target.stepFrame(link)
    }
}

private final class DanmakuGenerationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    @discardableResult
    func bump() -> UInt64 {
        lock.lock()
        generation &+= 1
        let next = generation
        lock.unlock()
        return next
    }

    func current() -> UInt64 {
        lock.lock()
        let cur = generation
        lock.unlock()
        return cur
    }
}

private final class DanmakuObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func append(_ token: NSObjectProtocol) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        let snapshot = tokens
        tokens.removeAll()
        lock.unlock()
        for token in snapshot {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

private final class DanmakuFontCache: @unchecked Sendable {
    private let lock = NSLock()
    private var semiboldFonts: [Int: CTFont] = [:]

    func semiboldCTFont(ofSize fontSize: CGFloat) -> CTFont {
        let fontDeciPt = Int((fontSize * 10.0).rounded())
        lock.lock()
        if let hit = semiboldFonts[fontDeciPt] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let resolvedSize = CGFloat(fontDeciPt) / 10.0
        let created = UIFont.systemFont(ofSize: resolvedSize, weight: .semibold) as CTFont

        lock.lock()
        if semiboldFonts.count >= 32 {
            semiboldFonts.removeAll(keepingCapacity: true)
        }
        semiboldFonts[fontDeciPt] = created
        lock.unlock()
        return created
    }
}

// MARK: - Thread-Safe Lock-Minimized Generation-LRU CoreText Bitmap Cache

private struct DanmakuBitmapCacheKey: Hashable, Sendable {
    let text: String
    let colorRgb: UInt32
    let fontDeciPt: Int
    let scaleDeci: Int
}

private struct DanmakuRenderedBitmap: @unchecked Sendable {
    let cgImage: CGImage
    let pointSize: CGSize
    let byteCost: Int
}

private final class DanmakuBitmapCache: @unchecked Sendable {
    private struct CacheSlot {
        var bitmap: DanmakuRenderedBitmap
        var accessSeq: UInt64
    }

    private let lock = NSLock()
    private var entries: [DanmakuBitmapCacheKey: CacheSlot] = [:]
    private var nextSeq: UInt64 = 1
    private var totalBytes: Int = 0
    private let maxEntries: Int
    private let maxBytes: Int

    init(maxEntries: Int = 320, maxBytes: Int = 28 * 1024 * 1024) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
        self.entries.reserveCapacity(maxEntries + 16)
    }

    func get(_ key: DanmakuBitmapCacheKey) -> DanmakuRenderedBitmap? {
        lock.lock()
        guard var slot = entries[key] else {
            lock.unlock()
            return nil
        }
        nextSeq &+= 1
        slot.accessSeq = nextSeq
        entries[key] = slot
        let hit = slot.bitmap
        lock.unlock()
        return hit
    }

    func contains(_ key: DanmakuBitmapCacheKey) -> Bool {
        lock.lock()
        let exists = entries[key] != nil
        lock.unlock()
        return exists
    }

    func insert(_ bitmap: DanmakuRenderedBitmap, for key: DanmakuBitmapCacheKey) {
        guard key.text.utf16.count <= 120, bitmap.byteCost <= (maxBytes / 4) else { return }
        var evictedBitmaps: [DanmakuRenderedBitmap] = []

        lock.lock()
        nextSeq &+= 1
        let seq = nextSeq
        if let existing = entries[key] {
            totalBytes = max(0, totalBytes - existing.bitmap.byteCost) + bitmap.byteCost
            entries[key] = CacheSlot(bitmap: bitmap, accessSeq: seq)
            lock.unlock()
            _ = existing.bitmap
            return
        }

        entries[key] = CacheSlot(bitmap: bitmap, accessSeq: seq)
        totalBytes += bitmap.byteCost

        while entries.count > maxEntries || totalBytes > maxBytes {
            var oldestKey: DanmakuBitmapCacheKey?
            var oldestSeq: UInt64 = .max
            for (k, v) in entries where v.accessSeq < oldestSeq {
                oldestSeq = v.accessSeq
                oldestKey = k
            }
            guard let victimKey = oldestKey, let removed = entries.removeValue(forKey: victimKey) else {
                break
            }
            totalBytes = max(0, totalBytes - removed.bitmap.byteCost)
            evictedBitmaps.append(removed.bitmap)
        }
        lock.unlock()

        // Deallocate evicted CGImage buffers outside NSLock so Main-Thread cache reads never stall.
        evictedBitmaps.removeAll()
    }

    func clear() {
        var cleared: [DanmakuBitmapCacheKey: CacheSlot] = [:]
        lock.lock()
        swap(&cleared, &entries)
        totalBytes = 0
        lock.unlock()
        cleared.removeAll()
    }
}

// MARK: - RenderServer GPU-Animated Danmaku Overlay View

/// Hardware-composited danmaku view whose scrolling motion runs 100% on iOS `RenderServer`
/// via `CABasicAnimation(keyPath: "position.x")` and container `CAMediaTiming` (`stageLayer`),
/// while a lightweight 30Hz scheduler spawns background-rasterized bitmaps and recycles expired layers.
public final class DanmakuMetalLayerView: UIView {
    private struct ActiveDanmakuNode {
        let layer: CALayer
        let mode: DanmuMode
        let laneIndex: Int
        let width: CGFloat
        let height: CGFloat
        var startX: CGFloat
        let y: CGFloat
        let velocityPxPerSec: CGFloat
        let spawnStageTime: CFTimeInterval
        let expireStageTime: CFTimeInterval

        func currentX(atStageTime stageTime: CFTimeInterval) -> CGFloat {
            guard mode == .scroll else { return startX }
            let elapsed = max(0.0, stageTime - spawnStageTime)
            return startX - velocityPxPerSec * CGFloat(elapsed)
        }
    }

    private static let scrollAnimationKey = "marco.danmaku.scroll.x"
    private static let maxPoolSize = 96
    private static let maxSimultaneousActive = 90
    private static let maxSpawnsPerFrame = 6
    private static let lookaheadPreRasterCount = 64
    private static let sameTickStaggerStepX: CGFloat = 18.0
    private static let horizontalLaneGap: CGFloat = 28.0
    private static let topSafeInset: CGFloat = 10.0
    private static let bottomSafeInset: CGFloat = 64.0

    public private(set) var settings: DanmuSettings = DanmuSettings()

    /// Soft top lane inset applied while the player top HUD bar is visible, avoiding Auto Layout
    /// constraint shifts that would jump in-flight danmaku vertically.
    public var topHudOcclusionInset: CGFloat = 0

    public var isDanmakuEnabled: Bool = true {
        didSet {
            guard oldValue != isDanmakuEnabled else { return }
            isHidden = !isDanmakuEnabled
            if !isDanmakuEnabled {
                recycleAllActiveNodes()
            } else if !comments.isEmpty {
                seekCursor(toMs: currentInterpolatedTimeMs())
            }
            syncStageMotionAndDisplayLink()
        }
    }

    public var loadedCommentCount: Int {
        comments.count
    }

    public var activeBulletCountForTesting: Int {
        activeNodes.count
    }

    public var hasGpuScrollAnimationsForTesting: Bool {
        activeNodes.contains {
            $0.mode == .scroll && $0.layer.animation(forKey: Self.scrollAnimationKey) != nil
        }
    }

    private let stageLayer = CALayer()
    private var isStageMotionPaused: Bool = false

    private var comments: [DanmuComment] = []
    private var nextCommentIndex: Int = 0
    private var deferredMissIndex: Int = -1
    private var deferredMissTicks: Int = 0
    private var lastPreRasterEndIndex: Int = -1
    private var blockFilter = DanmuBlockFilter(rules: [])

    private let bitmapCache = DanmakuBitmapCache()
    private let preRasterQueue = DispatchQueue(
        label: "com.pilipala.marcomovie.danmaku.preraster",
        qos: .userInitiated
    )
    private nonisolated let generationToken = DanmakuGenerationToken()
    private nonisolated let observerBag = DanmakuObserverBag()

    private var activeNodes: [ActiveDanmakuNode] = []
    private var recycledLayers: [CALayer] = []

    private var displayLink: CADisplayLink?

    private var isExternallyPaused: Bool = false
    private var isAppBackgrounded: Bool = false
    private var backgroundedAtPlaybackMs: Int64 = -1
    private var isPlaybackPlaying: Bool = false
    private var playbackRate: Float = 1.0
    private var playbackAnchorMs: Int64 = 0
    private var playbackAnchorHostTime: CFTimeInterval = 0
    private var lastSubmittedPlaybackMs: Int64 = -1

    // MARK: - Init & Lifecycle

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        generationToken.bump()
        observerBag.removeAll()
    }

    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.allowsGroupOpacity = false

        stageLayer.anchorPoint = .zero
        stageLayer.frame = bounds
        stageLayer.allowsGroupOpacity = false
        layer.addSublayer(stageLayer)

        let center = NotificationCenter.default
        observerBag.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    self.isAppBackgrounded = true
                    self.backgroundedAtPlaybackMs = self.playbackAnchorMs
                    self.syncStageMotionAndDisplayLink()
                }
            }
        )
        observerBag.append(
            center.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    self.isAppBackgrounded = false
                    self.rebaseAfterForegroundRestoreIfNeeded()
                    self.syncStageMotionAndDisplayLink()
                }
            }
        )
        observerBag.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    self.isAppBackgrounded = false
                    self.rebaseAfterForegroundRestoreIfNeeded()
                    self.syncStageMotionAndDisplayLink()
                }
            }
        )
        observerBag.append(
            center.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.bitmapCache.clear()
                }
            }
        )
    }

    private func rebaseAfterForegroundRestoreIfNeeded() {
        let now = CACurrentMediaTime()
        playbackAnchorHostTime = now
        if backgroundedAtPlaybackMs >= 0 {
            let bgMs = backgroundedAtPlaybackMs
            backgroundedAtPlaybackMs = -1
            let latestMs = lastSubmittedPlaybackMs >= 0 ? lastSubmittedPlaybackMs : playbackAnchorMs
            if abs(latestMs - bgMs) > 2_000 {
                playbackAnchorMs = latestMs
                recycleAllActiveNodes()
                seekCursor(toMs: latestMs)
            }
        }
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            invalidateDisplayLink()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        let scale = resolvedScreenScale()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stageLayer.frame = bounds
        for node in activeNodes {
            node.layer.contentsScale = scale
        }
        for pooled in recycledLayers {
            pooled.contentsScale = scale
        }
        CATransaction.commit()
        syncStageMotionAndDisplayLink()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stageLayer.frame = bounds
        CATransaction.commit()
        realignPinnedNodesAfterBoundsChange()
    }

    // MARK: - Public API

    /// Replaces the loaded danmaku track with `comments` (auto-sorted, filtered, and deduplicated).
    public func load(comments newComments: [DanmuComment]) {
        let prepared = DanmuService.prepareCommentsForPlayback(
            newComments,
            blockRules: settings.blockRules
        )
        loadPrepared(comments: prepared)
    }

    /// Installs an already off-main-thread prepared (`prepareCommentsForPlayback`) danmaku track
    /// in O(1) main-thread time and kicks off background lookahead glyph pre-rasterization.
    public func loadPrepared(comments preparedComments: [DanmuComment]) {
        generationToken.bump()
        recycleAllActiveNodes()
        blockFilter = DanmuBlockFilter(rules: settings.blockRules)
        comments = preparedComments
        deferredMissIndex = -1
        deferredMissTicks = 0
        lastPreRasterEndIndex = -1
        seekCursor(toMs: currentInterpolatedTimeMs())
        syncStageMotionAndDisplayLink()
    }

    /// Updates active playback rate (`0.5x–3.0x`) while preserving smooth monotonic interpolation.
    public func setPlaybackRate(_ rate: Float) {
        let safeRate = (rate.isFinite && rate > 0.1) ? min(max(rate, 0.25), 5.0) : 1.0
        guard abs(safeRate - playbackRate) > 0.005 else { return }
        let now = CACurrentMediaTime()
        playbackAnchorMs = currentInterpolatedTimeMs(atHostTime: now)
        playbackAnchorHostTime = now
        playbackRate = safeRate
    }

    /// Immediately flushes in-flight bullets and repositions the danmaku cursor for an explicit seek.
    public func handleSeek(toMs ms: Int64, isPlaying: Bool) {
        let now = CACurrentMediaTime()
        let clampedMs = max(0, ms)
        lastSubmittedPlaybackMs = clampedMs
        isPlaybackPlaying = isPlaying
        playbackAnchorMs = clampedMs
        playbackAnchorHostTime = now
        recycleAllActiveNodes()
        seekCursor(toMs: clampedMs)
        syncStageMotionAndDisplayLink()
    }

    /// Synchronizes playback clock with the active player engine using monotonic PLL drift slewing
    /// so 80ms–250ms `time-pos` main-thread dispatch jitter never causes backward/forward danmaku bursts.
    public func updatePlaybackTime(ms: Int64, isPlaying: Bool, playbackRate: Float? = nil) {
        let now = CACurrentMediaTime()
        let clampedMs = max(0, ms)
        let prevMs = lastSubmittedPlaybackMs
        let wasPlaying = isPlaybackPlaying

        let effectiveRate: Float
        if let explicitRate = playbackRate, explicitRate.isFinite, explicitRate > 0.1 {
            effectiveRate = min(max(explicitRate, 0.25), 5.0)
        } else {
            effectiveRate = self.playbackRate
        }
        let elapsedSinceAnchorSec = playbackAnchorHostTime > 0 ? min(max(0.0, now - playbackAnchorHostTime), 2.0) : 0.0
        let expectedStepMs = Int64((elapsedSinceAnchorSec * Double(effectiveRate) * 1000.0).rounded())

        let didJumpBackward = prevMs >= 0 && clampedMs < prevMs - 1_200
        let didJumpForward = prevMs >= 0 && clampedMs > prevMs + expectedStepMs + 2_500
        let didPausedSeek = !isPlaying && !wasPlaying && prevMs >= 0 && abs(clampedMs - prevMs) > 250

        lastSubmittedPlaybackMs = clampedMs
        isPlaybackPlaying = isPlaying
        self.playbackRate = effectiveRate

        if didJumpBackward || didJumpForward || didPausedSeek {
            playbackAnchorMs = clampedMs
            playbackAnchorHostTime = now
            recycleAllActiveNodes()
            seekCursor(toMs: clampedMs)
        } else if prevMs < 0 || !wasPlaying || !isPlaying {
            playbackAnchorMs = clampedMs
            playbackAnchorHostTime = now
            if prevMs < 0 {
                seekCursor(toMs: clampedMs)
            }
        } else {
            let predictedMs = currentInterpolatedTimeMs(atHostTime: now)
            let driftMs = clampedMs - predictedMs
            if abs(driftMs) > 650 {
                playbackAnchorMs = clampedMs
            } else if driftMs >= 0 {
                playbackAnchorMs = predictedMs + (driftMs / 4)
            } else {
                playbackAnchorMs = predictedMs + (driftMs / 6)
            }
            playbackAnchorHostTime = now
        }

        syncStageMotionAndDisplayLink()
    }

    public func setPaused(_ paused: Bool) {
        guard isExternallyPaused != paused else { return }
        let now = CACurrentMediaTime()
        if paused {
            playbackAnchorMs = currentInterpolatedTimeMs(atHostTime: now)
            playbackAnchorHostTime = now
        } else {
            playbackAnchorHostTime = now
        }
        isExternallyPaused = paused
        syncStageMotionAndDisplayLink()
    }

    public func clear() {
        generationToken.bump()
        comments.removeAll()
        nextCommentIndex = 0
        deferredMissIndex = -1
        deferredMissTicks = 0
        lastPreRasterEndIndex = -1
        lastSubmittedPlaybackMs = -1
        backgroundedAtPlaybackMs = -1
        playbackAnchorMs = 0
        recycleAllActiveNodes()
        bitmapCache.clear()
        syncStageMotionAndDisplayLink()
    }

    public func applySettings(_ newSettings: DanmuSettings) {
        let offsetChanged = newSettings.timeOffsetMs != settings.timeOffsetMs
        let blockRulesChanged = newSettings.blockRules != settings.blockRules
        let fontChanged = abs(newSettings.fontSize - settings.fontSize) > 0.05
        let speedChanged = abs(newSettings.speedMultiplier - settings.speedMultiplier) > 0.02
        settings = newSettings
        blockFilter = DanmuBlockFilter(rules: newSettings.blockRules)
        if fontChanged {
            generationToken.bump()
            bitmapCache.clear()
            lastPreRasterEndIndex = -1
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let alpha = Float(newSettings.opacity)
        for node in activeNodes {
            node.layer.opacity = alpha
            switch node.mode {
            case .scroll:
                node.layer.isHidden = !newSettings.showScroll
            case .top:
                node.layer.isHidden = !newSettings.showTop
            case .bottom:
                node.layer.isHidden = !newSettings.showBottom
            }
        }
        CATransaction.commit()

        if blockRulesChanged && !comments.isEmpty {
            comments = comments.filter { !blockFilter.shouldBlock($0.text) }
            lastPreRasterEndIndex = -1
            seekCursor(toMs: currentInterpolatedTimeMs())
        } else if offsetChanged || fontChanged {
            seekCursor(toMs: currentInterpolatedTimeMs())
        } else if speedChanged {
            // New comments adopt the updated speedMultiplier while existing RenderServer animations finish smoothly.
        }
        syncStageMotionAndDisplayLink()
    }

    /// Injects an immediate on-screen comment (useful for user-sent or demo preview danmaku).
    public func sendLocalPreviewDanmaku(
        _ text: String,
        colorRgb: UInt32 = 0xFFFFFF,
        mode: DanmuMode = .scroll
    ) {
        guard isDanmakuEnabled, bounds.width > 40, bounds.height > 40 else { return }
        let comment = DanmuComment(
            id: "local_\(UUID().uuidString)",
            timeMs: Int(currentInterpolatedTimeMs()),
            mode: mode,
            colorRgb: colorRgb,
            text: text
        )
        let stageNow = currentStageMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        _ = spawnCommentIfPossible(
            comment,
            stageNow: stageNow,
            allowOverflowFallback: true,
            allowSyncRasterFallback: true,
            staggerIndex: 0
        )
        CATransaction.commit()
        syncStageMotionAndDisplayLink()
    }

    // MARK: - RenderServer Container Timing & 30Hz Scheduler DisplayLink

    private func currentStageMediaTime(atHostTime hostTime: CFTimeInterval = CACurrentMediaTime()) -> CFTimeInterval {
        if isStageMotionPaused {
            return stageLayer.timeOffset
        }
        return stageLayer.convertTime(hostTime, from: nil)
    }

    private func pauseStageMotionIfNeeded() {
        guard !isStageMotionPaused else { return }
        let pausedTime = stageLayer.convertTime(CACurrentMediaTime(), from: nil)
        stageLayer.speed = 0.0
        stageLayer.timeOffset = pausedTime
        isStageMotionPaused = true
    }

    private func resumeStageMotionIfNeeded() {
        guard isStageMotionPaused else { return }
        let pausedTime = stageLayer.timeOffset
        stageLayer.speed = 1.0
        stageLayer.timeOffset = 0.0
        stageLayer.beginTime = 0.0
        let timeSincePause = stageLayer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
        stageLayer.beginTime = timeSincePause
        isStageMotionPaused = false
    }

    private func ensureDisplayLink() {
        guard displayLink == nil else { return }
        let proxy = DanmakuDisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DanmakuDisplayLinkProxy.handleDisplayLinkTick(_:)))
        // Motion is interpolated at native 60–120Hz on RenderServer; 30Hz on Main Thread is
        // strictly for spawning due layers & recycling off-screen layers without fighting video vsync.
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        } else {
            link.preferredFramesPerSecond = 30
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func invalidateDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func syncStageMotionAndDisplayLink() {
        let shouldAnimateMotion = isDanmakuEnabled
            && !isExternallyPaused
            && !isAppBackgrounded
            && isPlaybackPlaying

        if shouldAnimateMotion {
            resumeStageMotionIfNeeded()
        } else {
            pauseStageMotionIfNeeded()
        }

        let shouldRunScheduler = shouldAnimateMotion
            && window != nil
            && (!comments.isEmpty || !activeNodes.isEmpty)

        if shouldRunScheduler {
            ensureDisplayLink()
            if displayLink?.isPaused == true {
                displayLink?.isPaused = false
            }
        } else {
            displayLink?.isPaused = true
        }
    }

    /// Manually advances one scheduler tick in unit/simulator tests when `window == nil` or CADisplayLink hasn't fired yet.
    public func stepSchedulerForTesting() {
        runSchedulerStep(hostTargetTime: CACurrentMediaTime())
    }

    // MARK: - 30Hz Spawn & Recycle Scheduler (Zero Per-Frame Layer Position Mutation)

    fileprivate func stepFrame(_ link: CADisplayLink) {
        let frameTargetTime = link.targetTimestamp > 0 ? link.targetTimestamp : link.timestamp
        runSchedulerStep(hostTargetTime: frameTargetTime)
    }

    private func runSchedulerStep(hostTargetTime: CFTimeInterval) {
        guard isDanmakuEnabled && !isExternallyPaused && !isAppBackgrounded else {
            syncStageMotionAndDisplayLink()
            return
        }

        let viewWidth = bounds.width
        guard viewWidth > 40 && bounds.height > 40 else { return }

        let stageNow = currentStageMediaTime(atHostTime: hostTargetTime)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. Recycle finished RenderServer layers (zero position updates on still-flying layers!).
        var writeIdx = 0
        for readIdx in 0..<activeNodes.count {
            let node = activeNodes[readIdx]
            if stageNow >= node.expireStageTime {
                recycleLayer(node.layer)
            } else {
                activeNodes[writeIdx] = node
                writeIdx += 1
            }
        }
        if writeIdx < activeNodes.count {
            activeNodes.removeSubrange(writeIdx..<activeNodes.count)
        }

        // 2. Emit due comments up to current interpolated playback timestamp.
        if isPlaybackPlaying && !comments.isEmpty {
            let currentMs = currentInterpolatedTimeMs(atHostTime: hostTargetTime)
            let effectiveMs = Int64(
                DanmuSegmentCache.computeEffectiveMs(
                    rawPositionMs: Int(currentMs),
                    timeOffsetMs: settings.timeOffsetMs
                )
            )
            var spawnedThisFrame = 0
            var inspectedThisFrame = 0

            while nextCommentIndex < comments.count
                && spawnedThisFrame < Self.maxSpawnsPerFrame
                && inspectedThisFrame < 18
            {
                let candidate = comments[nextCommentIndex]
                let commentTimeMs = Int64(candidate.timeMs)
                if commentTimeMs > effectiveMs {
                    break
                }

                // Fast-forward large stale gaps (e.g. after background/PiP or high-rate burst) in O(log N)
                // without consuming inspectedThisFrame budget.
                if effectiveMs < 0 || (effectiveMs - commentTimeMs) > 3_000 {
                    let prevIdx = nextCommentIndex
                    seekCursor(toMs: currentMs)
                    if nextCommentIndex <= prevIdx {
                        nextCommentIndex = prevIdx + 1
                    }
                    continue
                }

                // Drop stale comments older than 1.2s behind the effective playhead without burning budget.
                if (effectiveMs - commentTimeMs) > 1_200 {
                    nextCommentIndex += 1
                    continue
                }
                inspectedThisFrame += 1

                let outcome = spawnCommentIfPossible(
                    candidate,
                    stageNow: stageNow,
                    allowOverflowFallback: false,
                    allowSyncRasterFallback: false,
                    staggerIndex: spawnedThisFrame
                )
                switch outcome {
                case .spawned:
                    nextCommentIndex += 1
                    spawnedThisFrame += 1
                    deferredMissIndex = -1
                    deferredMissTicks = 0
                case .skippedNoLaneOrDisabled:
                    nextCommentIndex += 1
                    deferredMissIndex = -1
                    deferredMissTicks = 0
                case .deferredForBackgroundPreRaster:
                    // Never block Main Thread with CoreText CGContext allocations during playback:
                    // wait up to 2 scheduler ticks (~66ms) for preRasterQueue, then skip if still uncached.
                    if deferredMissIndex == nextCommentIndex {
                        deferredMissTicks += 1
                    } else {
                        deferredMissIndex = nextCommentIndex
                        deferredMissTicks = 1
                        scheduleLookaheadPreRasterizationIfNeeded(force: true)
                    }
                    if deferredMissTicks >= 3 || (effectiveMs - commentTimeMs) > 900 {
                        nextCommentIndex += 1
                        deferredMissIndex = -1
                        deferredMissTicks = 0
                    } else {
                        inspectedThisFrame = 18
                    }
                }
            }

            scheduleLookaheadPreRasterizationIfNeeded()
        }

        CATransaction.commit()

        if !isPlaybackPlaying && activeNodes.isEmpty {
            syncStageMotionAndDisplayLink()
        }
    }

    // MARK: - Spawning, Bitmask Lane Rejection & Background Pre-Rasterization

    private enum SpawnAttemptOutcome {
        case spawned
        case skippedNoLaneOrDisabled
        case deferredForBackgroundPreRaster
    }

    private func spawnCommentIfPossible(
        _ comment: DanmuComment,
        stageNow: CFTimeInterval,
        allowOverflowFallback: Bool,
        allowSyncRasterFallback: Bool,
        staggerIndex: Int
    ) -> SpawnAttemptOutcome {
        guard activeNodes.count < Self.maxSimultaneousActive else {
            return .skippedNoLaneOrDisabled
        }
        let cappedText = DanmakuGlyphRasterizer.cappedCommentText(comment.text)
        guard !cappedText.isEmpty else {
            return .skippedNoLaneOrDisabled
        }
        switch comment.mode {
        case .scroll where !settings.showScroll: return .skippedNoLaneOrDisabled
        case .top where !settings.showTop: return .skippedNoLaneOrDisabled
        case .bottom where !settings.showBottom: return .skippedNoLaneOrDisabled
        default: break
        }

        let fontSize = CGFloat(settings.fontSize)
        let laneHeight = ceil(fontSize * 1.42) + 6.0
        let usableHeight = max(laneHeight, bounds.height * CGFloat(settings.displayArea) - Self.topSafeInset)
        let maxLanes = min(64, min(settings.maxRows, max(1, Int(floor(usableHeight / laneHeight)))))
        let minTopLane = topHudOcclusionInset > 1.0
            ? min(max(0, maxLanes - 1), Int(ceil(topHudOcclusionInset / laneHeight)))
            : 0
        let viewWidth = bounds.width

        // 1. O(1) bitmask lane-availability pre-check BEFORE touching bitmap cache!
        var preAllocatedPinnedLane: Int?
        switch comment.mode {
        case .scroll:
            if !allowOverflowFallback && !hasPotentiallyOpenScrollLane(
                minLane: minTopLane,
                maxLanes: maxLanes,
                viewWidth: viewWidth,
                stageNow: stageNow
            ) {
                return .skippedNoLaneOrDisabled
            }
            // Fast width estimate rejects overtaking collisions before cache lookup / pre-raster wait.
            if !allowOverflowFallback {
                let estWidth = Self.estimateCommentPointWidth(text: cappedText, fontSize: fontSize)
                let baseDuration = max(4.2, min(11.0, (7.6 / max(0.5, settings.speedMultiplier))))
                let estVelocity = (viewWidth + estWidth) / CGFloat(baseDuration)
                let estStartX = viewWidth + 8.0 + CGFloat(max(0, staggerIndex)) * Self.sameTickStaggerStepX
                if allocateScrollLane(
                    minLane: minTopLane,
                    maxLanes: maxLanes,
                    incomingStartX: estStartX,
                    incomingWidth: estWidth,
                    incomingVelocity: estVelocity,
                    viewWidth: viewWidth,
                    stageNow: stageNow,
                    allowOverflowFallback: false
                ) == nil {
                    return .skippedNoLaneOrDisabled
                }
            }
        case .top:
            let pinnedLanes = max(minTopLane + 1, min(maxLanes, 5 + minTopLane))
            guard let lane = allocatePinnedLane(mode: .top, minLane: minTopLane, maxLanes: min(maxLanes, pinnedLanes)) else {
                return .skippedNoLaneOrDisabled
            }
            preAllocatedPinnedLane = lane
        case .bottom:
            let bottomMaxLanes = max(1, min(64, min(settings.maxRows, 4)))
            guard let lane = allocatePinnedLane(mode: .bottom, minLane: 0, maxLanes: bottomMaxLanes) else {
                return .skippedNoLaneOrDisabled
            }
            preAllocatedPinnedLane = lane
        }

        // 2. Fetch pre-rasterized bitmap from generation-LRU cache (zero Main-Thread rasterization during playback).
        let screenScale = resolvedScreenScale()
        let cacheKey = DanmakuGlyphRasterizer.makeBitmapCacheKey(
            text: cappedText,
            colorRgb: comment.colorRgb,
            fontSize: fontSize,
            scale: screenScale
        )
        let rendered: DanmakuRenderedBitmap
        if let cached = bitmapCache.get(cacheKey) {
            rendered = cached
        } else if allowSyncRasterFallback {
            guard let fresh = DanmakuGlyphRasterizer.renderOutlinedCommentBitmap(
                text: cappedText,
                colorRgb: comment.colorRgb,
                fontSize: fontSize,
                scale: screenScale
            ) else {
                return .skippedNoLaneOrDisabled
            }
            bitmapCache.insert(fresh, for: cacheKey)
            rendered = fresh
        } else {
            return .deferredForBackgroundPreRaster
        }

        let itemWidth = rendered.pointSize.width
        let itemHeight = rendered.pointSize.height

        switch comment.mode {
        case .scroll:
            let baseDuration = max(4.2, min(11.0, (7.6 / max(0.5, settings.speedMultiplier))))
            let velocity = max(20.0, (viewWidth + itemWidth) / CGFloat(baseDuration))
            let startX = viewWidth + 8.0 + CGFloat(max(0, staggerIndex)) * Self.sameTickStaggerStepX
            guard let lane = allocateScrollLane(
                minLane: minTopLane,
                maxLanes: maxLanes,
                incomingStartX: startX,
                incomingWidth: itemWidth,
                incomingVelocity: velocity,
                viewWidth: viewWidth,
                stageNow: stageNow,
                allowOverflowFallback: allowOverflowFallback
            ) else {
                return .skippedNoLaneOrDisabled
            }
            let y = Self.topSafeInset + CGFloat(lane) * laneHeight
            let endX = -itemWidth - 20.0
            let travelSec = CFTimeInterval((startX - endX) / velocity)
            let bitmapLayer = dequeueLayer()
            configureInActiveTransaction(
                layer: bitmapLayer,
                bitmap: rendered,
                scale: screenScale,
                x: endX,
                y: y
            )
            let anim = CABasicAnimation(keyPath: "position.x")
            anim.fromValue = startX
            anim.toValue = endX
            anim.beginTime = stageNow
            anim.duration = travelSec
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            bitmapLayer.add(anim, forKey: Self.scrollAnimationKey)

            activeNodes.append(
                ActiveDanmakuNode(
                    layer: bitmapLayer,
                    mode: .scroll,
                    laneIndex: lane,
                    width: itemWidth,
                    height: itemHeight,
                    startX: startX,
                    y: y,
                    velocityPxPerSec: velocity,
                    spawnStageTime: stageNow,
                    expireStageTime: stageNow + travelSec
                )
            )
            return .spawned

        case .top:
            guard let lane = preAllocatedPinnedLane else { return .skippedNoLaneOrDisabled }
            let y = Self.topSafeInset + CGFloat(lane) * laneHeight
            let x = floor((viewWidth - itemWidth) * 0.5)
            let holdSec = min(5.5, max(2.6, 4.0 / max(0.5, settings.speedMultiplier)))
            let bitmapLayer = dequeueLayer()
            configureInActiveTransaction(
                layer: bitmapLayer,
                bitmap: rendered,
                scale: screenScale,
                x: x,
                y: y
            )
            activeNodes.append(
                ActiveDanmakuNode(
                    layer: bitmapLayer,
                    mode: .top,
                    laneIndex: lane,
                    width: itemWidth,
                    height: itemHeight,
                    startX: x,
                    y: y,
                    velocityPxPerSec: 0,
                    spawnStageTime: stageNow,
                    expireStageTime: stageNow + holdSec
                )
            )
            return .spawned

        case .bottom:
            guard let lane = preAllocatedPinnedLane else { return .skippedNoLaneOrDisabled }
            let y = max(
                Self.topSafeInset,
                bounds.height - Self.bottomSafeInset - CGFloat(lane + 1) * laneHeight
            )
            let x = floor((viewWidth - itemWidth) * 0.5)
            let holdSec = min(5.5, max(2.6, 4.0 / max(0.5, settings.speedMultiplier)))
            let bitmapLayer = dequeueLayer()
            configureInActiveTransaction(
                layer: bitmapLayer,
                bitmap: rendered,
                scale: screenScale,
                x: x,
                y: y
            )
            activeNodes.append(
                ActiveDanmakuNode(
                    layer: bitmapLayer,
                    mode: .bottom,
                    laneIndex: lane,
                    width: itemWidth,
                    height: itemHeight,
                    startX: x,
                    y: y,
                    velocityPxPerSec: 0,
                    spawnStageTime: stageNow,
                    expireStageTime: stageNow + holdSec
                )
            )
            return .spawned
        }
    }

    private static func estimateCommentPointWidth(text: String, fontSize: CGFloat) -> CGFloat {
        var units: CGFloat = 0
        for scalar in text.unicodeScalars {
            units += (scalar.value < 0x02E0) ? 0.56 : 1.02
        }
        return min(2_048.0, max(16.0, units * fontSize + 12.0))
    }

    private func hasPotentiallyOpenScrollLane(
        minLane: Int = 0,
        maxLanes: Int,
        viewWidth: CGFloat,
        stageNow: CFTimeInterval
    ) -> Bool {
        let clampedMax = min(64, maxLanes)
        let clampedMin = max(0, min(minLane, clampedMax))
        let totalCandidateLanes = clampedMax - clampedMin
        guard totalCandidateLanes > 0 else { return false }

        let thresholdX = viewWidth - Self.horizontalLaneGap
        var blockedMask: UInt64 = 0
        var blockedCount = 0

        for node in activeNodes where node.mode == .scroll && node.laneIndex >= clampedMin && node.laneIndex < clampedMax {
            let bit: UInt64 = 1 << UInt64(node.laneIndex)
            if (blockedMask & bit) == 0 {
                let tailX = node.currentX(atStageTime: stageNow) + node.width
                if tailX > thresholdX {
                    blockedMask |= bit
                    blockedCount += 1
                    if blockedCount >= totalCandidateLanes {
                        return false
                    }
                }
            }
        }
        return blockedCount < totalCandidateLanes
    }

    private func allocateScrollLane(
        minLane: Int,
        maxLanes: Int,
        incomingStartX: CGFloat,
        incomingWidth: CGFloat,
        incomingVelocity: CGFloat,
        viewWidth: CGFloat,
        stageNow: CFTimeInterval,
        allowOverflowFallback: Bool
    ) -> Int? {
        let clampedMax = min(64, maxLanes)
        let clampedMin = max(0, min(minLane, clampedMax))
        guard clampedMax > clampedMin else { return nil }

        // Build per-lane rightmost tail snapshot in a single O(activeNodes) pass.
        var laneTailX = [CGFloat](repeating: -.greatestFiniteMagnitude, count: clampedMax)
        var laneVelocity = [CGFloat](repeating: 0, count: clampedMax)
        var laneOccupiedMask: UInt64 = 0

        for node in activeNodes where node.mode == .scroll && node.laneIndex >= clampedMin && node.laneIndex < clampedMax {
            let idx = node.laneIndex
            let tailX = node.currentX(atStageTime: stageNow) + node.width
            let bit: UInt64 = 1 << UInt64(idx)
            if (laneOccupiedMask & bit) == 0 || tailX > laneTailX[idx] {
                laneOccupiedMask |= bit
                laneTailX[idx] = tailX
                laneVelocity[idx] = node.velocityPxPerSec
            }
        }

        for lane in clampedMin..<clampedMax {
            let bit: UInt64 = 1 << UInt64(lane)
            if (laneOccupiedMask & bit) == 0 {
                return lane
            }
            let prevTailX = laneTailX[lane]
            guard prevTailX <= incomingStartX - Self.horizontalLaneGap else {
                continue
            }
            let prevVel = laneVelocity[lane]
            if incomingVelocity > prevVel {
                let prevRemainingExitSec = max(0, prevTailX) / max(1.0, prevVel)
                let catchupDistance = max(0, incomingStartX - prevTailX - Self.horizontalLaneGap)
                let catchupTime = catchupDistance / (incomingVelocity - prevVel)
                if catchupTime < prevRemainingExitSec {
                    continue
                }
            }
            return lane
        }
        let _ = incomingWidth
        let _ = viewWidth
        return allowOverflowFallback ? Int.random(in: clampedMin..<clampedMax) : nil
    }

    private func allocatePinnedLane(mode: DanmuMode, minLane: Int = 0, maxLanes: Int) -> Int? {
        let clampedMax = min(64, maxLanes)
        let clampedMin = max(0, min(minLane, clampedMax))
        guard clampedMax > clampedMin else { return nil }
        var occupiedMask: UInt64 = 0
        for node in activeNodes where node.mode == mode && node.laneIndex >= 0 && node.laneIndex < 64 {
            occupiedMask |= (1 << UInt64(node.laneIndex))
        }
        for lane in clampedMin..<clampedMax where (occupiedMask & (1 << UInt64(lane))) == 0 {
            return lane
        }
        return nil
    }

    private func resolvedScreenScale() -> CGFloat {
        max(1.0, window?.screen.scale ?? UIScreen.main.scale)
    }

    private func scheduleLookaheadPreRasterizationIfNeeded(force: Bool = false) {
        guard !comments.isEmpty, nextCommentIndex < comments.count else { return }
        if !force && lastPreRasterEndIndex >= nextCommentIndex + (Self.lookaheadPreRasterCount / 2) {
            return
        }
        let startIdx = nextCommentIndex
        let endIdx = min(comments.count, startIdx + Self.lookaheadPreRasterCount)
        guard endIdx > startIdx else { return }
        lastPreRasterEndIndex = endIdx

        let slice = Array(comments[startIdx..<endIdx])
        let fontSize = CGFloat(settings.fontSize)
        let scale = resolvedScreenScale()
        let genToken = generationToken
        let expectedGen = genToken.current()
        let cache = bitmapCache
        let showScroll = settings.showScroll
        let showTop = settings.showTop
        let showBottom = settings.showBottom

        preRasterQueue.async {
            for item in slice {
                if genToken.current() != expectedGen {
                    return
                }
                switch item.mode {
                case .scroll where !showScroll: continue
                case .top where !showTop: continue
                case .bottom where !showBottom: continue
                default: break
                }
                let cappedText = DanmakuGlyphRasterizer.cappedCommentText(item.text)
                if cappedText.isEmpty {
                    continue
                }
                let key = DanmakuGlyphRasterizer.makeBitmapCacheKey(
                    text: cappedText,
                    colorRgb: item.colorRgb,
                    fontSize: fontSize,
                    scale: scale
                )
                if cache.contains(key) {
                    continue
                }
                if let rendered = DanmakuGlyphRasterizer.renderOutlinedCommentBitmap(
                    text: cappedText,
                    colorRgb: item.colorRgb,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    cache.insert(rendered, for: key)
                }
            }
        }
    }

    // MARK: - Layer Pool & Pinned Realignment

    private func dequeueLayer() -> CALayer {
        if let reused = recycledLayers.popLast() {
            reused.removeAnimation(forKey: Self.scrollAnimationKey)
            reused.isHidden = false
            return reused
        }
        let bitmapLayer = CALayer()
        bitmapLayer.anchorPoint = .zero
        bitmapLayer.contentsScale = resolvedScreenScale()
        bitmapLayer.contentsGravity = .resize
        bitmapLayer.drawsAsynchronously = false
        stageLayer.addSublayer(bitmapLayer)
        return bitmapLayer
    }

    private func configureInActiveTransaction(
        layer bitmapLayer: CALayer,
        bitmap: DanmakuRenderedBitmap,
        scale: CGFloat,
        x: CGFloat,
        y: CGFloat
    ) {
        bitmapLayer.contents = bitmap.cgImage
        bitmapLayer.contentsScale = scale
        bitmapLayer.bounds = CGRect(origin: .zero, size: bitmap.pointSize)
        bitmapLayer.position = CGPoint(x: x, y: y)
        bitmapLayer.opacity = Float(settings.opacity)
        bitmapLayer.isHidden = false
    }

    private func recycleLayer(_ bitmapLayer: CALayer) {
        bitmapLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        bitmapLayer.isHidden = true
        bitmapLayer.contents = nil
        if recycledLayers.count < Self.maxPoolSize {
            recycledLayers.append(bitmapLayer)
        } else {
            bitmapLayer.removeFromSuperlayer()
        }
    }

    private func recycleAllActiveNodes() {
        guard !activeNodes.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for node in activeNodes {
            recycleLayer(node.layer)
        }
        activeNodes.removeAll(keepingCapacity: true)
        CATransaction.commit()
    }

    private func realignPinnedNodesAfterBoundsChange() {
        guard !activeNodes.isEmpty, bounds.width > 40 else { return }
        let viewWidth = bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for idx in 0..<activeNodes.count {
            if activeNodes[idx].mode == .top || activeNodes[idx].mode == .bottom {
                let centeredX = floor((viewWidth - activeNodes[idx].width) * 0.5)
                activeNodes[idx].startX = centeredX
                activeNodes[idx].layer.position = CGPoint(x: centeredX, y: activeNodes[idx].y)
            }
        }
        CATransaction.commit()
    }

    /// Renders a single bullet comment using true two-pass outer-only stroke compositing:
    /// Pass 1 strokes the outer rounded contour in black, and Pass 2 paints 100% opaque solid RGB
    /// fill on top so variable-font CJK component seams never appear inside glyphs on iOS 17–26.
    public static func renderOutlinedCommentImage(
        text: String,
        colorRgb: UInt32,
        fontSize: CGFloat,
        scale: CGFloat
    ) -> UIImage {
        let safeScale = max(1.0, scale)
        if let bitmap = DanmakuGlyphRasterizer.renderOutlinedCommentBitmap(
            text: DanmakuGlyphRasterizer.cappedCommentText(text),
            colorRgb: colorRgb,
            fontSize: fontSize,
            scale: safeScale
        ) {
            return UIImage(cgImage: bitmap.cgImage, scale: safeScale, orientation: .up)
        }
        return UIImage()
    }

    public static func renderOutlinedDanmakuImageForTesting(
        text: String,
        colorRgb: UInt32 = 0xFFFFFF,
        fontSize: CGFloat = 20.0,
        scale: CGFloat = 2.0
    ) -> UIImage {
        renderOutlinedCommentImage(text: text, colorRgb: colorRgb, fontSize: fontSize, scale: scale)
    }

    // MARK: - Playback-Rate-Aware PLL Clock & Binary Search Cursor

    private func currentInterpolatedTimeMs(atHostTime hostTime: CFTimeInterval = CACurrentMediaTime()) -> Int64 {
        guard isPlaybackPlaying && !isExternallyPaused else {
            return playbackAnchorMs
        }
        let elapsedSec = max(0, hostTime - playbackAnchorHostTime)
        let scaledSec = min(elapsedSec, 1.5) * Double(playbackRate)
        let clampedElapsedMs = Int64((scaledSec * 1000.0).rounded())
        return playbackAnchorMs + clampedElapsedMs
    }

    private func seekCursor(toMs targetMs: Int64) {
        let effectiveTargetMs = Int64(
            DanmuSegmentCache.computeEffectiveMs(
                rawPositionMs: Int(targetMs),
                timeOffsetMs: settings.timeOffsetMs
            )
        )
        var low = 0
        var high = comments.count
        while low < high {
            let mid = (low + high) >> 1
            let commentTimeMs = Int64(comments[mid].timeMs)
            if commentTimeMs < effectiveTargetMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        nextCommentIndex = low
        deferredMissIndex = -1
        deferredMissTicks = 0
        lastPreRasterEndIndex = -1
        scheduleLookaheadPreRasterizationIfNeeded(force: true)
    }
}

// MARK: - Nonisolated Thread-Safe CoreText Two-Pass Outer-Stroke Rasterizer

private enum DanmakuGlyphRasterizer {
    private static let maxUtf16Length = 120
    private static let sharedColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let fontCache = DanmakuFontCache()

    static func cappedCommentText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if raw.utf16.count <= maxUtf16Length {
            return raw
        }
        var out = String()
        out.reserveCapacity(maxUtf16Length)
        var count = 0
        for ch in raw {
            let len = ch.utf16.count
            if count + len > maxUtf16Length {
                break
            }
            out.append(ch)
            count += len
        }
        return out
    }

    static func makeBitmapCacheKey(
        text: String,
        colorRgb: UInt32,
        fontSize: CGFloat,
        scale: CGFloat
    ) -> DanmakuBitmapCacheKey {
        DanmakuBitmapCacheKey(
            text: text,
            colorRgb: colorRgb & 0x00FF_FFFF,
            fontDeciPt: Int((fontSize * 10.0).rounded()),
            scaleDeci: Int((scale * 10.0).rounded())
        )
    }

    static func renderOutlinedCommentBitmap(
        text: String,
        colorRgb: UInt32,
        fontSize: CGFloat,
        scale: CGFloat
    ) -> DanmakuRenderedBitmap? {
        guard !text.isEmpty else { return nil }
        let safeFontSize = max(10.0, min(fontSize, 64.0))
        let safeScale = max(1.0, min(scale, 4.0))
        let ctFont = fontCache.semiboldCTFont(ofSize: safeFontSize)

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
        ]
        guard let cfAttr = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attrs as CFDictionary
        ) else {
            return nil
        }
        let ctLine = CTLineCreateWithAttributedString(cfAttr)

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let typoWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))

        let strokeLineWidth = max(2.4, safeFontSize * 0.15)
        let padX: CGFloat = max(5.0, ceil(strokeLineWidth * 0.5 + 2.0))
        let padY: CGFloat = max(3.5, ceil(strokeLineWidth * 0.5 + 1.5))
        let textW = max(1.0, min(2_048.0, ceil(typoWidth)))
        let textH = max(ceil(safeFontSize * 1.26), ceil(ascent + descent + max(0, leading)))
        let pointSize = CGSize(width: textW + padX * 2.0, height: textH + padY * 2.0)

        let pxW = max(1, Int(ceil(pointSize.width * safeScale)))
        let pxH = max(1, Int(ceil(pointSize.height * safeScale)))
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sharedColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.scaleBy(x: safeScale, y: safeScale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(false)

        let baselineY = padY + descent + max(0.0, (textH - (ascent + descent)) * 0.5)

        // Pass 1: Back — crisp rounded black outer contour (zero Gaussian shadow convolution,
        // zero negative strokeWidth, 100% thread-safe on background queues).
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setLineWidth(strokeLineWidth)
        ctx.setStrokeColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.92)
        ctx.setTextDrawingMode(.stroke)
        ctx.textPosition = CGPoint(x: padX, y: baselineY)
        CTLineDraw(ctLine, ctx)
        ctx.restoreGState()

        // Pass 2: Front — 100% opaque solid RGB glyph fill covering internal component seams.
        let r = CGFloat((colorRgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((colorRgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(colorRgb & 0xFF) / 255.0
        ctx.saveGState()
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.setTextDrawingMode(.fill)
        ctx.textPosition = CGPoint(x: padX, y: baselineY)
        CTLineDraw(ctLine, ctx)
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            return nil
        }
        return DanmakuRenderedBitmap(
            cgImage: cgImage,
            pointSize: pointSize,
            byteCost: pxW * pxH * 4
        )
    }
}
