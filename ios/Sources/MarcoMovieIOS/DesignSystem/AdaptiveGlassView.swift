// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — Adaptive Liquid Glass (iOS 26+) & System Material Surface (iOS 14–25)

import UIKit

public enum MarcoGlassStyle: Equatable, Sendable {
    /// Standard translucent chrome surface for floating panels, bars, and sheets.
    case chrome
    /// Lightest airy glass surface for media overlays and subtle pills.
    case ultraThin
    /// Capsule-shaped translucent glass pill (auto-updates radius to height / 2).
    case capsule
}

/// Reusable translucent surface that renders genuine hardware-refractive `UIGlassEffect` on iOS 26+
/// and crisp system materials with a single subtle hairline edge on iOS 14–25.
public final class MarcoGlassSurfaceView: UIView {
    static var fallbackFill: UIColor {
        UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .clear
    }

    public private(set) var style: MarcoGlassStyle
    public let isInteractive: Bool

    public var cornerRadius: CGFloat {
        didSet {
            applyGeometry()
        }
    }

    private let effectView: UIVisualEffectView

    /// Add all foreground subviews to `contentView`.
    public var contentView: UIView {
        effectView.contentView
    }

    public init(
        style: MarcoGlassStyle = .chrome,
        cornerRadius: CGFloat = MarcoRadii.card,
        isInteractive: Bool = false
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.isInteractive = isInteractive
        self.effectView = UIVisualEffectView(effect: Self.makeEffect(for: style, isInteractive: isInteractive))
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func usesNativeGlass26() -> Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return !UIAccessibility.isReduceTransparencyEnabled
        }
        #endif
        return false
    }

    static func makeEffect(for style: MarcoGlassStyle, isInteractive: Bool) -> UIVisualEffect? {
        guard !UIAccessibility.isReduceTransparencyEnabled else { return nil }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Regular glass adapts its contrast to the surface it floats over. Cinema
            // overlays inherit their own controller's dark traits, never a global tint.
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = isInteractive
            return glass
        }
        #endif
        return UIBlurEffect(style: style == .ultraThin ? .systemThinMaterial : .systemChromeMaterial)
    }

    /// For existing effect hosts whose controls are siblings of the material.
    static func applyChrome(to host: UIVisualEffectView, overDark: Bool, radius: CGFloat? = nil) {
        host.overrideUserInterfaceStyle = overDark ? .dark : .unspecified
        host.backgroundColor = fallbackFill
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), usesNativeGlass26() {
            if !(host.effect is UIGlassEffect) {
                host.effect = makeEffect(for: .chrome, isInteractive: false)
                if let radius = radius {
                    host.cornerConfiguration = .corners(radius: .containerConcentric(minimum: radius))
                } else {
                    host.cornerConfiguration = .capsule()
                }
            }
            return
        }
        #endif
        host.effect = makeEffect(for: .chrome, isInteractive: false)
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false

        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceTransparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )

        applyGeometry()
        applyBorder()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public func updateStyle(_ newStyle: MarcoGlassStyle) {
        guard style != newStyle else { return }
        style = newStyle
        effectView.effect = Self.makeEffect(for: newStyle, isInteractive: isInteractive)
        applyGeometry()
        applyBorder()
    }

    @objc private func handleReduceTransparencyChanged() {
        effectView.effect = Self.makeEffect(for: style, isInteractive: isInteractive)
        applyGeometry()
        applyBorder()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let resolvedRadius = (style == .capsule)
            ? min(bounds.width, bounds.height) * 0.5
            : cornerRadius
        if Self.usesNativeGlass26() {
            effectView.contentView.layer.cornerRadius = resolvedRadius
            effectView.contentView.layer.cornerCurve = .continuous
            effectView.contentView.clipsToBounds = true
        } else {
            effectView.layer.cornerRadius = resolvedRadius
            effectView.layer.cornerCurve = .continuous
            effectView.clipsToBounds = true
            effectView.contentView.layer.cornerRadius = resolvedRadius
            effectView.contentView.layer.cornerCurve = .continuous
            effectView.contentView.clipsToBounds = true
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            applyBorder()
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyBorder()
        }
    }

    private func applyGeometry() {
        let resolvedRadius = (style == .capsule)
            ? min(bounds.width, bounds.height) * 0.5
            : cornerRadius

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            if style == .capsule {
                effectView.cornerConfiguration = .capsule()
            } else {
                effectView.cornerConfiguration = .corners(
                    radius: .containerConcentric(minimum: max(cornerRadius, 8))
                )
            }
            effectView.clipsToBounds = true
            effectView.contentView.layer.cornerRadius = resolvedRadius
            effectView.contentView.layer.cornerCurve = .continuous
            effectView.contentView.clipsToBounds = true
            return
        }
        #endif

        effectView.layer.cornerRadius = resolvedRadius
        effectView.layer.cornerCurve = .continuous
        effectView.clipsToBounds = true
        effectView.contentView.layer.cornerRadius = resolvedRadius
        effectView.contentView.layer.cornerCurve = .continuous
        effectView.contentView.clipsToBounds = true
    }

    private func applyBorder() {
        // Keep contentView free for the caller. Adding a second veil here also
        // tints text fields, menus and other controls using inherited traits.
        effectView.backgroundColor = Self.fallbackFill
        let native = Self.usesNativeGlass26()
        effectView.layer.borderWidth = native ? 0 : 1 / max(1, traitCollection.displayScale)
        effectView.layer.borderColor = native ? nil : UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }
}

/// Container that coordinates optical Liquid Glass merging across sibling glass controls on iOS 26+
/// (`UIGlassContainerEffect`) and acts as a clean transparent pass-through container on iOS 14–25.
public final class MarcoGlassContainerView: UIView {
    public var spacing: CGFloat {
        didSet {
            updateContainerSpacing()
        }
    }

    private let effectContainerView: UIVisualEffectView?
    private let fallbackContainerView = UIView()

    /// Place sibling `MarcoGlassSurfaceView` / `MarcoSecondaryGlassButton` views inside `contentView`.
    public var contentView: UIView {
        effectContainerView?.contentView ?? fallbackContainerView
    }

    public init(spacing: CGFloat = 10.0) {
        self.spacing = spacing
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let effect = UIGlassContainerEffect()
            effect.spacing = spacing
            self.effectContainerView = UIVisualEffectView(effect: effect)
        } else {
            self.effectContainerView = nil
        }
        #else
        self.effectContainerView = nil
        #endif
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false

        let host: UIView = effectContainerView ?? fallbackContainerView
        host.translatesAutoresizingMaskIntoConstraints = false
        host.backgroundColor = .clear
        host.isOpaque = false
        host.clipsToBounds = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        guard let hit = super.hitTest(point, with: event) else { return nil }
        let host = contentView
        if hit === self || hit === host || !hit.isDescendant(of: host) {
            return nil
        }
        return hit
    }

    private func updateContainerSpacing() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *),
           let containerEffect = effectContainerView?.effect as? UIGlassContainerEffect {
            containerEffect.spacing = spacing
        }
        #endif
    }
}

// MARK: - Unified iOS 26/27 Liquid Glass Atmospheric Backdrop & Frosted Card Surface

/// Atmospheric warm obsidian-plum Liquid Glass canvas backdrop shared by Settings & Viewing Report
/// (adapting cleanly to pearl-lavender translucent canvas in Light Mode so WCAG AAA contrast holds).
public final class MarcoLiquidGlassBackdropView: UIView {
    private let baseGradientLayer = CAGradientLayer()
    private let topGlowLayer = CAGradientLayer()
    private let bottomGlowLayer = CAGradientLayer()
    private var lastAppliedIsDark: Bool?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true

        baseGradientLayer.startPoint = CGPoint(x: 0.15, y: 0.0)
        baseGradientLayer.endPoint = CGPoint(x: 0.85, y: 1.0)
        baseGradientLayer.locations = [0.0, 0.48, 1.0]
        layer.addSublayer(baseGradientLayer)

        topGlowLayer.type = .radial
        topGlowLayer.startPoint = CGPoint(x: 0.50, y: 0.08)
        topGlowLayer.endPoint = CGPoint(x: 1.18, y: 0.62)
        topGlowLayer.locations = [0.0, 0.55, 1.0]
        layer.addSublayer(topGlowLayer)

        bottomGlowLayer.type = .radial
        bottomGlowLayer.startPoint = CGPoint(x: 0.72, y: 0.92)
        bottomGlowLayer.endPoint = CGPoint(x: 0.05, y: 0.36)
        bottomGlowLayer.locations = [0.0, 0.58, 1.0]
        layer.addSublayer(bottomGlowLayer)

        applyPalette(force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGradientLayer.frame = bounds
        topGlowLayer.frame = bounds
        bottomGlowLayer.frame = bounds
        CATransaction.commit()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyPalette(force: false)
        }
    }

    private func applyPalette(force: Bool) {
        let isDark = traitCollection.userInterfaceStyle != .light
        guard force || lastAppliedIsDark != isDark else { return }
        lastAppliedIsDark = isDark

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isDark {
            backgroundColor = UIColor(red: 0.090, green: 0.071, blue: 0.106, alpha: 1.0)
            baseGradientLayer.colors = [
                UIColor(red: 0.129, green: 0.094, blue: 0.145, alpha: 1.0).cgColor,
                UIColor(red: 0.086, green: 0.067, blue: 0.102, alpha: 1.0).cgColor,
                UIColor(red: 0.149, green: 0.094, blue: 0.137, alpha: 1.0).cgColor,
            ]
            topGlowLayer.colors = [
                UIColor(red: 0.325, green: 0.204, blue: 0.341, alpha: 0.34).cgColor,
                UIColor(red: 0.212, green: 0.133, blue: 0.235, alpha: 0.14).cgColor,
                UIColor.clear.cgColor,
            ]
            bottomGlowLayer.colors = [
                UIColor(red: 0.337, green: 0.165, blue: 0.235, alpha: 0.26).cgColor,
                UIColor(red: 0.196, green: 0.106, blue: 0.165, alpha: 0.10).cgColor,
                UIColor.clear.cgColor,
            ]
        } else {
            backgroundColor = UIColor(red: 0.949, green: 0.941, blue: 0.965, alpha: 1.0)
            baseGradientLayer.colors = [
                UIColor(red: 0.961, green: 0.953, blue: 0.976, alpha: 1.0).cgColor,
                UIColor(red: 0.937, green: 0.933, blue: 0.961, alpha: 1.0).cgColor,
                UIColor(red: 0.953, green: 0.937, blue: 0.957, alpha: 1.0).cgColor,
            ]
            topGlowLayer.colors = [
                UIColor(red: 0.690, green: 0.600, blue: 0.780, alpha: 0.18).cgColor,
                UIColor(red: 0.690, green: 0.600, blue: 0.780, alpha: 0.06).cgColor,
                UIColor.clear.cgColor,
            ]
            bottomGlowLayer.colors = [
                UIColor(red: 0.780, green: 0.580, blue: 0.680, alpha: 0.14).cgColor,
                UIColor.clear.cgColor,
                UIColor.clear.cgColor,
            ]
        }
        CATransaction.commit()
    }
}

/// Content cards sit below floating chrome. A semantic grouped surface avoids
/// compositing a live blur for every report module or settings tile on scroll.
public final class MarcoLiquidGlassCardView: UIView {
    public let contentView = UIView()
    public var cornerRadius: CGFloat {
        didSet { layer.cornerRadius = cornerRadius }
    }

    public init(cornerRadius: CGFloat = 24) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerCurve = .continuous
        layer.cornerRadius = cornerRadius
        clipsToBounds = true
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
