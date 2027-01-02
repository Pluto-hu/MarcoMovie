// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — Android-Mobile Parity 3D CoverFlow Gallery & 4-Mode Switchable Collection Views

import MarcoIOSCore
import UIKit

// MARK: - Collection Layout Modes (Matches Android Mobile 0..3 Encoding & Pill Order)

public enum LibraryCollectionLayoutMode: Int, CaseIterable, Sendable {
    /// 1-col (2-col wide) Collectible Postcards on Favorites / Rich Cinema Progress Cards on History.
    case cards = 0
    /// Apple Wallet-style overlapping pinchable card stack with lifted card preview sheet.
    case stack = 1
    /// Responsive 3..7 column portrait poster wall.
    case grid = 2
    /// Grouped compact detail list rows with inset dividers.
    case rows = 3

    /// Exact 4-pill visual order in the section header capsule switcher.
    public static let switcherOrder: [LibraryCollectionLayoutMode] = [.cards, .rows, .grid, .stack]

    public var symbolName: String {
        switch self {
        case .cards: return "rectangle.grid.1x2"
        case .rows: return "list.bullet"
        case .grid: return "square.grid.3x2"
        case .stack: return "rectangle.stack"
        }
    }

    public var accessibilityTitle: String {
        switch self {
        case .cards: return "逐行卡片"
        case .rows: return "详列清单"
        case .grid: return "海报墙"
        case .stack: return "卡片堆叠"
        }
    }

    public static func fromStored(_ raw: Int) -> LibraryCollectionLayoutMode {
        LibraryCollectionLayoutMode(rawValue: raw) ?? .cards
    }
}

// MARK: - Swift 6 / Xcode 16 Concurrency Helpers

private struct UncheckedSendableCGImage: @unchecked Sendable {
    let image: CGImage
}

private final class HubTokenCancelBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [PosterImageLoadToken] = []

    func set(_ token: PosterImageLoadToken?) {
        let old: [PosterImageLoadToken]
        lock.lock()
        old = tokens
        tokens = token.map { [$0] } ?? []
        lock.unlock()
        for t in old { t.cancel() }
    }

    func append(_ token: PosterImageLoadToken) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    func cancelAll() {
        let old: [PosterImageLoadToken]
        lock.lock()
        old = tokens
        tokens.removeAll()
        lock.unlock()
        for t in old { t.cancel() }
    }
}

// MARK: - Shared Formatting & Color Extraction Helpers

@MainActor
internal enum LibraryHubFormatters {
    static let favoriteHeartColor = UIColor.systemPink
    static let historyCompleteColor = UIColor.systemBlue
    static let historyWatchingColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.32, green: 0.87, blue: 0.75, alpha: 1)
            : UIColor(red: 0.0, green: 0.42, blue: 0.35, alpha: 1)
    }

    private static let ambientColorCache: NSCache<NSString, UIColor> = {
        let c = NSCache<NSString, UIColor>()
        c.countLimit = 96
        return c
    }()
    private static var ambientInFlightWaiters: [String: [@MainActor (UIColor) -> Void]] = [:]

    static func fallbackAmbientColor(isFavorites: Bool) -> UIColor {
        isFavorites
            ? UIColor(red: 0.34, green: 0.13, blue: 0.22, alpha: 1.0)
            : UIColor(red: 0.11, green: 0.22, blue: 0.38, alpha: 1.0)
    }

    static func cachedDominantAmbientColor(cacheKey: String) -> UIColor? {
        ambientColorCache.object(forKey: cacheKey as NSString)
    }

    static func dominantAmbientColor(for image: UIImage?, cacheKey: String, isFavorites: Bool) -> UIColor {
        cachedDominantAmbientColor(cacheKey: cacheKey) ?? fallbackAmbientColor(isFavorites: isFavorites)
    }

    static func extractDominantAmbientColorAsync(
        for image: UIImage,
        cacheKey: String,
        isFavorites: Bool,
        completion: @escaping @MainActor (UIColor) -> Void
    ) {
        let nsKey = cacheKey as NSString
        if let cached = ambientColorCache.object(forKey: nsKey) {
            completion(cached)
            return
        }
        guard let cgImage = image.cgImage else {
            completion(fallbackAmbientColor(isFavorites: isFavorites))
            return
        }
        if ambientInFlightWaiters[cacheKey] != nil {
            ambientInFlightWaiters[cacheKey]?.append(completion)
            return
        }
        ambientInFlightWaiters[cacheKey] = [completion]

        let cgBox = UncheckedSendableCGImage(image: cgImage)
        DispatchQueue.global(qos: .utility).async {
            let sampledRGB = autoreleasepool { sampleAmbientRGB(from: cgBox.image) }
            Task { @MainActor in
                let resolved: UIColor
                if let (r, g, b) = sampledRGB {
                    resolved = UIColor(red: r, green: g, blue: b, alpha: 1.0)
                    ambientColorCache.setObject(resolved, forKey: cacheKey as NSString)
                } else {
                    resolved = fallbackAmbientColor(isFavorites: isFavorites)
                }
                let waiters = ambientInFlightWaiters.removeValue(forKey: cacheKey) ?? []
                for waiter in waiters {
                    waiter(resolved)
                }
            }
        }
    }

    private nonisolated static func sampleAmbientRGB(from cgImage: CGImage) -> (CGFloat, CGFloat, CGFloat)? {
        let sampleSide = 6
        var raw = [UInt8](repeating: 0, count: sampleSide * sampleSide * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &raw,
            width: sampleSide,
            height: sampleSide,
            bitsPerComponent: 8,
            bytesPerRow: sampleSide * 4,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

        var rSum: CGFloat = 0
        var gSum: CGFloat = 0
        var bSum: CGFloat = 0
        var wSum: CGFloat = 0
        for idx in stride(from: 0, to: raw.count, by: 4) {
            let r = CGFloat(raw[idx]) / 255.0
            let g = CGFloat(raw[idx + 1]) / 255.0
            let b = CGFloat(raw[idx + 2]) / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
            let weight: CGFloat = 0.35 + sat * 1.65
            rSum += r * weight
            gSum += g * weight
            bSum += b * weight
            wSum += weight
        }
        guard wSum > 0.001 else { return nil }
        var r = rSum / wSum
        var g = gSum / wSum
        var b = bSum / wSum
        // Clamp luminance into a pleasant atmospheric glow band.
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        if lum < 0.18 {
            let boost = 0.24 / max(lum, 0.04)
            r = min(0.85, r * boost)
            g = min(0.85, g * boost)
            b = min(0.90, b * boost)
        } else if lum > 0.72 {
            let damp = 0.65 / lum
            r *= damp
            g *= damp
            b *= damp
        }
        return (r, g, b)
    }

    static func relativeTimeAgo(_ updatedMs: Int64, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        guard updatedMs > 0 else { return "最近" }
        let diffSec = max(0, (nowMs - updatedMs) / 1000)
        if diffSec < 90 { return "刚刚" }
        let mins = diffSec / 60
        if mins < 60 { return "\(mins) 分钟前" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) 小时前" }
        let days = hours / 24
        if days == 1 { return "昨天" }
        if days < 7 { return "\(days) 天前" }
        let weeks = days / 7
        if weeks < 5 { return "\(weeks) 周前" }
        let months = max(1, days / 30)
        return "\(months) 个月前"
    }

    static func episodeLabel(for item: WatchHistoryItem) -> String {
        let trimmed = item.episode.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Int(trimmed), number > 0, number < 10000 { return "第 \(number) 集" }
        return trimmed.isEmpty ? "第 \(item.index + 1) 集" : trimmed
    }

    static func clockString(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func progressSummary(for item: WatchHistoryItem) -> String {
        if item.complete {
            return "100%  ·  已看完"
        }
        if item.duration > 0 && item.position > 0 {
            let pct = max(1, min(99, Int((item.progressFraction * 100).rounded())))
            let remainMin = max(1, (max(0, item.duration - item.position) + 59_999) / 60_000)
            return "\(pct)%  ·  还剩 \(remainMin) 分钟"
        }
        if item.position > 0 {
            return "已看 \(clockString(item.position))"
        }
        return "刚刚开始"
    }

    static func compactRowProgressText(for item: WatchHistoryItem) -> String {
        let ep = episodeLabel(for: item)
        if item.complete {
            return "\(ep)  ·  已看完"
        }
        if item.duration > 0 && item.position > 0 {
            let pct = max(1, min(99, Int((item.progressFraction * 100).rounded())))
            return "\(ep)  ·  \(pct)%"
        }
        if item.position > 0 {
            return "\(ep)  ·  \(clockString(item.position))"
        }
        return ep
    }

    static func postcardDateStamp(_ updatedMs: Int64) -> String {
        let date = updatedMs > 0
            ? Date(timeIntervalSince1970: TimeInterval(updatedMs) / 1000.0)
            : Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d.%02d.%02d", y, m, d)
    }
}

/// Off-main-thread floor reflection texture cache so CoverFlow slots render flat quads with zero `layer.mask` off-screen passes.
@MainActor
private enum HubCoverFlowReflectionCache {
    private static let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 48
        return c
    }()
    private static let placeholderCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 32
        return c
    }()
    private static var inFlightWaiters: [String: [@MainActor (UIImage?) -> Void]] = [:]

    static func cachedReflection(forKey key: String) -> UIImage? {
        imageCache.object(forKey: key as NSString)
    }

    static func cachedOrCreatePlaceholder(key: String, title: String, subtitle: String) -> UIImage {
        let nsKey = key as NSString
        if let existing = placeholderCache.object(forKey: nsKey) {
            return existing
        }
        let created = PosterImageLoader.makeStudioPlaceholder(
            title: title,
            subtitle: subtitle,
            seed: key,
            aspectRatio: 1.0 / 1.42,
            includeText: true
        )
        placeholderCache.setObject(created, forKey: nsKey)
        return created
    }

    static func bakeReflectionAsync(
        for image: UIImage,
        key: String,
        completion: @escaping @MainActor (UIImage?) -> Void
    ) {
        let nsKey = key as NSString
        if let cached = imageCache.object(forKey: nsKey) {
            completion(cached)
            return
        }
        guard let cgImage = image.cgImage else {
            completion(nil)
            return
        }
        if inFlightWaiters[key] != nil {
            inFlightWaiters[key]?.append(completion)
            return
        }
        inFlightWaiters[key] = [completion]

        let cgBox = UncheckedSendableCGImage(image: cgImage)
        DispatchQueue.global(qos: .userInitiated).async {
            let bakedBox = autoreleasepool {
                renderReflectionCGImage(from: cgBox.image).map(UncheckedSendableCGImage.init)
            }
            Task { @MainActor in
                let result = bakedBox.map { UIImage(cgImage: $0.image, scale: 2.0, orientation: .up) }
                if let result = result {
                    imageCache.setObject(result, forKey: key as NSString)
                }
                let waiters = inFlightWaiters.removeValue(forKey: key) ?? []
                for waiter in waiters {
                    waiter(result)
                }
            }
        }
    }

    private nonisolated static func renderReflectionCGImage(from sourceCG: CGImage) -> CGImage? {
        let srcW = CGFloat(sourceCG.width)
        let srcH = CGFloat(sourceCG.height)
        guard srcW >= 4, srcH >= 4 else { return nil }

        // Match posterImageView (.scaleAspectFill into 1 : 1.42) then extract the bottom 24% strip.
        let targetAspect: CGFloat = 1.0 / 1.42
        let srcAspect = srcW / srcH
        let cropW: CGFloat
        let cropH: CGFloat
        let cropX: CGFloat
        let cropY: CGFloat
        if srcAspect > targetAspect {
            cropH = srcH
            cropW = min(srcW, (srcH * targetAspect).rounded())
            cropX = max(0, ((srcW - cropW) * 0.5).rounded())
            cropY = 0
        } else {
            cropW = srcW
            cropH = min(srcH, (srcW / targetAspect).rounded())
            cropX = 0
            cropY = max(0, ((srcH - cropH) * 0.5).rounded())
        }

        let stripH = max(2, min(srcH - cropY, (cropH * 0.24).rounded()))
        let stripY = max(0, min(srcH - stripH, (cropY + cropH - stripH).rounded()))
        let stripRect = CGRect(
            x: cropX,
            y: stripY,
            width: max(2, min(srcW - cropX, cropW)),
            height: stripH
        ).integral
        guard let stripCG = sourceCG.cropping(to: stripRect) else { return nil }

        let outW = 200
        let outH = 48
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let outRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        ctx.saveGState()
        let clipPath = CGPath(roundedRect: outRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
        // Flip Y so the bottom edge of the poster meets the top edge of the floor reflection.
        ctx.translateBy(x: 0, y: CGFloat(outH))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .medium
        ctx.draw(stripCG, in: outRect)
        ctx.restoreGState()

        // Bake the vertical reflection fade (0.26 -> 0.09 -> 0.0) directly into alpha so no CALayer mask is needed.
        let components: [CGFloat] = [
            1.0, 1.0, 1.0, 0.26,
            1.0, 1.0, 1.0, 0.09,
            1.0, 1.0, 1.0, 0.0,
        ]
        let locations: [CGFloat] = [0.0, 0.52, 1.0]
        if let gradient = CGGradient(colorSpace: cs, colorComponents: components, locations: locations, count: 3) {
            ctx.setBlendMode(.destinationIn)
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(outH)),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }
        return ctx.makeImage()
    }
}

// MARK: - Top Poster-Extracted Radial Ambient Backdrop

internal final class HubAmbientGlowBackdropView: UIView {
    private let radialLayer = CAGradientLayer()
    private var currentTint: UIColor = UIColor(red: 0.12, green: 0.20, blue: 0.34, alpha: 1.0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        radialLayer.type = .radial
        radialLayer.startPoint = CGPoint(x: 0.5, y: 0.14)
        radialLayer.endPoint = CGPoint(x: 1.18, y: 0.72)
        radialLayer.locations = [0.0, 0.48, 1.0]
        layer.addSublayer(radialLayer)
        applyTint(currentTint, animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        radialLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(max(bounds.height, 420), 680))
        CATransaction.commit()
    }

    private var lastAppliedDarkStyle: Bool?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyTint(currentTint, animated: false)
        }
    }

    func applyTint(_ color: UIColor, animated: Bool) {
        let isDark = traitCollection.userInterfaceStyle != .light
        if lastAppliedDarkStyle == isDark, radialLayer.colors != nil, currentTint.isEqual(color) {
            return
        }
        currentTint = color
        lastAppliedDarkStyle = isDark
        let peakAlpha: CGFloat = isDark ? 0.34 : 0.16
        let midAlpha: CGFloat = isDark ? 0.12 : 0.06
        let newColors: [CGColor] = [
            color.withAlphaComponent(peakAlpha).cgColor,
            color.withAlphaComponent(midAlpha).cgColor,
            color.withAlphaComponent(0.0).cgColor,
        ]
        if animated && !UIAccessibility.isReduceMotionEnabled {
            let anim = CABasicAnimation(keyPath: "colors")
            anim.fromValue = radialLayer.presentation()?.colors ?? radialLayer.colors
            anim.toValue = newColors
            anim.duration = 0.32
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            radialLayer.colors = newColors
            radialLayer.add(anim, forKey: "marco.hub.ambient")
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            radialLayer.colors = newColors
            CATransaction.commit()
        }
    }
}

// MARK: - CoverFlow Pose & Velocity Math (1:1 Android Mobile CoverFlowGalleryView)

internal struct HubCoverFlowCardPose: Equatable {
    let tx: CGFloat
    let ty: CGFloat
    let scale: CGFloat
    let rotationYRadians: CGFloat
    let dimVeilAlpha: CGFloat
    let reflectionAlpha: CGFloat
    let cardAlpha: CGFloat
    let zPosition: CGFloat
}

internal enum HubCoverFlowMetrics {
    static func cardDimensions(forWidth width: CGFloat) -> (cardW: CGFloat, cardH: CGFloat, reflH: CGFloat, wideStage: Bool) {
        let w = max(280, width)
        let wideStage = w >= 700
        let cardW: CGFloat
        if w < 330 {
            cardW = 136
        } else if w < 410 {
            cardW = 146
        } else if w < 560 {
            cardW = 156
        } else if w < 920 {
            cardW = 178
        } else {
            cardW = 196
        }
        let cardH = (cardW * 1.42).rounded()
        let reflH: CGFloat = wideStage ? 24 : 18
        return (cardW, cardH, reflH, wideStage)
    }

    static func stageHeight(forWidth width: CGFloat, isHistory: Bool, isEmpty: Bool) -> CGFloat {
        if isEmpty {
            return 222
        }
        let dims = cardDimensions(forWidth: width)
        let carouselH = dims.cardH + 5 + dims.reflH + 10
        let readoutBase: CGFloat = isHistory ? 216 : 174
        return carouselH + readoutBase
    }

    static func computePose(
        delta: CGFloat,
        cardW: CGFloat,
        wideStage: Bool,
        reduceMotion: Bool
    ) -> HubCoverFlowCardPose {
        let absD = abs(delta)
        let sideStep = cardW * (wideStage ? 0.79 : 0.76)
        let compress = 1.0 - (wideStage ? 0.08 : 0.12) * min(1.0, absD)
        let tx = delta * sideStep * compress
        let ty: CGFloat = reduceMotion ? 0 : (min(2.0, absD) * 7.0)
        let minScale: CGFloat = wideStage ? 0.68 : 0.72
        let scaleDrop = (wideStage ? 0.155 : 0.185) * min(1.0, absD) + 0.065 * max(0.0, absD - 1.0)
        let scale = max(minScale, 1.0 - scaleDrop)
        let maxRotDeg: CGFloat = 19.0
        let rawRotDeg = -delta * (wideStage ? 11.5 : 13.5)
        let clampedRotDeg = reduceMotion ? 0 : min(max(rawRotDeg, -maxRotDeg), maxRotDeg)
        let rotRad = clampedRotDeg * .pi / 180.0
        let dimVeilAlpha = min(0.58, absD * (wideStage ? 0.20 : 0.24))
        let reflAlpha = max(0.0, 1.0 - absD * (wideStage ? 0.72 : 0.88))
        let fadeThreshold: CGFloat = wideStage ? 2.15 : 1.35
        let cardAlpha = min(max(1.0 - max(0.0, absD - fadeThreshold) * 0.95, 0.0), 1.0)
        let zPos = (4.0 - min(4.0, absD)) * 10.0
        return HubCoverFlowCardPose(
            tx: tx,
            ty: ty,
            scale: scale,
            rotationYRadians: rotRad,
            dimVeilAlpha: dimVeilAlpha,
            reflectionAlpha: reflAlpha,
            cardAlpha: cardAlpha,
            zPosition: zPos
        )
    }

    static func resolveReleaseIndex(scrollPage: CGFloat, velocityX: CGFloat, itemCount: Int) -> Int {
        guard itemCount > 1 else { return 0 }
        let baseAnchor = Int(scrollPage.rounded())
        let target: Int
        if abs(velocityX) >= 420 {
            let step = min(3, max(1, Int((abs(velocityX) / 2100.0).rounded())))
            target = velocityX < 0 ? (baseAnchor + step) : (baseAnchor - step)
        } else {
            let projected = scrollPage - velocityX / 2400.0
            target = Int(projected.rounded())
        }
        return galleryIndex(target, count: itemCount)
    }

    /// Wrap galleries with at least three distinct posters. Keep the short lists bounded.
    static func galleryIndex(_ page: Int, count: Int) -> Int {
        guard count >= 3 else { return max(0, min(page, count - 1)) }
        return ((page % count) + count) % count
    }
}

// MARK: - CoverFlow Gallery Entry Descriptor

internal struct HubGalleryEntry: Equatable {
    let key: String
    let title: String
    let subtitle: String
    let metaLine: String
    let posterURL: String
    let headers: [String: String]
    let isPrivate: Bool
    let statusDotColor: UIColor
    let statusLeadText: String
    let statusTrailText: String
    let progressFraction: Double?
    let progressBarColor: UIColor
    let progressSummaryText: String
    let primaryButtonTitle: String
    let isFavorite: Bool
}

// MARK: - Pooled 3D CoverFlow Slot View (Card + Floor Mirror Reflection)

private final class HubCoverFlowSlotView: UIView {
    let cardContainer = UIView()
    let posterImageView = UIImageView()
    let dimVeilView = UIView()
    let reflectionContainer = UIView()
    let reflectionImageView = UIImageView()

    var boundIndex: Int = -1
    private var currentItemKey: String = ""
    private let tokenBag = HubTokenCancelBag()
    private var isLoadingArtwork: Bool = false
    private(set) var loadedRealImage: UIImage?
    var onRealImageLoaded: ((Int, UIImage) -> Void)?

    private var lastCardW: CGFloat = 0
    private var lastCardH: CGFloat = 0
    private var lastReflH: CGFloat = 0
    private var lastStageCenter: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        layer.allowsGroupOpacity = false

        // Keep clipsToBounds = false so cardContainer casts its shadowPath-backed 3D drop shadow without a multi-sublayer FBO mask.
        cardContainer.backgroundColor = UIColor(red: 0.102, green: 0.118, blue: 0.161, alpha: 1.0)
        cardContainer.applyContinuousCorners(18, clipsToBounds: false)
        cardContainer.layer.allowsGroupOpacity = false
        cardContainer.layer.shadowColor = UIColor.black.cgColor
        cardContainer.layer.shadowOpacity = 0.34
        cardContainer.layer.shadowRadius = 14
        cardContainer.layer.shadowOffset = CGSize(width: 0, height: 9)
        addSubview(cardContainer)

        posterImageView.backgroundColor = UIColor(red: 0.102, green: 0.118, blue: 0.161, alpha: 1.0)
        posterImageView.isOpaque = true
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.applyContinuousCorners(18)
        posterImageView.layer.borderWidth = 0.9
        posterImageView.layer.borderColor = UIColor.white.withAlphaComponent(0.21).cgColor
        cardContainer.addSubview(posterImageView)

        dimVeilView.backgroundColor = UIColor(red: 0.024, green: 0.031, blue: 0.051, alpha: 1.0)
        dimVeilView.alpha = 0
        dimVeilView.isHidden = true
        dimVeilView.applyContinuousCorners(18)
        dimVeilView.isUserInteractionEnabled = false
        cardContainer.addSubview(dimVeilView)

        // Pre-baked reflection bitmap already encodes flip, rounded corners, and vertical fade -> zero CALayer mask FBO!
        reflectionContainer.backgroundColor = .clear
        reflectionContainer.clipsToBounds = false
        reflectionContainer.isUserInteractionEnabled = false
        reflectionContainer.layer.allowsGroupOpacity = false
        addSubview(reflectionContainer)

        reflectionImageView.backgroundColor = .clear
        reflectionImageView.isOpaque = false
        reflectionImageView.contentMode = .scaleToFill
        reflectionImageView.clipsToBounds = false
        reflectionContainer.addSubview(reflectionImageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        tokenBag.cancelAll()
    }

    func applyGeometryIfNeeded(cardW: CGFloat, cardH: CGFloat, reflH: CGFloat, stageCenter: CGPoint) {
        let sizeChanged = abs(cardW - lastCardW) > 0.25 || abs(cardH - lastCardH) > 0.25 || abs(reflH - lastReflH) > 0.25
        let centerChanged = abs(stageCenter.x - lastStageCenter.x) > 0.25 || abs(stageCenter.y - lastStageCenter.y) > 0.25
        guard sizeChanged || centerChanged else { return }

        lastCardW = cardW
        lastCardH = cardH
        lastReflH = reflH
        lastStageCenter = stageCenter

        let slotTotalH = cardH + 5 + reflH
        layer.transform = CATransform3DIdentity
        bounds = CGRect(x: 0, y: 0, width: cardW, height: slotTotalH)
        center = stageCenter

        if sizeChanged {
            let cardFrame = CGRect(x: 0, y: 0, width: cardW, height: cardH)
            cardContainer.frame = cardFrame
            posterImageView.frame = cardContainer.bounds
            dimVeilView.frame = cardContainer.bounds
            cardContainer.layer.shadowPath = UIBezierPath(roundedRect: cardContainer.bounds, cornerRadius: 18).cgPath

            let reflFrame = CGRect(x: 0, y: cardH + 5, width: cardW, height: reflH)
            reflectionContainer.frame = reflFrame
            reflectionImageView.frame = reflectionContainer.bounds
        }
    }

    func bind(index: Int, entry: HubGalleryEntry, forceReload: Bool = false) {
        boundIndex = index
        let expectedKey = "\(entry.key)|\(entry.posterURL)|\(entry.isPrivate ? 1 : 0)"
        guard forceReload || currentItemKey != expectedKey else { return }
        currentItemKey = expectedKey
        tokenBag.set(nil)
        isLoadingArtwork = false
        loadedRealImage = nil

        let reflectionKey = "\(entry.key)|\(entry.posterURL)"
        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: entry.posterURL,
            headers: entry.headers,
            isPrivate: entry.isPrivate,
            title: entry.title,
            maxPixelDimension: 540
        ) {
            loadedRealImage = cached
            posterImageView.image = cached
            applyBakedReflection(for: cached, key: reflectionKey, expectedItemKey: expectedKey)
            onRealImageLoaded?(index, cached)
            return
        }

        let trimmedURL = entry.posterURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.isEmpty {
            let placeholder = HubCoverFlowReflectionCache.cachedOrCreatePlaceholder(
                key: entry.key,
                title: entry.title,
                subtitle: entry.subtitle
            )
            posterImageView.image = placeholder
            applyBakedReflection(for: placeholder, key: "ph|\(entry.key)", expectedItemKey: expectedKey)
        } else {
            // Avoid synchronous CoreGraphics placeholder rendering mid-swipe; keep crisp dark card until async image arrives.
            posterImageView.image = nil
            reflectionImageView.image = nil
        }

        guard !trimmedURL.isEmpty || !entry.title.isEmpty else {
            return
        }
        let capturedIndex = index
        let fallbackKey = entry.key
        let fallbackTitle = entry.title
        let fallbackSubtitle = entry.subtitle
        isLoadingArtwork = true
        let token = PosterImageLoader.shared.loadImage(
            urlString: entry.posterURL,
            headers: entry.headers,
            isPrivate: entry.isPrivate,
            title: entry.title,
            maxPixelDimension: 540
        ) { [weak self] image in
            guard let self = self, self.currentItemKey == expectedKey else { return }
            self.isLoadingArtwork = false
            guard let image = image else {
                if self.posterImageView.image == nil {
                    let placeholder = HubCoverFlowReflectionCache.cachedOrCreatePlaceholder(
                        key: fallbackKey,
                        title: fallbackTitle,
                        subtitle: fallbackSubtitle
                    )
                    self.posterImageView.image = placeholder
                    self.applyBakedReflection(for: placeholder, key: "ph|\(fallbackKey)", expectedItemKey: expectedKey)
                }
                return
            }
            self.loadedRealImage = image
            self.posterImageView.image = image
            self.applyBakedReflection(for: image, key: reflectionKey, expectedItemKey: expectedKey)
            if self.boundIndex == capturedIndex {
                self.onRealImageLoaded?(capturedIndex, image)
            }
        }
        if token == nil {
            isLoadingArtwork = false
        }
        tokenBag.set(token)
    }

    func reloadArtworkIfNeeded(entry: HubGalleryEntry, force: Bool) {
        guard force || loadedRealImage == nil else { return }
        if !force {
            if let cached = PosterImageLoader.shared.cachedImage(
                urlString: entry.posterURL,
                headers: entry.headers,
                isPrivate: entry.isPrivate,
                title: entry.title,
                maxPixelDimension: 540
            ) {
                let expectedKey = "\(entry.key)|\(entry.posterURL)|\(entry.isPrivate ? 1 : 0)"
                currentItemKey = expectedKey
                tokenBag.set(nil)
                isLoadingArtwork = false
                loadedRealImage = cached
                posterImageView.image = cached
                applyBakedReflection(for: cached, key: "\(entry.key)|\(entry.posterURL)", expectedItemKey: expectedKey)
                onRealImageLoaded?(boundIndex, cached)
                return
            }
            guard !isLoadingArtwork else { return }
        }
        bind(index: boundIndex, entry: entry, forceReload: true)
    }

    func resetSlot() {
        boundIndex = -1
        currentItemKey = ""
        tokenBag.set(nil)
        isLoadingArtwork = false
        loadedRealImage = nil
        posterImageView.image = nil
        reflectionImageView.image = nil
        isHidden = true
    }

    private func applyBakedReflection(for image: UIImage, key: String, expectedItemKey: String) {
        if let cachedRefl = HubCoverFlowReflectionCache.cachedReflection(forKey: key) {
            reflectionImageView.image = cachedRefl
            return
        }
        reflectionImageView.image = nil
        HubCoverFlowReflectionCache.bakeReflectionAsync(for: image, key: key) { [weak self] baked in
            guard let self = self, self.currentItemKey == expectedItemKey else { return }
            self.reflectionImageView.image = baked
        }
    }
}

// MARK: - Virtualized 7-Slot 3D CoverFlow Carousel View

@MainActor
private final class CoverFlowDisplayLinkProxy: NSObject {
    weak var target: HubCoverFlowCarouselView?

    init(target: HubCoverFlowCarouselView) {
        self.target = target
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let target = target else {
            link.invalidate()
            return
        }
        target.handleSnapTick(link)
    }
}

internal final class HubCoverFlowCarouselView: UIView, UIGestureRecognizerDelegate {
    private static let poolSize = 7

    private var entries: [HubGalleryEntry] = []
    private var slots: [HubCoverFlowSlotView] = []
    private var activeSlotPairs: [(index: Int, slot: HubCoverFlowSlotView)] = []
    private(set) var scrollPage: CGFloat = 0
    private(set) var focusedIndex: Int = 0

    private var isPanning: Bool = false
    private var panStartPage: CGFloat = 0
    private var snapTargetPage: CGFloat?
    private var snapPageVelocity: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var lastTickTimestamp: CFTimeInterval = 0

    private var entriesGeneration: Int = 0
    private var cachedBoundGeneration: Int = -1
    private var cachedWindowMin: Int = -1
    private var cachedWindowMax: Int = -1
    private var cachedStageWidth: CGFloat = 0
    private var cachedStageHeight: CGFloat = 0
    private var cachedReduceMotion: Bool = UIAccessibility.isReduceMotionEnabled

    var onFocusedIndexChanged: ((Int, UIImage?) -> Void)?
    var onActivateFocusedItem: ((Int, UIView?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        accessibilityIdentifier = "marco.library.hub_coverflow_carousel"

        for _ in 0..<Self.poolSize {
            let slot = HubCoverFlowSlotView()
            slot.isHidden = true
            slot.onRealImageLoaded = { [weak self] idx, img in
                guard let self = self, idx == self.focusedIndex else { return }
                self.onFocusedIndexChanged?(idx, img)
            }
            addSubview(slot)
            slots.append(slot)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        cachedReduceMotion = UIAccessibility.isReduceMotionEnabled
        if newWindow == nil {
            let target = snapTargetPage
            stopSnapAnimation()
            if let target = target {
                setScrollPageImmediate(target)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cachedReduceMotion = UIAccessibility.isReduceMotionEnabled
        layoutVisibleSlots()
    }

    func configure(entries: [HubGalleryEntry], preferredIndex: Int?) {
        cachedReduceMotion = UIAccessibility.isReduceMotionEnabled

        // Never interrupt an active swipe or 120Hz spring settle when background artwork notifications re-invoke configure with unchanged entries.
        if self.entries == entries, !entries.isEmpty {
            if isPanning || snapTargetPage != nil {
                return
            }
            if preferredIndex == nil || preferredIndex == focusedIndex {
                layoutVisibleSlots()
                prefetchNeighbors(around: focusedIndex)
                return
            }
        }

        let previousFocusedKey: String? = (focusedIndex >= 0 && focusedIndex < self.entries.count)
            ? self.entries[focusedIndex].key
            : nil
        self.entries = entries
        entriesGeneration &+= 1
        stopSnapAnimation()

        guard !entries.isEmpty else {
            scrollPage = 0
            focusedIndex = 0
            activeSlotPairs.removeAll(keepingCapacity: true)
            cachedWindowMin = -1
            cachedWindowMax = -1
            for slot in slots { slot.resetSlot() }
            return
        }

        let resolvedIndex: Int
        if let explicit = preferredIndex, explicit >= 0, explicit < entries.count {
            resolvedIndex = explicit
        } else if let prevKey = previousFocusedKey,
                  let matched = entries.firstIndex(where: { $0.key == prevKey })
        {
            resolvedIndex = matched
        } else {
            resolvedIndex = min(max(focusedIndex, 0), entries.count - 1)
        }

        focusedIndex = resolvedIndex
        scrollPage = CGFloat(resolvedIndex)
        layoutVisibleSlots(forceRebind: true)
        prefetchNeighbors(around: resolvedIndex)
        notifyFocusedArtwork()
    }

    func animateToIndex(_ targetIndex: Int, animated: Bool = true, initialVelocity: CGFloat = 0) {
        guard !entries.isEmpty else { return }
        let clamped = min(max(targetIndex, 0), entries.count - 1)
        if !animated || cachedReduceMotion || window == nil {
            stopSnapAnimation()
            setScrollPageImmediate(CGFloat(clamped))
            return
        }
        var target = CGFloat(clamped)
        if entries.count >= 3 {
            let count = CGFloat(entries.count)
            target += ((scrollPage - target) / count).rounded() * count
        }
        startSnapAnimation(to: target, initialVelocity: initialVelocity)
    }

    func focusedZoomSourceView() -> UIView? {
        activeSlotPairs.first(where: { $0.index == focusedIndex })?.slot.cardContainer
    }

    /// O(1) visible-slot artwork refresh without full array diffing or interrupting an active 120Hz swipe/spring.
    func reloadMissingArtworkIfNeeded(force: Bool) {
        guard !entries.isEmpty else { return }
        for pair in activeSlotPairs {
            guard pair.index >= 0, pair.index < entries.count else { continue }
            pair.slot.reloadArtworkIfNeeded(entry: entries[pair.index], force: force)
        }
    }

    // MARK: - Gesture Handling

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = gestureRecognizer as? UIPanGestureRecognizer {
            guard entries.count > 1 else { return false }
            let v = pan.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.05
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard !entries.isEmpty else { return }
        let dims = HubCoverFlowMetrics.cardDimensions(forWidth: bounds.width)
        let dragUnit = max(96.0, dims.cardW * 0.72)

        switch pan.state {
        case .began:
            isPanning = true
            stopSnapAnimation()
            panStartPage = scrollPage

        case .changed:
            let dx = pan.translation(in: self).x
            var rawPage = panStartPage - dx / dragUnit
            let maxPage = CGFloat(max(0, entries.count - 1))
            if entries.count < 3 && rawPage < 0 {
                rawPage *= 0.42
            } else if entries.count < 3 && rawPage > maxPage {
                rawPage = maxPage + (rawPage - maxPage) * 0.42
            }
            updateScrollPage(rawPage, emitHapticOnCross: true)

        case .ended, .cancelled, .failed:
            isPanning = false
            let vx = pan.velocity(in: self).x
            let targetIdx = HubCoverFlowMetrics.resolveReleaseIndex(
                scrollPage: scrollPage,
                velocityX: vx,
                itemCount: entries.count
            )
            let initialPageVel = min(max(-vx / dragUnit, -14.0), 14.0)
            animateToIndex(targetIdx, animated: true, initialVelocity: initialPageVel)

        default:
            isPanning = false
        }
    }

    @objc private func handleTap(_ tap: UITapGestureRecognizer) {
        guard !entries.isEmpty else { return }
        let loc = tap.location(in: self)
        let visibleSlots = activeSlotPairs
            .map { $0.slot }
            .sorted { $0.layer.zPosition > $1.layer.zPosition }

        for slot in visibleSlots {
            let localPt = slot.cardContainer.convert(loc, from: self)
            if slot.cardContainer.alpha > 0.1, slot.cardContainer.bounds.contains(localPt) {
                MarcoHaptics.selection()
                if slot.boundIndex == focusedIndex {
                    onActivateFocusedItem?(focusedIndex, slot.cardContainer)
                } else {
                    animateToIndex(slot.boundIndex, animated: true)
                }
                return
            }
        }
    }

    // MARK: - 120Hz Critically-Damped Spring & Zero-Allocation Slot Hot Path

    private func setScrollPageImmediate(_ page: CGFloat) {
        let index = HubCoverFlowMetrics.galleryIndex(Int(page.rounded()), count: entries.count)
        updateScrollPage(CGFloat(index), emitHapticOnCross: false)
    }

    private func updateScrollPage(_ page: CGFloat, emitHapticOnCross: Bool) {
        scrollPage = page
        if !entries.isEmpty {
            let nextFocus = HubCoverFlowMetrics.galleryIndex(Int(page.rounded()), count: entries.count)
            if nextFocus != focusedIndex {
                focusedIndex = nextFocus
                if emitHapticOnCross {
                    MarcoHaptics.selection()
                }
                layoutVisibleSlots()
                prefetchNeighbors(around: nextFocus)
                notifyFocusedArtwork()
                return
            }
        }
        layoutVisibleSlots()
    }

    private func notifyFocusedArtwork() {
        guard focusedIndex >= 0, focusedIndex < entries.count else { return }
        let img = activeSlotPairs.first(where: { $0.index == focusedIndex })?.slot.loadedRealImage
        onFocusedIndexChanged?(focusedIndex, img)
    }

    private func prefetchNeighbors(around center: Int) {
        guard !entries.isEmpty else { return }
        let lo = max(0, center - 3)
        let hi = min(entries.count - 1, center + 3)
        for idx in lo...hi {
            let entry = entries[idx]
            if let cached = PosterImageLoader.shared.cachedImage(
                urlString: entry.posterURL,
                headers: entry.headers,
                isPrivate: entry.isPrivate,
                title: entry.title,
                maxPixelDimension: 540
            ) {
                let cacheKey = "\(entry.key)|\(entry.posterURL)"
                if HubCoverFlowReflectionCache.cachedReflection(forKey: cacheKey) == nil {
                    HubCoverFlowReflectionCache.bakeReflectionAsync(for: cached, key: cacheKey) { _ in }
                }
                if LibraryHubFormatters.cachedDominantAmbientColor(cacheKey: cacheKey) == nil {
                    LibraryHubFormatters.extractDominantAmbientColorAsync(
                        for: cached,
                        cacheKey: cacheKey,
                        isFavorites: entry.isFavorite
                    ) { _ in }
                }
            } else if !entry.posterURL.isEmpty || !entry.title.isEmpty {
                PosterImageLoader.shared.prefetch(
                    urlString: entry.posterURL,
                    headers: entry.headers,
                    isPrivate: entry.isPrivate,
                    title: entry.title,
                    maxPixelDimension: 540
                )
            }
        }
    }

    private func startSnapAnimation(to target: CGFloat, initialVelocity: CGFloat) {
        snapTargetPage = target
        snapPageVelocity = initialVelocity
        lastTickTimestamp = 0
        if displayLink == nil {
            let proxy = CoverFlowDisplayLinkProxy(target: self)
            let link = CADisplayLink(target: proxy, selector: #selector(CoverFlowDisplayLinkProxy.tick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            }
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    private func stopSnapAnimation() {
        snapTargetPage = nil
        snapPageVelocity = 0
        displayLink?.invalidate()
        displayLink = nil
        lastTickTimestamp = 0
    }

    fileprivate func handleSnapTick(_ link: CADisplayLink) {
        guard let target = snapTargetPage else {
            stopSnapAnimation()
            return
        }
        let dt: CGFloat
        if lastTickTimestamp > 0 {
            dt = CGFloat(min(max(link.timestamp - lastTickTimestamp, 1.0 / 240.0), 1.0 / 30.0))
        } else {
            let nativeStep = link.targetTimestamp - link.timestamp
            dt = CGFloat(min(max(nativeStep > 0 ? nativeStep : (1.0 / 120.0), 1.0 / 240.0), 1.0 / 30.0))
        }
        lastTickTimestamp = link.timestamp

        // Exact analytical critically-damped harmonic spring preserves finger flick velocity smoothly at 120Hz.
        let x0 = scrollPage - target
        let v0 = snapPageVelocity
        let omega: CGFloat = 16.0
        let expTerm = exp(-omega * dt)
        let c2 = v0 + omega * x0
        let nextX = (x0 + c2 * dt) * expTerm
        let nextV = (v0 - omega * c2 * dt) * expTerm
        snapPageVelocity = nextV

        if abs(nextX) < 0.0015 && abs(nextV) < 0.015 {
            stopSnapAnimation()
            setScrollPageImmediate(target)
            return
        }
        updateScrollPage(target + nextX, emitHapticOnCross: true)
    }

    private func layoutVisibleSlots(forceRebind: Bool = false) {
        let stageW = bounds.width
        let stageH = bounds.height
        guard stageW > 10, stageH > 10, !entries.isEmpty else {
            for slot in slots { slot.isHidden = true }
            activeSlotPairs.removeAll(keepingCapacity: true)
            cachedWindowMin = -1
            cachedWindowMax = -1
            return
        }

        let dims = HubCoverFlowMetrics.cardDimensions(forWidth: stageW)
        let slotTotalH = dims.cardH + 5 + dims.reflH
        let centerIdx = focusedIndex
        let radius = dims.wideStage ? 3 : 2
        let minIdx = entries.count >= 3 ? centerIdx - min(radius, (entries.count - 1) / 2) : 0
        let maxIdx = entries.count >= 3 ? centerIdx + min(radius, entries.count / 2) : entries.count - 1

        let geometryChanged = abs(stageW - cachedStageWidth) > 0.5 || abs(stageH - cachedStageHeight) > 0.5
        let windowChanged = minIdx != cachedWindowMin || maxIdx != cachedWindowMax
        let needsRebind = forceRebind || windowChanged || geometryChanged || cachedBoundGeneration != entriesGeneration

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if needsRebind {
            cachedStageWidth = stageW
            cachedStageHeight = stageH
            cachedWindowMin = minIdx
            cachedWindowMax = maxIdx
            cachedBoundGeneration = entriesGeneration

            // Rebind only when the focus crosses a poster, retaining the same physical
            // slots across the first/last seam so decoded artwork never flashes.
            let indices = (minIdx...maxIdx).map { HubCoverFlowMetrics.galleryIndex($0, count: entries.count) }
            var free = slots.filter { !indices.contains($0.boundIndex) }
            let center = CGPoint(x: bounds.midX, y: 4.0 + slotTotalH * 0.5)
            activeSlotPairs.removeAll(keepingCapacity: true)
            for idx in indices {
                guard let slot = slots.first(where: { $0.boundIndex == idx }) ?? free.popLast() else { continue }
                slot.isHidden = false
                slot.applyGeometryIfNeeded(cardW: dims.cardW, cardH: dims.cardH, reflH: dims.reflH, stageCenter: center)
                slot.bind(index: idx, entry: entries[idx])
                activeSlotPairs.append((idx, slot))
            }
            for slot in free { slot.resetSlot() }
        }

        // 120Hz zero-allocation transform & visibility hot path.
        let reduceMotion = cachedReduceMotion
        let cardW = dims.cardW
        let wideStage = dims.wideStage
        for pair in activeSlotPairs {
            let slot = pair.slot
            var delta = CGFloat(pair.index) - scrollPage
            if entries.count >= 3 {
                let count = CGFloat(entries.count)
                delta -= (delta / count).rounded() * count
            }
            let pose = HubCoverFlowMetrics.computePose(
                delta: delta,
                cardW: cardW,
                wideStage: wideStage,
                reduceMotion: reduceMotion
            )

            var t = CATransform3DIdentity
            if !reduceMotion {
                t.m34 = -1.0 / 600.0
            }
            t = CATransform3DTranslate(t, pose.tx, pose.ty, 0)
            t = CATransform3DScale(t, pose.scale, pose.scale, 1.0)
            if abs(pose.rotationYRadians) > 0.0005 {
                t = CATransform3DRotate(t, pose.rotationYRadians, 0, 1, 0)
            }
            slot.layer.transform = t
            slot.layer.zPosition = pose.zPosition

            // Apply alpha on leaf card & reflection separately (allowsGroupOpacity = false) -> zero group-opacity FBO!
            // Fade the farthest cover before its circular offset changes sign.
            // This avoids a visible jump across the stage with only 3–5 titles.
            let edgeFade: CGFloat = entries.count < 3 ? 1 : min(1, max(0, (CGFloat(entries.count) * 0.5 - abs(delta)) / 0.45))
            let cardAlpha = pose.cardAlpha * edgeFade
            slot.cardContainer.alpha = cardAlpha
            slot.cardContainer.layer.shadowOpacity = Float(0.17 * cardAlpha)

            let hideVeil = pose.dimVeilAlpha <= 0.002
            if slot.dimVeilView.isHidden != hideVeil {
                slot.dimVeilView.isHidden = hideVeil
            }
            if !hideVeil {
                slot.dimVeilView.alpha = pose.dimVeilAlpha
            }

            let effectiveReflAlpha = pose.reflectionAlpha * cardAlpha
            let hideRefl = effectiveReflAlpha <= 0.004
            if slot.reflectionContainer.isHidden != hideRefl {
                slot.reflectionContainer.isHidden = hideRefl
            }
            if !hideRefl {
                slot.reflectionContainer.alpha = effectiveReflAlpha
            }
        }
        CATransaction.commit()
    }
}

// MARK: - Top CoverFlow Gallery + Readout Collection Cell (Section 0)

internal final class HubCoverFlowStageCell: UICollectionViewCell {
    static let reuseIdentifier = "HubCoverFlowStageCell"

    private let carouselView = HubCoverFlowCarouselView()
    private let readoutStack = UIStackView()

    private let statusRow = UIStackView()
    private let statusDot = UIView()
    private let statusLeadLabel = UILabel()
    private let statusTrailLabel = UILabel()

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private let progressContainer = UIView()
    private let progressTrackView = UIView()
    private let progressFillView = UIView()
    private let progressSummaryLabel = UILabel()
    private var currentProgressFraction: CGFloat = 0

    private let actionRow = UIView()
    private let primaryCtaButton = UIButton(type: .system)
    private let secondaryCircleButton = UIButton(type: .system)

    private let pageControl = UIPageControl()

    // Empty state card inside the gallery stage (matches Android Mobile empty gallery card)
    private let emptyCard = UIView()
    private let emptyBadgeCircle = UIView()
    private let emptyBadgeIcon = UIImageView()
    private let emptyTitleLabel = UILabel()
    private let emptySubtitleLabel = UILabel()

    private var entries: [HubGalleryEntry] = []
    private var isFavoritesMode: Bool = true
    private var carouselHeightConstraint: NSLayoutConstraint?
    private var lastReadoutKey: String = ""
    private var lastPrimaryTitle: String = ""
    private var lastSecondaryFavorite: Bool?
    private var activeAmbientRequestKey: String = ""

    var onFocusedEntryChanged: ((Int, UIColor) -> Void)?
    var onPrimaryAction: ((Int, UIView?) -> Void)?
    var onSecondaryAction: ((Int) -> Void)?

    var focusedIndex: Int { carouselView.focusedIndex }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false
        accessibilityIdentifier = "marco.library.hub_gallery_stage"

        carouselView.translatesAutoresizingMaskIntoConstraints = false
        carouselView.onFocusedIndexChanged = { [weak self] idx, img in
            self?.applyFocusedReadout(at: idx, loadedImage: img)
        }
        carouselView.onActivateFocusedItem = { [weak self] idx, srcView in
            self?.onPrimaryAction?(idx, srcView)
        }
        contentView.addSubview(carouselView)

        readoutStack.translatesAutoresizingMaskIntoConstraints = false
        readoutStack.axis = .vertical
        readoutStack.alignment = .center
        readoutStack.spacing = 5
        contentView.addSubview(readoutStack)

        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 6

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.applyContinuousCorners(3.75)
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 7.5),
            statusDot.heightAnchor.constraint(equalToConstant: 7.5),
        ])

        statusLeadLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .bold)
        statusTrailLabel.font = UIFont.systemFont(ofSize: 12.0, weight: .medium)
        statusTrailLabel.textColor = MarcoColors.secondaryText

        statusRow.addArrangedSubview(statusDot)
        statusRow.addArrangedSubview(statusLeadLabel)
        statusRow.addArrangedSubview(statusTrailLabel)
        readoutStack.addArrangedSubview(statusRow)

        titleLabel.font = UIFont.systemFont(ofSize: 21, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        readoutStack.addArrangedSubview(titleLabel)

        subtitleLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        readoutStack.addArrangedSubview(subtitleLabel)

        progressContainer.translatesAutoresizingMaskIntoConstraints = false
        progressTrackView.translatesAutoresizingMaskIntoConstraints = false
        progressTrackView.backgroundColor = MarcoColors.subtleFill
        progressTrackView.applyContinuousCorners(2.75)
        progressContainer.addSubview(progressTrackView)

        progressFillView.applyContinuousCorners(2.75)
        progressTrackView.addSubview(progressFillView)

        progressSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        progressSummaryLabel.font = MarcoTypography.monospacedDigits(size: 11.8, weight: .semibold, textStyle: .caption1)
        progressSummaryLabel.textColor = MarcoColors.secondaryText
        progressSummaryLabel.textAlignment = .center
        progressContainer.addSubview(progressSummaryLabel)

        NSLayoutConstraint.activate([
            progressTrackView.topAnchor.constraint(equalTo: progressContainer.topAnchor, constant: 4),
            progressTrackView.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor),
            progressTrackView.trailingAnchor.constraint(equalTo: progressContainer.trailingAnchor),
            progressTrackView.heightAnchor.constraint(equalToConstant: 5.5),

            progressSummaryLabel.topAnchor.constraint(equalTo: progressTrackView.bottomAnchor, constant: 5),
            progressSummaryLabel.leadingAnchor.constraint(equalTo: progressContainer.leadingAnchor),
            progressSummaryLabel.trailingAnchor.constraint(equalTo: progressContainer.trailingAnchor),
            progressSummaryLabel.bottomAnchor.constraint(equalTo: progressContainer.bottomAnchor),
        ])
        readoutStack.addArrangedSubview(progressContainer)
        readoutStack.setCustomSpacing(10, after: subtitleLabel)
        readoutStack.setCustomSpacing(10, after: progressContainer)

        actionRow.translatesAutoresizingMaskIntoConstraints = false
        primaryCtaButton.translatesAutoresizingMaskIntoConstraints = false
        primaryCtaButton.layer.cornerRadius = 23
        primaryCtaButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        primaryCtaButton.accessibilityIdentifier = "marco.library.hub_gallery_primary_cta"
        primaryCtaButton.addTarget(self, action: #selector(handlePrimaryTap), for: .touchUpInside)
        actionRow.addSubview(primaryCtaButton)

        secondaryCircleButton.translatesAutoresizingMaskIntoConstraints = false
        secondaryCircleButton.backgroundColor = MarcoColors.cardSurface
        secondaryCircleButton.layer.cornerRadius = 23
        secondaryCircleButton.accessibilityIdentifier = "marco.library.hub_gallery_secondary_cta"
        secondaryCircleButton.addTarget(self, action: #selector(handleSecondaryTap), for: .touchUpInside)
        actionRow.addSubview(secondaryCircleButton)

        NSLayoutConstraint.activate([
            actionRow.heightAnchor.constraint(equalToConstant: 46),
            secondaryCircleButton.trailingAnchor.constraint(equalTo: actionRow.trailingAnchor),
            secondaryCircleButton.centerYAnchor.constraint(equalTo: actionRow.centerYAnchor),
            secondaryCircleButton.widthAnchor.constraint(equalToConstant: 46),
            secondaryCircleButton.heightAnchor.constraint(equalToConstant: 46),

            primaryCtaButton.leadingAnchor.constraint(equalTo: actionRow.leadingAnchor),
            primaryCtaButton.trailingAnchor.constraint(equalTo: secondaryCircleButton.leadingAnchor, constant: -10),
            primaryCtaButton.centerYAnchor.constraint(equalTo: actionRow.centerYAnchor),
            primaryCtaButton.heightAnchor.constraint(equalToConstant: 46),
        ])
        readoutStack.addArrangedSubview(actionRow)
        readoutStack.setCustomSpacing(10, after: actionRow)

        pageControl.hidesForSinglePage = true
        pageControl.currentPageIndicatorTintColor = MarcoColors.accentTint
        pageControl.pageIndicatorTintColor = .tertiaryLabel
        pageControl.addTarget(self, action: #selector(handlePageChanged), for: .valueChanged)
        readoutStack.addArrangedSubview(pageControl)
        pageControl.widthAnchor.constraint(lessThanOrEqualTo: readoutStack.widthAnchor).isActive = true
        pageControl.heightAnchor.constraint(equalToConstant: 28).isActive = true

        setupEmptyCard()

        let cHeight = carouselView.heightAnchor.constraint(equalToConstant: 300)
        cHeight.priority = UILayoutPriority(999)
        carouselHeightConstraint = cHeight

        let actionW = actionRow.widthAnchor.constraint(equalTo: readoutStack.widthAnchor)
        actionW.priority = .defaultHigh
        let progW = progressContainer.widthAnchor.constraint(equalTo: readoutStack.widthAnchor)
        progW.priority = .defaultHigh

        NSLayoutConstraint.activate([
            carouselView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            carouselView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            carouselView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cHeight,

            readoutStack.topAnchor.constraint(equalTo: carouselView.bottomAnchor, constant: 6),
            readoutStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            readoutStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: readoutStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: readoutStack.widthAnchor),
            actionRow.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            actionW,
            progressContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            progW,
        ])

        updatePrimaryButtonPalette()
    }

    private func setupEmptyCard() {
        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.backgroundColor = MarcoColors.cardSurface
        emptyCard.applyContinuousCorners(20)
        emptyCard.applyHairlineBorder()
        emptyCard.isHidden = true
        contentView.addSubview(emptyCard)

        emptyBadgeCircle.translatesAutoresizingMaskIntoConstraints = false
        emptyBadgeCircle.applyContinuousCorners(24)
        emptyCard.addSubview(emptyBadgeCircle)

        emptyBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyBadgeIcon.contentMode = .scaleAspectFit
        emptyBadgeCircle.addSubview(emptyBadgeIcon)

        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyTitleLabel.font = UIFont.systemFont(ofSize: 16.5, weight: .bold)
        emptyTitleLabel.textColor = MarcoColors.primaryText
        emptyTitleLabel.textAlignment = .center
        emptyCard.addSubview(emptyTitleLabel)

        emptySubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptySubtitleLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .regular)
        emptySubtitleLabel.textColor = MarcoColors.secondaryText
        emptySubtitleLabel.textAlignment = .center
        emptySubtitleLabel.numberOfLines = 2
        emptyCard.addSubview(emptySubtitleLabel)

        NSLayoutConstraint.activate([
            emptyCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            emptyCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            emptyCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            emptyCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),

            emptyBadgeCircle.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 26),
            emptyBadgeCircle.centerXAnchor.constraint(equalTo: emptyCard.centerXAnchor),
            emptyBadgeCircle.widthAnchor.constraint(equalToConstant: 48),
            emptyBadgeCircle.heightAnchor.constraint(equalToConstant: 48),

            emptyBadgeIcon.centerXAnchor.constraint(equalTo: emptyBadgeCircle.centerXAnchor),
            emptyBadgeIcon.centerYAnchor.constraint(equalTo: emptyBadgeCircle.centerYAnchor),
            emptyBadgeIcon.widthAnchor.constraint(equalToConstant: 22),
            emptyBadgeIcon.heightAnchor.constraint(equalToConstant: 22),

            emptyTitleLabel.topAnchor.constraint(equalTo: emptyBadgeCircle.bottomAnchor, constant: 12),
            emptyTitleLabel.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 20),
            emptyTitleLabel.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -20),

            emptySubtitleLabel.topAnchor.constraint(equalTo: emptyTitleLabel.bottomAnchor, constant: 6),
            emptySubtitleLabel.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 24),
            emptySubtitleLabel.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -24),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dims = HubCoverFlowMetrics.cardDimensions(forWidth: contentView.bounds.width)
        let targetH = dims.cardH + 5 + dims.reflH + 10
        if abs((carouselHeightConstraint?.constant ?? 0) - targetH) > 0.5 {
            carouselHeightConstraint?.constant = targetH
        }
        layoutProgressFill()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updatePrimaryButtonPalette()
            emptyCard.applyHairlineBorder()
            updatePageDots(activeIndex: carouselView.focusedIndex, totalCount: entries.count)
        }
    }

    private func updatePrimaryButtonPalette() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if primaryCtaButton.configuration == nil {
                var primary = UIButton.Configuration.prominentGlass()
                primary.baseBackgroundColor = MarcoColors.accentTint
                primary.baseForegroundColor = .white
                primary.imagePadding = 6
                primaryCtaButton.configuration = primary
                secondaryCircleButton.backgroundColor = .clear
                secondaryCircleButton.configuration = .glass()
            }
            return
        }
        #endif
        primaryCtaButton.backgroundColor = MarcoColors.accentTint
        primaryCtaButton.tintColor = .white
        primaryCtaButton.setTitleColor(.white, for: .normal)
    }

    private func layoutProgressFill() {
        let b = progressTrackView.bounds
        guard !progressContainer.isHidden, b.width > 0, b.height > 0 else {
            progressFillView.frame = .zero
            return
        }
        let w = currentProgressFraction > 0 ? max(5.5, b.width * min(max(currentProgressFraction, 0), 1)) : 0
        progressFillView.frame = CGRect(x: 0, y: 0, width: w, height: b.height)
    }

    func configure(entries: [HubGalleryEntry], isFavorites: Bool, preferredIndex: Int?) {
        let sameEntries = (self.entries == entries && self.isFavoritesMode == isFavorites)
        self.entries = entries
        self.isFavoritesMode = isFavorites

        if entries.isEmpty {
            lastReadoutKey = ""
            activeAmbientRequestKey = ""
            carouselView.isHidden = true
            readoutStack.isHidden = true
            emptyCard.isHidden = false
            let tint = isFavorites ? LibraryHubFormatters.favoriteHeartColor : LibraryHubFormatters.historyCompleteColor
            emptyBadgeCircle.backgroundColor = tint.withAlphaComponent(0.16)
            emptyBadgeIcon.image = MarcoSymbols.image(
                isFavorites ? "heart.fill" : "clock.fill",
                pointSize: 21,
                weight: .semibold,
                hierarchicalColor: tint
            )
            emptyTitleLabel.text = isFavorites ? "暂无收藏作品" : "暂无播放历史"
            emptySubtitleLabel.text = isFavorites
                ? "在影片详情页点亮爱心，就能在这里找到它"
                : "播放过的影片会出现在这里，方便下次接着看"
            carouselView.configure(entries: [], preferredIndex: nil)
            onFocusedEntryChanged?(0, UIColor(red: 0.11, green: 0.16, blue: 0.26, alpha: 1.0))
            return
        }

        if emptyCard.isHidden == false { emptyCard.isHidden = true }
        if carouselView.isHidden { carouselView.isHidden = false }
        if readoutStack.isHidden { readoutStack.isHidden = false }
        if !sameEntries {
            lastReadoutKey = ""
        }
        carouselView.configure(entries: entries, preferredIndex: preferredIndex)
    }

    func selectGalleryIndex(_ index: Int, animated: Bool) {
        carouselView.animateToIndex(index, animated: animated)
    }

    func reloadMissingArtworkIfNeeded(force: Bool) {
        carouselView.reloadMissingArtworkIfNeeded(force: force)
    }

    private func applyFocusedReadout(at index: Int, loadedImage: UIImage?) {
        guard index >= 0, index < entries.count else { return }
        let entry = entries[index]
        let readoutKey = "\(index)|\(entries.count)|\(entry.key)|\(entry.title)|\(entry.subtitle)|\(entry.metaLine)|\(entry.statusLeadText)|\(entry.statusTrailText)|\(entry.progressSummaryText)|\(entry.primaryButtonTitle)|\(entry.isFavorite ? 1 : 0)"
        let readoutChanged = (readoutKey != lastReadoutKey)

        if readoutChanged {
            lastReadoutKey = readoutKey
            UIView.performWithoutAnimation {
                statusDot.backgroundColor = entry.statusDotColor
                statusLeadLabel.text = entry.statusLeadText
                statusLeadLabel.textColor = entry.statusDotColor
                let hideTrail = entry.statusTrailText.isEmpty
                statusTrailLabel.text = hideTrail ? "" : "·  \(entry.statusTrailText)"
                if statusTrailLabel.isHidden != hideTrail {
                    statusTrailLabel.isHidden = hideTrail
                }

                titleLabel.text = entry.title
                let subParts = [entry.subtitle, entry.metaLine].filter { !$0.isEmpty }
                subtitleLabel.text = subParts.joined(separator: "  ·  ")

                if let frac = entry.progressFraction {
                    if progressContainer.isHidden { progressContainer.isHidden = false }
                    currentProgressFraction = CGFloat(frac)
                    progressFillView.backgroundColor = entry.progressBarColor
                    progressSummaryLabel.text = entry.progressSummaryText
                    layoutProgressFill()
                } else {
                    if !progressContainer.isHidden { progressContainer.isHidden = true }
                    currentProgressFraction = 0
                }

                if lastPrimaryTitle != entry.primaryButtonTitle {
                    lastPrimaryTitle = entry.primaryButtonTitle
                    let playImg = MarcoSymbols.image(entry.isFavorite ? "info.circle" : "play.fill", pointSize: 13, weight: .bold)
                    primaryCtaButton.setImage(playImg, for: .normal)
                    primaryCtaButton.setTitle("  \(entry.primaryButtonTitle)", for: .normal)
                }

                if lastSecondaryFavorite != entry.isFavorite {
                    lastSecondaryFavorite = entry.isFavorite
                    if entry.isFavorite {
                        secondaryCircleButton.setImage(
                            MarcoSymbols.image("heart.fill", pointSize: 17, weight: .semibold, hierarchicalColor: LibraryHubFormatters.favoriteHeartColor),
                            for: .normal
                        )
                        secondaryCircleButton.accessibilityLabel = "取消收藏"
                    } else {
                        secondaryCircleButton.setImage(
                            MarcoSymbols.image("trash", pointSize: 16, weight: .semibold, hierarchicalColor: MarcoColors.secondaryText),
                            for: .normal
                        )
                        secondaryCircleButton.accessibilityLabel = "删除观看记录"
                    }
                }

                updatePageDots(activeIndex: index, totalCount: entries.count)
            }
        }

        let ambientKey = "\(entry.key)|\(entry.posterURL)"
        activeAmbientRequestKey = ambientKey
        if let cachedAmbient = LibraryHubFormatters.cachedDominantAmbientColor(cacheKey: ambientKey) {
            onFocusedEntryChanged?(index, cachedAmbient)
        } else if let loadedImage = loadedImage {
            if readoutChanged {
                onFocusedEntryChanged?(index, LibraryHubFormatters.fallbackAmbientColor(isFavorites: isFavoritesMode))
            }
            let capturedFavorites = isFavoritesMode
            LibraryHubFormatters.extractDominantAmbientColorAsync(
                for: loadedImage,
                cacheKey: ambientKey,
                isFavorites: capturedFavorites
            ) { [weak self] resolvedColor in
                guard let self = self, self.activeAmbientRequestKey == ambientKey else { return }
                self.onFocusedEntryChanged?(index, resolvedColor)
            }
        } else if readoutChanged {
            onFocusedEntryChanged?(index, LibraryHubFormatters.fallbackAmbientColor(isFavorites: isFavoritesMode))
        }
    }

    private func updatePageDots(activeIndex: Int, totalCount: Int) {
        if pageControl.numberOfPages != totalCount { pageControl.numberOfPages = totalCount }
        pageControl.currentPage = activeIndex
    }

    @objc private func handlePrimaryTap() {
        guard !entries.isEmpty else { return }
        MarcoHaptics.selection()
        onPrimaryAction?(carouselView.focusedIndex, carouselView.focusedZoomSourceView())
    }

    @objc private func handleSecondaryTap() {
        guard !entries.isEmpty else { return }
        MarcoHaptics.selection()
        onSecondaryAction?(carouselView.focusedIndex)
    }

    @objc private func handlePageChanged() {
        MarcoHaptics.selection()
        carouselView.animateToIndex(pageControl.currentPage, animated: true)
    }
}

// MARK: - Bottom Collection Section Header + 4-Icon Layout Switcher (Section 1 Header)

internal final class HubCollectionHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "HubCollectionHeaderView"
    static let elementKind = UICollectionView.elementKindSectionHeader

    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let layoutButton = UIButton(type: .system)
    private var activeMode: LibraryCollectionLayoutMode = .cards

    var onSelectLayoutMode: ((LibraryCollectionLayoutMode) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear

        let leftStack = UIStackView()
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.axis = .vertical
        leftStack.spacing = 2
        addSubview(leftStack)

        titleLabel.font = UIFont.systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        leftStack.addArrangedSubview(titleLabel)

        countLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = MarcoColors.secondaryText
        leftStack.addArrangedSubview(countLabel)

        layoutButton.translatesAutoresizingMaskIntoConstraints = false
        layoutButton.accessibilityIdentifier = "marco.library.hub_layout_switcher"
        layoutButton.showsMenuAsPrimaryAction = true
        layoutButton.tintColor = .label
        layoutButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            layoutButton.configuration = .glass()
        }
        #endif
        addSubview(layoutButton)
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: layoutButton.leadingAnchor, constant: -10),
            layoutButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            layoutButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            layoutButton.heightAnchor.constraint(equalToConstant: 44),
            layoutButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
        ])
    }

    func configure(title: String, count: Int, emptyHint: String, layoutMode: LibraryCollectionLayoutMode) {
        titleLabel.text = title
        countLabel.text = count > 0 ? "共 \(count) 部" : emptyHint
        activeMode = layoutMode
        refreshModeButtonStyles()
    }

    private func refreshModeButtonStyles() {
        layoutButton.setImage(UIImage(systemName: activeMode.symbolName), for: .normal)
        layoutButton.setTitle("  \(activeMode.accessibilityTitle)", for: .normal)
        layoutButton.accessibilityLabel = "布局，\(activeMode.accessibilityTitle)"
        let actions = LibraryCollectionLayoutMode.switcherOrder.map { mode in
            UIAction(title: mode.accessibilityTitle, image: UIImage(systemName: mode.symbolName),
                     state: mode == activeMode ? .on : .off) { [weak self] _ in
                guard let self = self, self.activeMode != mode else { return }
                self.activeMode = mode
                MarcoHaptics.selection()
                self.refreshModeButtonStyles()
                self.onSelectLayoutMode?(mode)
            }
        }
        layoutButton.menu = UIMenu(title: "显示方式", children: actions)
    }
}

// MARK: - Mode 0 (Cards): Collectible Postcard Cell for Favorites

internal final class HubFavoritePostcardCell: UICollectionViewCell {
    static let reuseIdentifier = "HubFavoritePostcardCell"

    private let hostContainer = UIView()
    private var postcardView: CollectiblePostcardView?
    private let heartButton = UIButton(type: .system)
    private var currentBindKey: String = ""
    private var imageToken: PosterImageLoadToken?

    var zoomSourceView: UIView { hostContainer }
    var onUnfavorite: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false

        hostContainer.translatesAutoresizingMaskIntoConstraints = false
        hostContainer.backgroundColor = .clear
        contentView.addSubview(hostContainer)

        heartButton.translatesAutoresizingMaskIntoConstraints = false
        heartButton.backgroundColor = UIColor(white: 0.08, alpha: 0.72)
        heartButton.applyContinuousCorners(15)
        heartButton.layer.borderWidth = 0.6
        heartButton.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        heartButton.setImage(
            MarcoSymbols.image("heart.fill", pointSize: 13.5, weight: .bold, hierarchicalColor: LibraryHubFormatters.favoriteHeartColor),
            for: .normal
        )
        heartButton.accessibilityLabel = "取消收藏"
        heartButton.addTarget(self, action: #selector(handleHeartTap), for: .touchUpInside)
        contentView.addSubview(heartButton)

        NSLayoutConstraint.activate([
            hostContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            hostContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            hostContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            hostContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            heartButton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            heartButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            heartButton.widthAnchor.constraint(equalToConstant: 30),
            heartButton.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageToken?.cancel()
        imageToken = nil
    }

    func configure(item: FavoriteItem, siteSubtitle: String?, headers: [String: String], isPrivate: Bool) {
        let style = FavoritePostcardStyle.forFavoriteKey(item.key)
        let bindKey = "\(item.key)|\(item.poster)|\(item.title)|\(style.rawValue)|\(isPrivate ? 1 : 0)"
        guard currentBindKey != bindKey else { return }
        currentBindKey = bindKey

        imageToken?.cancel()
        imageToken = nil
        postcardView?.removeFromSuperview()

        let cached = PosterImageLoader.shared.cachedImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 540
        )
        let video = CmsVideo(id: item.id, title: item.title, poster: item.poster, remarks: siteSubtitle ?? item.remarks)
        let initialFrame = (hostContainer.bounds.width > 10 && hostContainer.bounds.height > 10)
            ? hostContainer.bounds
            : CGRect(x: 0, y: 0, width: 320, height: 202)
        let card = CollectiblePostcardView(
            frame: initialFrame,
            style: style,
            video: video,
            posterImage: cached,
            dateStamp: LibraryHubFormatters.postcardDateStamp(item.updated),
            showDevelopWash: false
        )
        // A diffable cell can be configured while its host is still zero-sized.
        // A flexible frame would then add the host's first size to the seed frame.
        card.translatesAutoresizingMaskIntoConstraints = false
        hostContainer.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: hostContainer.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: hostContainer.trailingAnchor),
            card.topAnchor.constraint(equalTo: hostContainer.topAnchor),
            card.bottomAnchor.constraint(equalTo: hostContainer.bottomAnchor),
        ])
        postcardView = card

        guard cached == nil, (!item.poster.isEmpty || !item.title.isEmpty) else { return }
        imageToken = PosterImageLoader.shared.loadImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 540
        ) { [weak self] img in
            guard let self = self, self.currentBindKey == bindKey, let img = img else { return }
            self.postcardView?.updateArtwork(img, animated: true)
        }
    }

    @objc private func handleHeartTap() {
        MarcoHaptics.selection()
        onUnfavorite?()
    }
}

// MARK: - Mode 0 (Cards): Rich Cinema Progress Card Cell for Watch History

internal final class HubHistoryCinemaCardCell: UICollectionViewCell {
    static let reuseIdentifier = "HubHistoryCinemaCardCell"

    private let cardView = UIView()
    private let posterImageView = UIImageView()
    private let titleLabel = UILabel()
    private let episodeSiteLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let summaryTimeLabel = UILabel()
    private let deleteButton = UIButton(type: .system)

    private var currentProgressFraction: CGFloat = 0
    private var currentKey: String = ""
    private var imageToken: PosterImageLoadToken?

    var zoomSourceView: UIView { posterImageView }
    var onDelete: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        contentView.backgroundColor = .clear

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = MarcoColors.cardSurface
        cardView.applyContinuousCorners(18)
        cardView.applyHairlineBorder()
        contentView.addSubview(cardView)

        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.backgroundColor = MarcoColors.posterPlaceholderBase
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.applyContinuousCorners(12)
        cardView.addSubview(posterImageView)

        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.backgroundColor = MarcoColors.subtleFill
        deleteButton.applyContinuousCorners(17)
        deleteButton.setImage(
            MarcoSymbols.image("trash", pointSize: 13.5, weight: .medium, hierarchicalColor: MarcoColors.secondaryText),
            for: .normal
        )
        deleteButton.accessibilityLabel = "删除观看记录"
        deleteButton.addTarget(self, action: #selector(handleDeleteTap), for: .touchUpInside)
        cardView.addSubview(deleteButton)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        cardView.addSubview(titleLabel)

        episodeSiteLabel.translatesAutoresizingMaskIntoConstraints = false
        episodeSiteLabel.font = UIFont.systemFont(ofSize: 12.2, weight: .medium)
        episodeSiteLabel.textColor = MarcoColors.secondaryText
        episodeSiteLabel.numberOfLines = 1
        episodeSiteLabel.lineBreakMode = .byTruncatingTail
        cardView.addSubview(episodeSiteLabel)

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.backgroundColor = MarcoColors.subtleFill
        progressTrack.applyContinuousCorners(2.25)
        cardView.addSubview(progressTrack)

        progressFill.applyContinuousCorners(2.25)
        progressTrack.addSubview(progressFill)

        summaryTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryTimeLabel.font = MarcoTypography.monospacedDigits(size: 11.2, weight: .medium, textStyle: .caption2)
        summaryTimeLabel.textColor = MarcoColors.tertiaryText
        summaryTimeLabel.numberOfLines = 1
        summaryTimeLabel.lineBreakMode = .byTruncatingTail
        cardView.addSubview(summaryTimeLabel)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            posterImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            posterImageView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            posterImageView.widthAnchor.constraint(equalToConstant: 64),
            posterImageView.heightAnchor.constraint(equalToConstant: 88),

            deleteButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            deleteButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 34),
            deleteButton.heightAnchor.constraint(equalToConstant: 34),

            titleLabel.topAnchor.constraint(equalTo: posterImageView.topAnchor, constant: 2),
            titleLabel.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -10),

            episodeSiteLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            episodeSiteLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            episodeSiteLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -10),

            progressTrack.topAnchor.constraint(equalTo: episodeSiteLabel.bottomAnchor, constant: 10),
            progressTrack.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -14),
            progressTrack.heightAnchor.constraint(equalToConstant: 4.5),

            summaryTimeLabel.topAnchor.constraint(equalTo: progressTrack.bottomAnchor, constant: 6),
            summaryTimeLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            summaryTimeLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -10),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutProgressFill()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            cardView.applyHairlineBorder()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageToken?.cancel()
        imageToken = nil
    }

    private func layoutProgressFill() {
        let b = progressTrack.bounds
        guard b.width > 0, b.height > 0, currentProgressFraction > 0 else {
            progressFill.frame = .zero
            return
        }
        progressFill.frame = CGRect(x: 0, y: 0, width: max(4.5, b.width * currentProgressFraction), height: b.height)
    }

    func configure(item: WatchHistoryItem, siteName: String, headers: [String: String], isPrivate: Bool) {
        titleLabel.text = item.title
        let ep = LibraryHubFormatters.episodeLabel(for: item)
        episodeSiteLabel.text = siteName.isEmpty ? ep : "\(ep)  ·  \(siteName)"

        let frac = item.complete ? 1.0 : min(max(item.progressFraction, 0.0), 1.0)
        currentProgressFraction = item.duration > 0 ? CGFloat(max(frac, item.position > 0 ? 0.04 : 0.0)) : (item.position > 0 ? 0.12 : 0.0)
        progressFill.backgroundColor = item.complete
            ? LibraryHubFormatters.historyCompleteColor
            : LibraryHubFormatters.historyWatchingColor
        layoutProgressFill()

        let summary = LibraryHubFormatters.progressSummary(for: item)
        let ago = LibraryHubFormatters.relativeTimeAgo(item.updated)
        summaryTimeLabel.text = "\(summary)  ·  \(ago)"

        let expectedKey = "\(item.key)|\(item.poster)|\(isPrivate ? 1 : 0)"
        guard currentKey != expectedKey else { return }
        currentKey = expectedKey
        imageToken?.cancel()
        imageToken = nil

        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 480
        ) {
            posterImageView.image = cached
            return
        }

        posterImageView.image = PosterImageLoader.makeStudioPlaceholder(
            title: item.title,
            subtitle: ep,
            seed: item.key,
            aspectRatio: 64.0 / 88.0,
            includeText: false
        )
        imageToken = PosterImageLoader.shared.loadImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 480
        ) { [weak self] img in
            guard let self = self, self.currentKey == expectedKey, let img = img else { return }
            self.posterImageView.image = img
        }
    }

    @objc private func handleDeleteTap() {
        MarcoHaptics.selection()
        onDelete?()
    }
}

// MARK: - Mode 3 (Rows): Compact Grouped Detail Row Cell

internal final class HubDetailRowCell: UICollectionViewCell {
    static let reuseIdentifier = "HubDetailRowCell"

    private let surfaceView = UIView()
    private let posterImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private let dividerView = UIView()

    private var currentKey: String = ""
    private var imageToken: PosterImageLoadToken?

    var zoomSourceView: UIView { posterImageView }
    var onTrailingAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        contentView.backgroundColor = .clear

        surfaceView.translatesAutoresizingMaskIntoConstraints = false
        surfaceView.backgroundColor = MarcoColors.cardSurface
        surfaceView.layer.cornerCurve = .continuous
        surfaceView.clipsToBounds = true
        contentView.addSubview(surfaceView)

        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.backgroundColor = MarcoColors.posterPlaceholderBase
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.applyContinuousCorners(10)
        surfaceView.addSubview(posterImageView)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.backgroundColor = MarcoColors.subtleFill
        actionButton.applyContinuousCorners(16)
        actionButton.addTarget(self, action: #selector(handleActionTap), for: .touchUpInside)
        surfaceView.addSubview(actionButton)

        let textStack = UIStackView()
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 4
        surfaceView.addSubview(textStack)

        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        textStack.addArrangedSubview(titleLabel)

        subtitleLabel.font = UIFont.systemFont(ofSize: 12.2, weight: .medium)
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        textStack.addArrangedSubview(subtitleLabel)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = MarcoColors.separator
        surfaceView.addSubview(dividerView)

        NSLayoutConstraint.activate([
            surfaceView.topAnchor.constraint(equalTo: contentView.topAnchor),
            surfaceView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            surfaceView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            surfaceView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            posterImageView.leadingAnchor.constraint(equalTo: surfaceView.leadingAnchor, constant: 12),
            posterImageView.centerYAnchor.constraint(equalTo: surfaceView.centerYAnchor),
            posterImageView.widthAnchor.constraint(equalToConstant: 54),
            posterImageView.heightAnchor.constraint(equalToConstant: 74),

            actionButton.trailingAnchor.constraint(equalTo: surfaceView.trailingAnchor, constant: -12),
            actionButton.centerYAnchor.constraint(equalTo: surfaceView.centerYAnchor),
            actionButton.widthAnchor.constraint(equalToConstant: 32),
            actionButton.heightAnchor.constraint(equalToConstant: 32),

            textStack.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: surfaceView.centerYAnchor),

            dividerView.leadingAnchor.constraint(equalTo: surfaceView.leadingAnchor, constant: 78),
            dividerView.trailingAnchor.constraint(equalTo: surfaceView.trailingAnchor),
            dividerView.bottomAnchor.constraint(equalTo: surfaceView.bottomAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 1.0 / max(UIScreen.main.scale, 1.0)),
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageToken?.cancel()
        imageToken = nil
    }

    func configure(
        key: String,
        title: String,
        subtitle: String,
        posterURL: String,
        headers: [String: String],
        isPrivate: Bool,
        isFavorite: Bool,
        isFirst: Bool,
        isLast: Bool
    ) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        dividerView.isHidden = isLast

        var masked: CACornerMask = []
        if isFirst {
            masked.insert([.layerMinXMinYCorner, .layerMaxXMinYCorner])
        }
        if isLast {
            masked.insert([.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        }
        surfaceView.layer.cornerRadius = masked.isEmpty ? 0 : 18
        surfaceView.layer.maskedCorners = masked

        if isFavorite {
            actionButton.setImage(
                MarcoSymbols.image("heart.fill", pointSize: 13.5, weight: .semibold, hierarchicalColor: LibraryHubFormatters.favoriteHeartColor),
                for: .normal
            )
            actionButton.accessibilityLabel = "取消收藏"
        } else {
            actionButton.setImage(
                MarcoSymbols.image("trash", pointSize: 13.5, weight: .medium, hierarchicalColor: MarcoColors.secondaryText),
                for: .normal
            )
            actionButton.accessibilityLabel = "删除观看记录"
        }

        let expectedKey = "\(key)|\(posterURL)|\(isPrivate ? 1 : 0)"
        guard currentKey != expectedKey else { return }
        currentKey = expectedKey
        imageToken?.cancel()
        imageToken = nil

        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: posterURL,
            headers: headers,
            isPrivate: isPrivate,
            title: title,
            maxPixelDimension: 360
        ) {
            posterImageView.image = cached
            return
        }

        posterImageView.image = PosterImageLoader.makeStudioPlaceholder(
            title: title,
            subtitle: subtitle,
            seed: key,
            aspectRatio: 54.0 / 74.0,
            includeText: false
        )
        imageToken = PosterImageLoader.shared.loadImage(
            urlString: posterURL,
            headers: headers,
            isPrivate: isPrivate,
            title: title,
            maxPixelDimension: 360
        ) { [weak self] img in
            guard let self = self, self.currentKey == expectedKey, let img = img else { return }
            self.posterImageView.image = img
        }
    }

    @objc private func handleActionTap() {
        MarcoHaptics.selection()
        onTrailingAction?()
    }
}

// MARK: - Mode 1 (Stack): History Card Face & Pinchable Wallet Card Stack Cell

internal final class HubStackHistoryCardView: UIView {
    private let thumbImageView = UIImageView()
    private let statusPill = UILabel()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let summaryLabel = UILabel()

    private var progressFraction: CGFloat = 0
    private let tokenBag = HubTokenCancelBag()
    var displayedArtworkImage: UIImage? { thumbImageView.image }

    init(
        frame: CGRect,
        item: WatchHistoryItem,
        siteName: String,
        headers: [String: String],
        isPrivate: Bool,
        initialImage: UIImage? = nil
    ) {
        super.init(frame: frame)
        setup(item: item, siteName: siteName, headers: headers, isPrivate: isPrivate, initialImage: initialImage)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        tokenBag.cancelAll()
    }

    private func setup(
        item: WatchHistoryItem,
        siteName: String,
        headers: [String: String],
        isPrivate: Bool,
        initialImage: UIImage?
    ) {
        backgroundColor = .secondarySystemGroupedBackground
        applyContinuousCorners(20)
        applyHairlineBorder()

        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.contentMode = .scaleAspectFill
        thumbImageView.applyContinuousCorners(12)
        thumbImageView.layer.borderWidth = 0.7
        thumbImageView.layer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor
        addSubview(thumbImageView)

        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.font = UIFont.systemFont(ofSize: 10.5, weight: .bold)
        statusPill.textColor = item.complete
            ? LibraryHubFormatters.historyCompleteColor
            : LibraryHubFormatters.historyWatchingColor
        statusPill.text = item.complete ? "● 已看完" : "● 继续观看"
        addSubview(statusPill)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 16.5, weight: .heavy)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        titleLabel.text = item.title
        addSubview(titleLabel)

        let ep = LibraryHubFormatters.episodeLabel(for: item)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = UIFont.systemFont(ofSize: 12.2, weight: .medium)
        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 1
        metaLabel.text = siteName.isEmpty ? ep : "\(ep)  ·  \(siteName)"
        addSubview(metaLabel)

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.backgroundColor = .tertiarySystemFill
        progressTrack.applyContinuousCorners(2.5)
        addSubview(progressTrack)

        progressFill.applyContinuousCorners(2.5)
        progressFill.backgroundColor = item.complete
            ? LibraryHubFormatters.historyCompleteColor
            : LibraryHubFormatters.historyWatchingColor
        progressTrack.addSubview(progressFill)

        let frac = item.complete ? 1.0 : min(max(item.progressFraction, 0.0), 1.0)
        progressFraction = item.duration > 0 ? CGFloat(max(frac, item.position > 0 ? 0.04 : 0.0)) : 0.08

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = MarcoTypography.monospacedDigits(size: 11.2, weight: .semibold, textStyle: .caption2)
        summaryLabel.textColor = .secondaryLabel
        summaryLabel.text = "\(LibraryHubFormatters.progressSummary(for: item))  ·  \(LibraryHubFormatters.relativeTimeAgo(item.updated))"
        addSubview(summaryLabel)

        NSLayoutConstraint.activate([
            thumbImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            thumbImageView.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            thumbImageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            thumbImageView.widthAnchor.constraint(equalTo: thumbImageView.heightAnchor, multiplier: 0.70),

            statusPill.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            statusPill.leadingAnchor.constraint(equalTo: thumbImageView.trailingAnchor, constant: 14),
            statusPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            titleLabel.topAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor),

            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            metaLabel.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor),

            summaryLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            summaryLabel.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor),
            summaryLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor),

            progressTrack.bottomAnchor.constraint(equalTo: summaryLabel.topAnchor, constant: -6),
            progressTrack.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 5),
        ])

        let cached = PosterImageLoader.shared.cachedImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 540
        )
        let initial = initialImage ?? cached ?? PosterImageLoader.makeStudioPlaceholder(
            title: item.title,
            subtitle: ep,
            seed: item.key,
            aspectRatio: 2.0 / 3.0,
            includeText: false
        )
        thumbImageView.image = initial

        guard cached == nil, (!item.poster.isEmpty || !item.title.isEmpty) else { return }
        let token = PosterImageLoader.shared.loadImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 540
        ) { [weak self] img in
            guard let self = self, let img = img else { return }
            self.thumbImageView.image = img
        }
        tokenBag.set(token)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = progressTrack.bounds
        if b.width > 0 && b.height > 0 {
            progressFill.frame = CGRect(x: 0, y: 0, width: max(5, b.width * progressFraction), height: b.height)
        }
    }
}

internal enum HubStackDeckMetrics {
    static let maxRenderedCards = 36

    static func geometry(containerWidth: CGFloat, itemCount: Int, spreadPermille: Int) -> (cardW: CGFloat, cardH: CGFloat, stepY: CGFloat, totalHeight: CGFloat) {
        let count = min(max(0, itemCount), maxRenderedCards)
        let cardW = min(max(260, containerWidth - 8), 388)
        let cardH = (cardW / 1.56).rounded()
        guard count > 0 else {
            return (cardW, cardH, 0, 64)
        }
        let minStep = max(46.0, cardH * 0.24)
        let maxStep = max(128.0, cardH * 0.78)
        let t = CGFloat(min(max(spreadPermille, 0), 1000)) / 1000.0
        let stepY = (minStep + (maxStep - minStep) * t).rounded()
        let deckH = cardH + CGFloat(max(0, count - 1)) * stepY
        // Top caption (26pt) + deck + bottom padding (18pt)
        return (cardW, cardH, stepY, 34 + deckH + 18)
    }
}

internal final class HubPinchableCardStackCell: UICollectionViewCell {
    static let reuseIdentifier = "HubPinchableCardStackCell"

    private let hintLabel = UILabel()
    private let deckContainer = UIView()
    private var cardHosts: [UIControl] = []
    private let tokenBag = HubTokenCancelBag()
    private var currentDigest: String = ""
    private var spreadPermille: Int = 460
    private var pinchBasePermille: Int = 460

    var onSpreadPermilleChanged: ((Int, Bool) -> Void)?
    var onSelectCardIndex: ((Int, UIView, UIView?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        tokenBag.cancelAll()
    }

    private func setup() {
        clipsToBounds = false
        contentView.clipsToBounds = false
        contentView.backgroundColor = .clear
        accessibilityIdentifier = "marco.library.hub_pinch_stack"

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.text = "轻点查看  ·  双指捏合调整间距"
        hintLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        hintLabel.textColor = MarcoColors.secondaryText
        hintLabel.textAlignment = .center
        contentView.addSubview(hintLabel)

        deckContainer.translatesAutoresizingMaskIntoConstraints = false
        deckContainer.backgroundColor = .clear
        deckContainer.clipsToBounds = false
        contentView.addSubview(deckContainer)

        NSLayoutConstraint.activate([
            hintLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            hintLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            hintLabel.heightAnchor.constraint(equalToConstant: 20),

            deckContainer.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 10),
            deckContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            deckContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            deckContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        contentView.addGestureRecognizer(pinch)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutDeckCards()
    }

    func configureFavorites(
        items: [FavoriteItem],
        spreadPermille: Int,
        headersProvider: (String) -> [String: String],
        isPrivateProvider: (String) -> Bool
    ) {
        self.spreadPermille = spreadPermille
        let capped = Array(items.prefix(HubStackDeckMetrics.maxRenderedCards))
        let digest = "fav|" + capped.map { "\($0.key):\($0.poster):\($0.updated)" }.joined(separator: ";")
        guard currentDigest != digest else {
            layoutDeckCards()
            return
        }
        currentDigest = digest
        clearCards()

        let geom = HubStackDeckMetrics.geometry(containerWidth: max(320, contentView.bounds.width), itemCount: capped.count, spreadPermille: spreadPermille)
        for (idx, fav) in capped.enumerated() {
            let host = makeCardHost(index: idx, size: CGSize(width: geom.cardW, height: geom.cardH))
            let headers = headersProvider(fav.site)
            let isPriv = isPrivateProvider(fav.site)
            let style = FavoritePostcardStyle.forFavoriteKey(fav.key)
            let cached = PosterImageLoader.shared.cachedImage(
                urlString: fav.poster,
                headers: headers,
                isPrivate: isPriv,
                title: fav.title,
                maxPixelDimension: 540
            )
            let video = CmsVideo(id: fav.id, title: fav.title, poster: fav.poster, remarks: fav.remarks)
            let postcard = CollectiblePostcardView(
                frame: host.bounds,
                style: style,
                video: video,
                posterImage: cached,
                dateStamp: LibraryHubFormatters.postcardDateStamp(fav.updated),
                showDevelopWash: false
            )
            postcard.isUserInteractionEnabled = false
            postcard.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(postcard)
            deckContainer.addSubview(host)
            cardHosts.append(host)

            if cached == nil, (!fav.poster.isEmpty || !fav.title.isEmpty) {
                if let token = PosterImageLoader.shared.loadImage(
                    urlString: fav.poster,
                    headers: headers,
                    isPrivate: isPriv,
                    title: fav.title,
                    maxPixelDimension: 540
                ) { [weak postcard] img in
                    guard let img = img else { return }
                    postcard?.updateArtwork(img, animated: true)
                } {
                    tokenBag.append(token)
                }
            }
        }
        layoutDeckCards()
    }

    func configureHistory(
        items: [WatchHistoryItem],
        spreadPermille: Int,
        siteNameProvider: (WatchHistoryItem) -> String,
        headersProvider: (String) -> [String: String],
        isPrivateProvider: (String) -> Bool
    ) {
        self.spreadPermille = spreadPermille
        let capped = Array(items.prefix(HubStackDeckMetrics.maxRenderedCards))
        let digest = "hist|" + capped.map { "\($0.key):\($0.position):\($0.updated)" }.joined(separator: ";")
        guard currentDigest != digest else {
            layoutDeckCards()
            return
        }
        currentDigest = digest
        clearCards()

        let geom = HubStackDeckMetrics.geometry(containerWidth: max(320, contentView.bounds.width), itemCount: capped.count, spreadPermille: spreadPermille)
        for (idx, hist) in capped.enumerated() {
            let host = makeCardHost(index: idx, size: CGSize(width: geom.cardW, height: geom.cardH))
            let card = HubStackHistoryCardView(
                frame: host.bounds,
                item: hist,
                siteName: siteNameProvider(hist),
                headers: headersProvider(hist.site),
                isPrivate: isPrivateProvider(hist.site)
            )
            card.isUserInteractionEnabled = false
            card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(card)
            deckContainer.addSubview(host)
            cardHosts.append(host)
        }
        layoutDeckCards()
    }

    private func clearCards() {
        tokenBag.cancelAll()
        for host in cardHosts { host.removeFromSuperview() }
        cardHosts.removeAll()
    }

    private func makeCardHost(index: Int, size: CGSize) -> UIControl {
        let ctrl = UIControl(frame: CGRect(origin: .zero, size: size))
        ctrl.tag = index
        ctrl.backgroundColor = .clear
        ctrl.layer.shadowColor = UIColor.black.cgColor
        ctrl.layer.shadowOpacity = 0.14
        ctrl.layer.shadowRadius = 16
        ctrl.layer.shadowOffset = CGSize(width: 0, height: -3)
        ctrl.addTarget(self, action: #selector(handleCardTap(_:)), for: .touchUpInside)
        return ctrl
    }

    private func layoutDeckCards() {
        guard !cardHosts.isEmpty, contentView.bounds.width > 10 else { return }
        let geom = HubStackDeckMetrics.geometry(
            containerWidth: contentView.bounds.width,
            itemCount: cardHosts.count,
            spreadPermille: spreadPermille
        )
        let originX = ((contentView.bounds.width - geom.cardW) * 0.5).rounded()
        for (idx, host) in cardHosts.enumerated() {
            let y = CGFloat(idx) * geom.stepY
            let savedTransform = host.transform
            if !savedTransform.isIdentity {
                host.transform = .identity
            }
            host.frame = CGRect(x: originX, y: y, width: geom.cardW, height: geom.cardH)
            host.layer.zPosition = CGFloat(idx)
            host.layer.shadowPath = UIBezierPath(roundedRect: host.bounds, cornerRadius: 18).cgPath
            if !savedTransform.isIdentity {
                host.transform = savedTransform
            }
        }
    }

    @objc private func handleCardTap(_ sender: UIControl) {
        MarcoHaptics.selection()
        let idx = sender.tag
        let frontNeighbor: UIView? = (idx + 1 < cardHosts.count) ? cardHosts[idx + 1] : nil
        onSelectCardIndex?(idx, sender, frontNeighbor)
    }

    @objc private func handlePinch(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinchBasePermille = spreadPermille
        case .changed:
            guard pinch.scale.isFinite else { return }
            let clampedScale = min(max(pinch.scale, 0.05), 4.0)
            let delta = Int(((clampedScale - 1.0) * 620.0).rounded())
            let next = min(max(pinchBasePermille + delta, 0), 1000)
            if abs(next - spreadPermille) >= 8 {
                spreadPermille = next
                layoutDeckCards()
                onSpreadPermilleChanged?(next, false)
            }
        case .ended, .cancelled, .failed:
            MarcoHaptics.selection()
            onSpreadPermilleChanged?(spreadPermille, true)
        default:
            break
        }
    }
}

// MARK: - In-Place Lifted Stack Card Popup Overlay (Returns to Exact Origin Without Folding Sibling Cards)

internal final class HubInPlaceLiftedCardOverlayView: UIView, UIGestureRecognizerDelegate {
    private weak var sourceView: UIView?
    private weak var frontNeighborView: UIView?
    private weak var hostView: UIView?
    private let initialOriginRect: CGRect
    private let initialFrontNeighborRect: CGRect?

    private let dimBackdropView = UIView()
    private let popupPanel = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let primaryButton = UIButton(type: .system)
    private let destructiveButton = UIButton(type: .system)
    private let liftedCardHolder = UIView()
    private let cardView: UIView
    private let closeButton = UIButton(type: .system)

    private let tokenBag = HubTokenCancelBag()
    private let onPrimary: () -> Void
    private let onDestructive: () -> Void
    private let onClosed: () -> Void

    private var targetCardRect: CGRect = .zero
    private var targetPanelRect: CGRect = .zero
    private var liftedFitScale: CGFloat = 1.0
    private var isDismissing: Bool = false
    private var hasCompletedDismissal: Bool = false
    private var hasPresented: Bool = false
    private var activePresentAnimator: UIViewPropertyAnimator?
    private var activeReturnAnimator: UIViewPropertyAnimator?
    private var panBaseBackdropAlpha: CGFloat = 1.0
    private var panBasePanelAlpha: CGFloat = 1.0
    private var panBaseCloseAlpha: CGFloat = 1.0

    init(
        hostView: UIView,
        sourceView: UIView,
        frontNeighborView: UIView? = nil,
        cardView: UIView,
        artworkLoadToken: PosterImageLoadToken?,
        workTitle: String,
        detailSubtitle: String,
        primaryTitle: String,
        destructiveTitle: String,
        destructiveSymbol: String,
        onPrimary: @escaping () -> Void,
        onDestructive: @escaping () -> Void,
        onClosed: @escaping () -> Void
    ) {
        self.hostView = hostView
        self.sourceView = sourceView
        self.frontNeighborView = frontNeighborView
        self.cardView = cardView
        let rawOrigin = sourceView.convert(sourceView.bounds, to: hostView)
        let safeW = rawOrigin.width > 10 ? rawOrigin.width : max(260, min(hostView.bounds.width - 32, 360))
        let safeH = rawOrigin.height > 10 ? rawOrigin.height : (safeW / 1.56).rounded()
        self.initialOriginRect = CGRect(
            x: rawOrigin.width > 10 ? rawOrigin.minX : ((hostView.bounds.width - safeW) * 0.5).rounded(),
            y: rawOrigin.height > 10 ? rawOrigin.minY : ((hostView.bounds.height - safeH) * 0.5).rounded(),
            width: safeW,
            height: safeH
        )
        if let neighbor = frontNeighborView, neighbor.bounds.width > 10, neighbor.bounds.height > 10 {
            self.initialFrontNeighborRect = neighbor.convert(neighbor.bounds, to: hostView)
        } else {
            self.initialFrontNeighborRect = nil
        }
        self.tokenBag.set(artworkLoadToken)
        self.onPrimary = onPrimary
        self.onDestructive = onDestructive
        self.onClosed = onClosed
        super.init(frame: hostView.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityIdentifier = "marco.library.hub_lifted_overlay"
        accessibilityViewIsModal = true
        setup(
            workTitle: workTitle,
            detailSubtitle: detailSubtitle,
            primaryTitle: primaryTitle,
            destructiveTitle: destructiveTitle,
            destructiveSymbol: destructiveSymbol
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        tokenBag.cancelAll()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, hasPresented, !hasCompletedDismissal {
            activePresentAnimator?.stopAnimation(true)
            activePresentAnimator = nil
            activeReturnAnimator?.stopAnimation(true)
            activeReturnAnimator = nil
            sourceView?.layer.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sourceView?.transform = .identity
            sourceView?.alpha = 1
            CATransaction.commit()
        }
    }

    private func freezeInFlightAnimations() {
        let curCardPos = liftedCardHolder.layer.presentation()?.position ?? liftedCardHolder.center
        let curCardTransform = liftedCardHolder.layer.presentation()?.affineTransform() ?? liftedCardHolder.transform
        let curCardShadowOp = liftedCardHolder.layer.presentation()?.shadowOpacity ?? liftedCardHolder.layer.shadowOpacity
        let curCardShadowRad = liftedCardHolder.layer.presentation()?.shadowRadius ?? liftedCardHolder.layer.shadowRadius
        let curCardShadowOff = liftedCardHolder.layer.presentation()?.shadowOffset ?? liftedCardHolder.layer.shadowOffset
        let curPanelAlpha = CGFloat(popupPanel.layer.presentation()?.opacity ?? Float(popupPanel.alpha))
        let curPanelTransform = popupPanel.layer.presentation()?.affineTransform() ?? popupPanel.transform
        let curBackdropAlpha = CGFloat(dimBackdropView.layer.presentation()?.opacity ?? Float(dimBackdropView.alpha))
        let curCloseAlpha = CGFloat(closeButton.layer.presentation()?.opacity ?? Float(closeButton.alpha))
        let curCloseTransform = closeButton.layer.presentation()?.affineTransform() ?? closeButton.transform

        activePresentAnimator?.stopAnimation(true)
        activePresentAnimator = nil
        liftedCardHolder.layer.removeAllAnimations()
        popupPanel.layer.removeAllAnimations()
        dimBackdropView.layer.removeAllAnimations()
        closeButton.layer.removeAllAnimations()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        liftedCardHolder.center = curCardPos
        liftedCardHolder.transform = curCardTransform
        liftedCardHolder.layer.shadowOpacity = curCardShadowOp
        liftedCardHolder.layer.shadowRadius = curCardShadowRad
        liftedCardHolder.layer.shadowOffset = curCardShadowOff
        popupPanel.alpha = curPanelAlpha
        popupPanel.transform = curPanelTransform
        dimBackdropView.alpha = curBackdropAlpha
        closeButton.alpha = curCloseAlpha
        closeButton.transform = curCloseTransform
        CATransaction.commit()
    }

    private func setup(
        workTitle: String,
        detailSubtitle: String,
        primaryTitle: String,
        destructiveTitle: String,
        destructiveSymbol: String
    ) {
        backgroundColor = .clear

        dimBackdropView.frame = bounds
        dimBackdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimBackdropView.alpha = 0
        applyBackdropColor()
        addSubview(dimBackdropView)

        let backdropTap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap))
        dimBackdropView.addGestureRecognizer(backdropTap)

        // Keep clipsToBounds = false so popupPanel's shadowPath elevation shadow is not clipped away.
        popupPanel.backgroundColor = MarcoColors.elevatedSurface
        popupPanel.applyContinuousCorners(26, clipsToBounds: false)
        popupPanel.applyHairlineBorder()
        popupPanel.layer.shadowColor = UIColor.black.cgColor
        popupPanel.layer.shadowOpacity = 0.32
        popupPanel.layer.shadowRadius = 28
        popupPanel.layer.shadowOffset = CGSize(width: 0, height: 14)
        popupPanel.alpha = 0
        addSubview(popupPanel)

        titleLabel.text = workTitle
        titleLabel.font = UIFont.systemFont(ofSize: 16.5, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        popupPanel.addSubview(titleLabel)

        subtitleLabel.text = detailSubtitle
        subtitleLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .medium)
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.numberOfLines = 2
        subtitleLabel.lineBreakMode = .byTruncatingTail
        popupPanel.addSubview(subtitleLabel)

        primaryButton.backgroundColor = MarcoColors.accentTint
        primaryButton.tintColor = .white
        primaryButton.setTitleColor(.white, for: .normal)
        primaryButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.5, weight: .bold)
        primaryButton.setImage(
            MarcoSymbols.image("play.fill", pointSize: 12.5, weight: .bold, hierarchicalColor: .white),
            for: .normal
        )
        primaryButton.setTitle("  \(primaryTitle)", for: .normal)
        primaryButton.applyContinuousCorners(14)
        primaryButton.accessibilityIdentifier = "marco.library.hub_lifted_primary_btn"
        primaryButton.addTarget(self, action: #selector(handlePrimaryTap), for: .touchUpInside)
        popupPanel.addSubview(primaryButton)

        destructiveButton.backgroundColor = MarcoColors.destructive.withAlphaComponent(0.14)
        destructiveButton.tintColor = MarcoColors.destructive
        destructiveButton.setTitleColor(MarcoColors.destructive, for: .normal)
        destructiveButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.5, weight: .semibold)
        destructiveButton.setImage(
            MarcoSymbols.image(destructiveSymbol, pointSize: 13.5, weight: .semibold, hierarchicalColor: MarcoColors.destructive),
            for: .normal
        )
        destructiveButton.setTitle("  \(destructiveTitle)", for: .normal)
        destructiveButton.applyContinuousCorners(14)
        destructiveButton.layer.borderWidth = 0.75
        destructiveButton.layer.borderColor = MarcoColors.destructive.withAlphaComponent(0.24).cgColor
        destructiveButton.accessibilityIdentifier = "marco.library.hub_lifted_destructive_btn"
        destructiveButton.addTarget(self, action: #selector(handleDestructiveTap), for: .touchUpInside)
        popupPanel.addSubview(destructiveButton)

        // Size liftedCardHolder BEFORE attaching cardView with empty autoresizingMask so UIKit never double-expands cardView!
        let cardBounds = CGRect(origin: .zero, size: initialOriginRect.size)
        liftedCardHolder.backgroundColor = .clear
        liftedCardHolder.layer.allowsGroupOpacity = false
        liftedCardHolder.bounds = cardBounds
        liftedCardHolder.center = CGPoint(x: initialOriginRect.midX, y: initialOriginRect.midY)
        liftedCardHolder.layer.shadowColor = UIColor.black.cgColor
        liftedCardHolder.layer.shadowOpacity = 0.34
        liftedCardHolder.layer.shadowRadius = 16
        liftedCardHolder.layer.shadowOffset = CGSize(width: 0, height: -3)
        liftedCardHolder.layer.shadowPath = UIBezierPath(roundedRect: cardBounds, cornerRadius: 18).cgPath
        addSubview(liftedCardHolder)

        cardView.translatesAutoresizingMaskIntoConstraints = true
        cardView.autoresizingMask = []
        cardView.isUserInteractionEnabled = false
        cardView.frame = cardBounds
        liftedCardHolder.addSubview(cardView)
        cardView.setNeedsLayout()
        cardView.layoutIfNeeded()

        closeButton.backgroundColor = .secondarySystemGroupedBackground
        closeButton.tintColor = .label
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.layer.cornerRadius = 22
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            closeButton.backgroundColor = .clear
            closeButton.configuration = .glass()
        }
        #endif
        closeButton.accessibilityLabel = "放回卡片"
        closeButton.accessibilityIdentifier = "marco.library.hub_lifted_close_btn"
        closeButton.frame = CGRect(x: cardBounds.width - 50, y: 6, width: 44, height: 44)
        closeButton.alpha = 0
        closeButton.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        closeButton.addTarget(self, action: #selector(handleCloseTap), for: .touchUpInside)
        liftedCardHolder.addSubview(closeButton)

        let cardTap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
        cardTap.delegate = self
        liftedCardHolder.addGestureRecognizer(cardTap)

        let pullPan = UIPanGestureRecognizer(target: self, action: #selector(handlePullPan(_:)))
        pullPan.delegate = self
        pullPan.maximumNumberOfTouches = 1
        addGestureRecognizer(pullPan)

        computeTargetGeometry()
    }

    private func applyBackdropColor() {
        let isDark = traitCollection.userInterfaceStyle != .light
        dimBackdropView.backgroundColor = UIColor.black.withAlphaComponent(isDark ? 0.56 : 0.38)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyBackdropColor()
            popupPanel.applyHairlineBorder()
        }
    }

    private func computeTargetGeometry() {
        let hostInsets = hostView?.safeAreaInsets ?? safeAreaInsets
        let safeRect = bounds.inset(by: hostInsets)
        let originW = max(180, initialOriginRect.width)
        let originH = max(110, initialOriginRect.height)

        let panelPad: CGFloat = 10
        let buttonH: CGFloat = 46
        let hasSub = !(subtitleLabel.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let subGap: CGFloat = hasSub ? 4 : 0

        let maxCardW = max(220, safeRect.width - 16 - panelPad * 2)
        let provisionalW = min(originW, maxCardW)
        let rawProvisionalContentW = max(180, provisionalW + panelPad * 2 - 28)
        let provisionalContentW = safeRect.height < 440 ? min(rawProvisionalContentW, 272) : rawProvisionalContentW
        let provisionalTitleH = min(46, ceil(titleLabel.sizeThatFits(CGSize(width: provisionalContentW, height: 46)).height))
        let provisionalSubH: CGFloat = hasSub ? min(38, ceil(subtitleLabel.sizeThatFits(CGSize(width: provisionalContentW, height: 38)).height)) : 0
        let chromeH = panelPad + 12 + provisionalTitleH + subGap + provisionalSubH + 14 + buttonH + 14
        let availPopupH = max(220, safeRect.height - 20)
        let maxCardH = max(92, availPopupH - chromeH)

        // Portrait keeps 1:1 card size (liftedFitScale == 1.0); compact landscape scales down smoothly so both buttons never clip.
        liftedFitScale = min(1.0, min(maxCardW / originW, maxCardH / originH))
        let targetCardW = (originW * liftedFitScale).rounded()
        let targetCardH = (originH * liftedFitScale).rounded()

        let popupW = max(targetCardW + panelPad * 2, min(260, safeRect.width - 16)).rounded()
        let contentW = max(180, popupW - 28)

        let titleH = min(46, ceil(titleLabel.sizeThatFits(CGSize(width: contentW, height: 46)).height))
        let subH: CGFloat = hasSub ? min(38, ceil(subtitleLabel.sizeThatFits(CGSize(width: contentW, height: 38)).height)) : 0

        let cardBottomOffset = panelPad + targetCardH
        let titleY = cardBottomOffset + 12
        let subY = titleY + titleH + subGap
        let buttonsY = subY + subH + 14
        let popupH = (buttonsY + buttonH + 14).rounded()

        // Keep horizontally aligned with the original tapped card (crucial for iPad split pane) and pull card cleanly out of its stack pocket.
        let minCenterX = safeRect.minX + popupW * 0.5 + 8
        let maxCenterX = safeRect.maxX - popupW * 0.5 - 8
        let targetCenterX: CGFloat
        if minCenterX <= maxCenterX {
            targetCenterX = min(max(initialOriginRect.midX, minCenterX), maxCenterX)
        } else {
            targetCenterX = safeRect.midX
        }

        let pocketClearedMinY: CGFloat
        if let frontRect = initialFrontNeighborRect {
            // Pull the card up enough to clear the front pocket lip when vertical safe-area headroom allows.
            pocketClearedMinY = min(initialOriginRect.minY - 24, frontRect.minY - targetCardH - 4)
        } else {
            pocketClearedMinY = initialOriginRect.minY - 18
        }
        let desiredCardMinY = max(initialOriginRect.minY - 168, pocketClearedMinY)
        let desiredPanelMinY = desiredCardMinY - panelPad
        let verticalMargin: CGFloat = safeRect.height < 420 ? 10 : 14
        let minPanelY = safeRect.minY + verticalMargin
        let maxPanelY = max(minPanelY, safeRect.maxY - popupH - verticalMargin)
        let clampedPanelMinY = min(max(desiredPanelMinY, minPanelY), maxPanelY)

        targetPanelRect = CGRect(
            x: (targetCenterX - popupW * 0.5).rounded(),
            y: clampedPanelMinY.rounded(),
            width: popupW,
            height: popupH
        )
        targetCardRect = CGRect(
            x: (targetPanelRect.midX - targetCardW * 0.5).rounded(),
            y: (targetPanelRect.minY + panelPad).rounded(),
            width: targetCardW,
            height: targetCardH
        )

        popupPanel.bounds = CGRect(origin: .zero, size: targetPanelRect.size)
        popupPanel.center = CGPoint(x: targetPanelRect.midX, y: targetPanelRect.midY)
        popupPanel.layer.shadowPath = UIBezierPath(roundedRect: popupPanel.bounds, cornerRadius: 26).cgPath

        titleLabel.frame = CGRect(x: 14, y: titleY, width: contentW, height: titleH)
        subtitleLabel.isHidden = !hasSub
        subtitleLabel.frame = CGRect(x: 14, y: subY, width: contentW, height: subH)

        let btnGap: CGFloat = 10
        let singleBtnW = ((contentW - btnGap) * 0.5).rounded()
        primaryButton.frame = CGRect(x: 14, y: buttonsY, width: singleBtnW, height: buttonH)
        destructiveButton.frame = CGRect(
            x: 14 + singleBtnW + btnGap,
            y: buttonsY,
            width: contentW - singleBtnW - btnGap,
            height: buttonH
        )
    }

    private func animateHolderShadow(
        toOpacity: Float,
        toRadius: CGFloat,
        toOffset: CGSize,
        duration: TimeInterval
    ) {
        let l = liftedCardHolder.layer
        let fromOpacity = l.presentation()?.shadowOpacity ?? l.shadowOpacity
        let fromRadius = l.presentation()?.shadowRadius ?? l.shadowRadius
        let fromOffset = l.presentation()?.shadowOffset ?? l.shadowOffset

        let timing = CAMediaTimingFunction(name: .easeOut)
        let opAnim = CABasicAnimation(keyPath: "shadowOpacity")
        opAnim.fromValue = fromOpacity
        opAnim.toValue = toOpacity
        opAnim.duration = duration
        opAnim.timingFunction = timing

        let radAnim = CABasicAnimation(keyPath: "shadowRadius")
        radAnim.fromValue = fromRadius
        radAnim.toValue = toRadius
        radAnim.duration = duration
        radAnim.timingFunction = timing

        let offAnim = CABasicAnimation(keyPath: "shadowOffset")
        offAnim.fromValue = NSValue(cgSize: fromOffset)
        offAnim.toValue = NSValue(cgSize: toOffset)
        offAnim.duration = duration
        offAnim.timingFunction = timing

        l.shadowOpacity = toOpacity
        l.shadowRadius = toRadius
        l.shadowOffset = toOffset
        l.add(opAnim, forKey: "marco.lifted.shadowOpacity")
        l.add(radAnim, forKey: "marco.lifted.shadowRadius")
        l.add(offAnim, forKey: "marco.lifted.shadowOffset")

        // Also dissolve CollectiblePostcardView's inner drop shadow on return so it never double-stacks over sourceView.
        if toOpacity <= 0.001, cardView.layer.shadowOpacity > 0.001 {
            let innerFrom = cardView.layer.presentation()?.shadowOpacity ?? cardView.layer.shadowOpacity
            let innerAnim = CABasicAnimation(keyPath: "shadowOpacity")
            innerAnim.fromValue = innerFrom
            innerAnim.toValue = Float(0.0)
            innerAnim.duration = duration
            innerAnim.timingFunction = timing
            cardView.layer.shadowOpacity = 0.0
            cardView.layer.add(innerAnim, forKey: "marco.lifted.innerShadowOpacity")
        }
    }

    func present() {
        guard !hasPresented else { return }
        hasPresented = true

        // Hide ONLY the tapped original card; all sibling cards in the stack remain stationary and unfolded.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sourceView?.transform = .identity
        sourceView?.alpha = 0
        CATransaction.commit()

        let panelStartOffsetY = (initialOriginRect.minY - targetCardRect.minY) * 0.24 + 10
        popupPanel.transform = CGAffineTransform(translationX: 0, y: panelStartOffsetY).scaledBy(x: 0.95, y: 0.95)
        popupPanel.alpha = 0

        let targetCenter = CGPoint(x: targetCardRect.midX, y: targetCardRect.midY)
        let targetScale = CGAffineTransform(scaleX: liftedFitScale, y: liftedFitScale)

        if UIAccessibility.isReduceMotionEnabled {
            dimBackdropView.alpha = 1
            popupPanel.transform = .identity
            popupPanel.alpha = 1
            liftedCardHolder.center = targetCenter
            liftedCardHolder.transform = targetScale
            liftedCardHolder.layer.shadowOpacity = 0.44
            liftedCardHolder.layer.shadowRadius = 24
            liftedCardHolder.layer.shadowOffset = CGSize(width: 0, height: 12)
            closeButton.alpha = 1
            closeButton.transform = .identity
            return
        }

        animateHolderShadow(toOpacity: 0.44, toRadius: 24, toOffset: CGSize(width: 0, height: 12), duration: 0.30)

        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.dimBackdropView.alpha = 1
        }

        let animator = UIViewPropertyAnimator(duration: 0.36, dampingRatio: 0.86) {
            self.liftedCardHolder.center = targetCenter
            self.liftedCardHolder.transform = targetScale
            self.popupPanel.transform = .identity
            self.popupPanel.alpha = 1
            self.closeButton.alpha = 1
            self.closeButton.transform = .identity
        }
        animator.addCompletion { [weak self] _ in
            self?.activePresentAnimator = nil
        }
        activePresentAnimator = animator
        animator.startAnimation()
    }

    private func liveReturnRect() -> CGRect {
        if let src = sourceView, let host = hostView, src.window != nil, src.bounds.width > 10, src.bounds.height > 10 {
            let saved = src.transform
            if !saved.isIdentity {
                src.transform = .identity
            }
            let converted = src.convert(src.bounds, to: host)
            if !saved.isIdentity {
                src.transform = saved
            }
            return converted
        }
        return initialOriginRect
    }

    private func liveFrontPocketMinY() -> CGFloat? {
        if let neighbor = frontNeighborView, let host = hostView, neighbor.window != nil, neighbor.bounds.height > 10 {
            return neighbor.convert(neighbor.bounds, to: host).minY
        }
        return initialFrontNeighborRect?.minY
    }

    private func completeDismissal(extraCompletion: (() -> Void)? = nil) {
        guard !hasCompletedDismissal else { return }
        hasCompletedDismissal = true
        activePresentAnimator = nil
        activeReturnAnimator = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sourceView?.transform = .identity
        sourceView?.alpha = 1
        CATransaction.commit()
        removeFromSuperview()
        onClosed()
        extraCompletion?()
    }

    func dismissReturningToOrigin(animated: Bool = true, releaseVelocityY: CGFloat = 0, completion: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        tokenBag.cancelAll()
        freezeInFlightAnimations()

        let returnRect = liveReturnRect()
        guard animated && !UIAccessibility.isReduceMotionEnabled else {
            completeDismissal(extraCompletion: completion)
            return
        }

        let destCenter = CGPoint(x: returnRect.midX, y: returnRect.midY)
        let currentCenter = liftedCardHolder.center
        let curTransform = liftedCardHolder.transform
        let curScaleX = max(0.2, hypot(curTransform.a, curTransform.c))
        let curScaleY = max(0.2, hypot(curTransform.b, curTransform.d))
        let curHalfH = liftedCardHolder.bounds.height * curScaleY * 0.5
        let curMaxY = currentCenter.y + curHalfH

        let travelY = destCenter.y - currentCenter.y
        let travelDist = hypot(destCenter.x - currentCenter.x, travelY)
        let returnDuration: TimeInterval = travelDist > 80 ? 0.28 : 0.23

        // Seed the real in-deck `sourceView` (which sits at its true zPosition BEHIND `cardHosts[idx + 1...]`)
        // at the exact current lifted position & scale so it glides directly UNDER the lower stack cards with zero end-pop!
        var seededInDeckSource = false
        if let src = sourceView, let deckSup = src.superview, src.window != nil {
            let curCenterInDeck = deckSup.convert(currentCenter, from: self)
            let tx = curCenterInDeck.x - src.center.x
            let ty = curCenterInDeck.y - src.center.y
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            src.transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: curScaleX, y: curScaleY)
            src.alpha = 1
            CATransaction.commit()
            seededInDeckSource = true
        }

        let pocketMinY = liveFrontPocketMinY()
        let clearedFrontPocket = (pocketMinY == nil) || (curMaxY <= (pocketMinY! + 3.0))

        if seededInDeckSource && clearedFrontPocket {
            // Card is above the lower neighbor's top lip: hand off 100% to `sourceView` immediately at t = 0
            // so the descending card slides physically behind the lower cards (including wavy stamp teeth & shadows).
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            liftedCardHolder.alpha = 0
            liftedCardHolder.isHidden = true
            CATransaction.commit()
        } else {
            animateHolderShadow(toOpacity: 0.0, toRadius: 12, toOffset: CGSize(width: 0, height: -2), duration: returnDuration * 0.5)
            if seededInDeckSource {
                // Top-of-screen card that already overlapped the lower neighbor while lifted:
                // dissolve the foreground overlay copy during the FIRST 42% of the glide while both copies
                // follow the exact same spring animator, so the final 58% of the tuck and landing are 100% behind the lower cards.
                UIView.animate(
                    withDuration: min(0.11, returnDuration * 0.42),
                    delay: 0,
                    options: [.curveEaseInOut, .beginFromCurrentState]
                ) {
                    self.liftedCardHolder.alpha = 0
                }
            }
        }

        // Preserve popupPanel's drag momentum direction so it never reverses upward against a downward pull.
        let curPanelTY = popupPanel.transform.ty
        let baseExitY = (returnRect.minY - targetCardRect.minY) * 0.20 + 6
        let panelExitOffsetY = travelY >= 0 ? max(baseExitY, curPanelTY + 12) : min(baseExitY, curPanelTY - 6)
        UIView.animate(
            withDuration: 0.16,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.dimBackdropView.alpha = 0
            self.popupPanel.alpha = 0
            self.popupPanel.transform = CGAffineTransform(translationX: 0, y: panelExitOffsetY).scaledBy(x: 0.95, y: 0.95)
            self.closeButton.alpha = 0
            self.closeButton.transform = CGAffineTransform(scaleX: 0.80, y: 0.80)
        }

        // Critically-damped return glide driving BOTH `sourceView` (in-deck behind lower cards) and `liftedCardHolder`.
        let normVy: CGFloat
        if abs(travelY) > 8, abs(releaseVelocityY) > 20 {
            normVy = min(max(releaseVelocityY / travelY, 0.0), 8.0)
        } else {
            normVy = 0
        }
        let timing = UISpringTimingParameters(dampingRatio: 0.96, initialVelocity: CGVector(dx: 0, dy: normVy))
        let animator = UIViewPropertyAnimator(duration: returnDuration, timingParameters: timing)
        animator.addAnimations {
            if seededInDeckSource {
                self.sourceView?.transform = .identity
            }
            if !self.liftedCardHolder.isHidden {
                self.liftedCardHolder.center = destCenter
                self.liftedCardHolder.transform = .identity
            }
        }
        animator.addCompletion { [weak self, weak src = sourceView] _ in
            if let self = self {
                self.completeDismissal(extraCompletion: completion)
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                src?.transform = .identity
                src?.alpha = 1
                CATransaction.commit()
            }
        }
        activeReturnAnimator = animator
        animator.startAnimation()
    }

    func dismissImmediately() {
        guard !hasCompletedDismissal else { return }
        isDismissing = true
        tokenBag.cancelAll()
        isUserInteractionEnabled = false
        activePresentAnimator?.stopAnimation(true)
        activePresentAnimator = nil
        activeReturnAnimator?.stopAnimation(true)
        activeReturnAnimator = nil
        layer.removeAllAnimations()
        sourceView?.layer.removeAllAnimations()
        liftedCardHolder.layer.removeAllAnimations()
        cardView.layer.removeAllAnimations()
        popupPanel.layer.removeAllAnimations()
        dimBackdropView.layer.removeAllAnimations()
        closeButton.layer.removeAllAnimations()
        completeDismissal()
    }

    private func dismissForAction(scaleOut: Bool, action: @escaping () -> Void) {
        guard !isDismissing else { return }
        isDismissing = true
        tokenBag.cancelAll()
        isUserInteractionEnabled = false
        freezeInFlightAnimations()

        guard !UIAccessibility.isReduceMotionEnabled else {
            completeDismissal(extraCompletion: action)
            return
        }

        let returnRect = liveReturnRect()
        animateHolderShadow(toOpacity: 0.0, toRadius: 12, toOffset: .zero, duration: 0.18)
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.dimBackdropView.alpha = 0
            self.popupPanel.alpha = 0
            self.popupPanel.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            self.closeButton.alpha = 0
            if scaleOut {
                // Destructive action: shrink and fade out the removed card smoothly.
                self.liftedCardHolder.alpha = 0
                self.liftedCardHolder.transform = CGAffineTransform(scaleX: self.liftedFitScale * 0.90, y: self.liftedFitScale * 0.90)
            } else {
                // Primary action: keep card opaque and dock smoothly onto its stack slot before zoom push (zero blank-hole flash).
                self.liftedCardHolder.center = CGPoint(x: returnRect.midX, y: returnRect.midY)
                self.liftedCardHolder.transform = .identity
            }
        } completion: { [weak self, weak src = sourceView] _ in
            if let self = self {
                self.completeDismissal(extraCompletion: action)
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                src?.alpha = 1
                CATransaction.commit()
            }
        }
    }

    // MARK: - Actions & Pull-Down Gesture

    @objc private func handleBackdropTap() {
        MarcoHaptics.selection()
        dismissReturningToOrigin(animated: true)
    }

    @objc private func handleCloseTap() {
        MarcoHaptics.selection()
        dismissReturningToOrigin(animated: true)
    }

    @objc private func handleCardTap() {
        MarcoHaptics.selection()
        dismissReturningToOrigin(animated: true)
    }

    @objc private func handlePrimaryTap() {
        MarcoHaptics.selection()
        dismissForAction(scaleOut: false, action: onPrimary)
    }

    @objc private func handleDestructiveTap() {
        MarcoHaptics.warning()
        dismissForAction(scaleOut: true, action: onDestructive)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = gestureRecognizer as? UIPanGestureRecognizer {
            let v = pan.velocity(in: self)
            return abs(v.y) >= abs(v.x) * 0.9
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UITapGestureRecognizer {
            if let v = touch.view, v === closeButton || v.isDescendant(of: closeButton) {
                return false
            }
        }
        if gestureRecognizer is UIPanGestureRecognizer {
            if let v = touch.view,
               v === primaryButton || v.isDescendant(of: primaryButton) ||
               v === destructiveButton || v.isDescendant(of: destructiveButton) ||
               v === closeButton || v.isDescendant(of: closeButton)
            {
                return false
            }
        }
        return true
    }

    @objc private func handlePullPan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }

        switch pan.state {
        case .began:
            freezeInFlightAnimations()
            panBaseBackdropAlpha = max(0.05, dimBackdropView.alpha)
            panBasePanelAlpha = max(0.05, popupPanel.alpha)
            panBaseCloseAlpha = max(0.05, closeButton.alpha)
            let curOffsetY = liftedCardHolder.center.y - targetCardRect.midY
            let seededDY = curOffsetY >= 0 ? curOffsetY : (curOffsetY / 0.22)
            pan.setTranslation(CGPoint(x: 0, y: seededDY), in: self)

        case .changed:
            let dy = pan.translation(in: self).y
            let effectiveY: CGFloat = dy >= 0 ? dy : dy * 0.22
            let progress = min(max(dy / 160.0, 0), 1)
            let scale = liftedFitScale * (1.0 - progress * 0.04)
            liftedCardHolder.center = CGPoint(x: targetCardRect.midX, y: targetCardRect.midY + effectiveY)
            liftedCardHolder.transform = CGAffineTransform(scaleX: scale, y: scale)
            popupPanel.transform = CGAffineTransform(translationX: 0, y: effectiveY * 0.85).scaledBy(
                x: 1.0 - progress * 0.04,
                y: 1.0 - progress * 0.04
            )
            popupPanel.alpha = min(panBasePanelAlpha, max(0.0, 1.0 - progress * 1.15))
            dimBackdropView.alpha = min(panBaseBackdropAlpha, max(0.0, 1.0 - progress * 0.85))
            closeButton.alpha = min(panBaseCloseAlpha, max(0.0, 1.0 - progress * 1.4))

        case .ended, .cancelled, .failed:
            let dy = pan.translation(in: self).y
            let vy = pan.velocity(in: self).y
            if dy > 64 || vy > 460 {
                MarcoHaptics.selection()
                dismissReturningToOrigin(animated: true, releaseVelocityY: vy)
            } else {
                let animator = UIViewPropertyAnimator(duration: 0.30, dampingRatio: 0.86) {
                    self.liftedCardHolder.center = CGPoint(x: self.targetCardRect.midX, y: self.targetCardRect.midY)
                    self.liftedCardHolder.transform = CGAffineTransform(scaleX: self.liftedFitScale, y: self.liftedFitScale)
                    self.popupPanel.transform = .identity
                    self.popupPanel.alpha = 1
                    self.dimBackdropView.alpha = 1
                    self.closeButton.alpha = 1
                }
                animator.addCompletion { [weak self] _ in
                    self?.activePresentAnimator = nil
                }
                activePresentAnimator = animator
                animator.startAnimation()
            }

        default:
            break
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissReturningToOrigin(animated: true)
        return true
    }
}
