// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — iOS 27 Liquid Glass Multi-Module Viewing Report (周 / 月 / 季 / 年 Charts, 24h Timeline, Genre Donut & AI Recommender)

import CoreText
import MarcoIOSCore
import UIKit

private func viewingDuration(_ milliseconds: Int) -> String {
    let minutes = milliseconds / 60_000
    if minutes == 0 { return milliseconds > 0 ? "不足 1 分钟" : "0 分钟" }
    if minutes < 60 { return "\(minutes) 分钟" }
    let rest = minutes % 60
    return "\(minutes / 60) 小时" + (rest == 0 ? "" : " \(rest) 分钟")
}

private func viewingDurationNumericAndUnit(_ milliseconds: Int) -> (formatted: String, numeric: Double, suffix: String) {
    let minutes = milliseconds / 60_000
    if minutes == 0 {
        return milliseconds > 0 ? ("<1", 0.5, "分钟") : ("0.0", 0, "小时")
    }
    if minutes < 60 {
        return ("\(minutes)", Double(minutes), "分钟")
    }
    let hours = Double(minutes) / 60.0
    return (String(format: "%.1f", hours), hours, "小时")
}

private func makeViewingDayID(from date: Date, calendar: Calendar) -> Int {
    let comps = calendar.dateComponents([.year, .month, .day], from: date)
    let y = comps.year ?? 2026
    let m = comps.month ?? 1
    let d = comps.day ?? 1
    return y * 10_000 + m * 100 + d
}

// MARK: - Snapshot Computed for Daily + Multi-Module Liquid Glass Dashboard

private struct ViewingDaySlot: Equatable, Sendable {
    let dayID: Int
    let dayNumberText: String
    let weekdayText: String
    let fullDateTitle: String
    let isToday: Bool
    let milliseconds: Int
    let movieCount: Int
    let episodeCount: Int
    let hourlyWeights: [Double] // 24 slots (00:00 .. 23:00), normalized 0...1
}

private struct ViewingDashboardSnapshot: Sendable {
    let weekSlots: [ViewingDaySlot]
    let selectedDayIndex: Int
    let recent28DayLevels: [Double] // 28 days normalized 0...1
    let recentHistoryTitles: [(title: String, episode: String, progressText: String)]
}

// MARK: - Shared Frosted Pill Tag Helper

@MainActor
private func makeLiquidGlassBadgePill(text: String, isDark: Bool = true) -> UIView {
    let wrap = UIView()
    wrap.translatesAutoresizingMaskIntoConstraints = false
    wrap.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.09) : UIColor.black.withAlphaComponent(0.05)
    wrap.applyContinuousCorners(9)
    wrap.layer.borderWidth = 0.5
    wrap.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.10)).cgColor

    let lbl = UILabel()
    lbl.translatesAutoresizingMaskIntoConstraints = false
    lbl.text = text
    lbl.font = UIFont.systemFont(ofSize: 11, weight: .medium)
    lbl.textColor = isDark ? UIColor.white.withAlphaComponent(0.62) : UIColor.secondaryLabel
    wrap.addSubview(lbl)

    NSLayoutConstraint.activate([
        lbl.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 3),
        lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -3),
        lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 8),
        lbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
    ])
    return wrap
}

// MARK: - 1. 24-Hour Dot / Micro-Capsule Timeline View (00:00 — 12:00 — 24:00)

@MainActor
private final class ViewingHourlyDotTimelineView: UIView {
    private var dotLayers: [CALayer] = []
    private var weights: [Double] = Array(repeating: 0, count: 24)
    private let label00 = UILabel()
    private let label12 = UILabel()
    private let label24 = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false

        for _ in 0..<24 {
            let dot = CALayer()
            layer.addSublayer(dot)
            dotLayers.append(dot)
        }

        for (lbl, txt, align) in [
            (label00, "00:00", NSTextAlignment.left),
            (label12, "12:00", NSTextAlignment.center),
            (label24, "24:00", NSTextAlignment.right),
        ] {
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.text = txt
            lbl.textAlignment = align
            lbl.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            addSubview(lbl)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),

            label00.leadingAnchor.constraint(equalTo: leadingAnchor),
            label00.bottomAnchor.constraint(equalTo: bottomAnchor),

            label12.centerXAnchor.constraint(equalTo: centerXAnchor),
            label12.bottomAnchor.constraint(equalTo: bottomAnchor),

            label24.trailingAnchor.constraint(equalTo: trailingAnchor),
            label24.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(weights: [Double]) {
        if weights.count == 24 {
            self.weights = weights
        } else {
            self.weights = Array(repeating: 0, count: 24)
        }
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshColors()
            setNeedsLayout()
        }
    }

    private func refreshColors() {
        let isDark = traitCollection.userInterfaceStyle != .light
        let ink = isDark ? UIColor.white.withAlphaComponent(0.42) : UIColor.secondaryLabel
        label00.textColor = ink
        label12.textColor = ink
        label24.textColor = ink
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 24, dotLayers.count == 24 else { return }
        let isDark = traitCollection.userInterfaceStyle != .light
        let step = bounds.width / 24.0
        let dotW: CGFloat = min(5.0, max(3.6, step * 0.48))
        let baseCenterY: CGFloat = 15.0
        let activeColor = UIColor(red: 0.85, green: 0.54, blue: 0.78, alpha: 1.0)
        let idleColor = isDark
            ? UIColor.white.withAlphaComponent(0.22)
            : UIColor.black.withAlphaComponent(0.16)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, dot) in dotLayers.enumerated() {
            let w = min(max(weights[idx], 0), 1)
            let h: CGFloat = w > 0.02 ? (dotW + CGFloat(w) * 14.0) : dotW
            let midX = (CGFloat(idx) + 0.5) * step
            dot.frame = CGRect(x: midX - dotW * 0.5, y: baseCenterY + dotW * 0.5 - h, width: dotW, height: h)
            dot.cornerRadius = dotW * 0.5
            dot.backgroundColor = (w > 0.02 ? activeColor.withAlphaComponent(0.55 + 0.45 * CGFloat(w)) : idleColor).cgColor
        }
        CATransaction.commit()
    }
}

// MARK: - 2. Interactive Cubic-Bézier Bar Chart (7 Days / 28–31 Days / 3 Months / 12 Months)

@MainActor
private final class ViewingPeriodBarChart: UIControl {
    private var values: [Int] = []
    private var labels: [String] = []
    private var periodKey: ViewingPeriodKey = .year(2026)
    private let accent = UIColor(red: 0.86, green: 0.56, blue: 0.80, alpha: 1.0)
    private let gridLayer = CAShapeLayer()
    private var barLayers: [CAShapeLayer] = []
    private var labelLayers: [CATextLayer] = []
    private(set) var selection: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "观影时长分布"

        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.75
        gridLayer.lineDashPattern = [3, 4]
        layer.addSublayer(gridLayer)

        let chartHeight = heightAnchor.constraint(equalToConstant: 146)
        chartHeight.priority = UILayoutPriority(999)
        chartHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var summary: String {
        guard values.indices.contains(selection) else { return "" }
        let bucketTitle = periodKey.bucketSummaryLabel(at: selection)
        return "\(bucketTitle)  ·  \(viewingDuration(values[selection]))"
    }

    func configure(report: ViewingPeriodReport, animated: Bool) {
        let countChanged = values.count != report.buckets.count
        values = report.buckets
        labels = report.bucketLabels
        periodKey = report.key
        let peakIdx = values.firstIndex(of: values.max() ?? 0) ?? 0
        selection = min(max(0, peakIdx), max(0, values.count - 1))
        accessibilityValue = summary
        if countChanged {
            rebuildSublayers()
        }
        setNeedsLayout()
        layoutIfNeeded()
        updateBarPaths(animated: animated && !countChanged)
    }

    private func rebuildSublayers() {
        for l in barLayers { l.removeFromSuperlayer() }
        for t in labelLayers { t.removeFromSuperlayer() }
        barLayers.removeAll()
        labelLayers.removeAll()

        let scale = UIScreen.main.scale
        let uiFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let ctFont = CTFontCreateWithFontDescriptor(uiFont.fontDescriptor as CTFontDescriptor, 10, nil)
        for _ in values.indices {
            let bar = CAShapeLayer()
            layer.addSublayer(bar)
            barLayers.append(bar)

            let txt = CATextLayer()
            txt.contentsScale = max(scale, 2.0)
            txt.alignmentMode = .center
            txt.font = ctFont
            txt.fontSize = 10
            layer.addSublayer(txt)
            labelLayers.append(txt)
        }
    }

    private func select(_ index: Int) {
        guard !values.isEmpty else { return }
        let next = max(0, min(values.count - 1, index))
        guard next != selection else { return }
        selection = next
        MarcoHaptics.selection()
        accessibilityValue = summary
        updateBarPaths(animated: false)
        sendActions(for: .valueChanged)
    }

    override func accessibilityIncrement() { select(selection + 1) }
    override func accessibilityDecrement() { select(selection - 1) }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard !values.isEmpty else { return false }
        let x = touch.location(in: self).x
        select(Int(x * CGFloat(values.count) / max(1, bounds.width)))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        beginTracking(touch, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if barLayers.count != values.count {
            rebuildSublayers()
        }
        updateBarPaths(animated: false)
    }

    private func updateBarPaths(animated: Bool) {
        guard bounds.width > 8, bounds.height > 32, !values.isEmpty, barLayers.count == values.count else { return }
        let isDark = traitCollection.userInterfaceStyle != .light
        let count = values.count
        let step = bounds.width / CGFloat(count)
        let barW: CGFloat = count > 16 ? max(5.0, min(9.5, step * 0.62)) : min(24.0, step * 0.54)
        let peak = CGFloat(max(1, values.max() ?? 0))
        let maxBarH = bounds.height - 30
        let baselineY = bounds.height - 22
        let labelStride = count > 16 ? 5 : 1

        let gridPath = UIBezierPath()
        for frac in [CGFloat(0.25), 0.62, 1.0] {
            let y = baselineY - maxBarH * frac
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        gridLayer.frame = bounds
        gridLayer.strokeColor = (isDark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.08)).cgColor
        gridLayer.path = gridPath.cgPath

        for (index, duration) in values.enumerated() {
            let mid = (CGFloat(index) + 0.5) * step
            let h = max(4.0, CGFloat(duration) / peak * maxBarH)
            let barRect = CGRect(x: mid - barW / 2, y: baselineY - h, width: barW, height: h)
            let newPath = UIBezierPath(roundedRect: barRect, cornerRadius: min(6, barW / 2)).cgPath
            let selected = (index == selection)
            let idleActive = isDark ? UIColor.white.withAlphaComponent(0.52) : UIColor.label.withAlphaComponent(0.45)
            let idleZero = isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.10)
            let fill = selected ? accent : (duration > 0 ? idleActive : idleZero)

            let barLayer = barLayers[index]
            if animated, !UIAccessibility.isReduceMotionEnabled, let oldPath = barLayer.path {
                let anim = CABasicAnimation(keyPath: "path")
                anim.fromValue = oldPath
                anim.toValue = newPath
                anim.duration = 0.30
                anim.timingFunction = MarcoMotion.snappyTimingFunction
                barLayer.add(anim, forKey: "barPath")
            }
            barLayer.path = newPath
            barLayer.fillColor = fill.cgColor

            let txt = labelLayers[index]
            let showLabel = selected || (index % labelStride == 0) || (index == count - 1 && count <= 14)
            txt.isHidden = !showLabel
            if showLabel, labels.indices.contains(index) {
                txt.string = labels[index]
                let labelInk = selected
                    ? accent
                    : (isDark ? UIColor.white.withAlphaComponent(0.56) : UIColor.secondaryLabel)
                txt.foregroundColor = labelInk.cgColor
                txt.frame = CGRect(x: mid - 18, y: bounds.height - 16, width: 36, height: 14)
            }
        }
    }
}

// MARK: - 3. Multi-Segment Liquid Glass Genre Donut Chart View

@MainActor
private final class ViewingGenreDonutChartView: UIView {
    static let palette: [UIColor] = [
        UIColor(red: 0.88, green: 0.52, blue: 0.76, alpha: 1.0), // Rose Plum
        UIColor(red: 0.62, green: 0.54, blue: 0.96, alpha: 1.0), // Lavender
        UIColor(red: 0.44, green: 0.76, blue: 0.98, alpha: 1.0), // Sky Glass
        UIColor(red: 0.45, green: 0.88, blue: 0.76, alpha: 1.0), // Mint Glass
        UIColor(red: 0.96, green: 0.74, blue: 0.46, alpha: 1.0), // Warm Amber
    ]

    private let trackLayer = CAShapeLayer()
    private var segmentLayers: [CAShapeLayer] = []
    private let centerTitleLabel = UILabel()
    private let centerSubLabel = UILabel()
    private var fractions: [CGFloat] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false

        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.lineWidth = 14
        layer.addSublayer(trackLayer)

        centerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        centerTitleLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .bold)
        centerTitleLabel.textAlignment = .center
        centerTitleLabel.adjustsFontSizeToFitWidth = true
        centerTitleLabel.minimumScaleFactor = 0.75
        addSubview(centerTitleLabel)

        centerSubLabel.translatesAutoresizingMaskIntoConstraints = false
        centerSubLabel.font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        centerSubLabel.textAlignment = .center
        addSubview(centerSubLabel)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 116),
            heightAnchor.constraint(equalToConstant: 116),

            centerTitleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerTitleLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -6),
            centerTitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 74),

            centerSubLabel.topAnchor.constraint(equalTo: centerTitleLabel.bottomAnchor, constant: 1),
            centerSubLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(ranks: [ViewingYear.Rank]) {
        let top = Array(ranks.prefix(Self.palette.count))
        let totalWeight = top.reduce(0.0) { $0 + Double(max($1.milliseconds, $1.works * 60_000, 1)) }
        if totalWeight > 0 {
            fractions = top.map { CGFloat(Double(max($0.milliseconds, $0.works * 60_000, 1)) / totalWeight) }
        } else {
            fractions = []
        }

        let isDark = traitCollection.userInterfaceStyle != .light
        centerTitleLabel.text = top.first?.name ?? "类型"
        centerTitleLabel.textColor = isDark ? .white : .label
        centerSubLabel.text = "共 \(ranks.count) 类"
        centerSubLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.54) : .secondaryLabel

        for s in segmentLayers { s.removeFromSuperlayer() }
        segmentLayers.removeAll()
        for idx in fractions.indices {
            let seg = CAShapeLayer()
            seg.fillColor = UIColor.clear.cgColor
            seg.lineWidth = 14
            seg.lineCap = .butt
            seg.strokeColor = Self.palette[idx % Self.palette.count].cgColor
            layer.addSublayer(seg)
            segmentLayers.append(seg)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 20, bounds.height > 20 else { return }
        let isDark = traitCollection.userInterfaceStyle != .light
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) * 0.5 - 9
        let circlePath = UIBezierPath(
            arcCenter: center,
            radius: radius,
            startAngle: -.pi * 0.5,
            endAngle: .pi * 1.5,
            clockwise: true
        ).cgPath

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = bounds
        trackLayer.path = circlePath
        trackLayer.strokeColor = (isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.06)).cgColor

        let gap: CGFloat = fractions.count > 1 ? 0.012 : 0.0
        var cursor: CGFloat = 0.0
        for (idx, frac) in fractions.enumerated() where idx < segmentLayers.count {
            let seg = segmentLayers[idx]
            seg.frame = bounds
            seg.path = circlePath
            seg.strokeStart = min(1.0, cursor + gap * 0.5)
            seg.strokeEnd = max(seg.strokeStart + 0.01, min(1.0, cursor + frac - gap * 0.5))
            cursor += frac
        }
        CATransaction.commit()
    }
}

// MARK: - Section 0 Cell: Period Capsule + 7-Day Week Strip + 2-Page Daily/Period Liquid Glass Card

@MainActor
private final class ViewingReportOverviewModuleCell: UITableViewCell {
    static let reuseIdentifier = "ViewingReportOverviewModuleCell"

    private let periodBar = MarcoGlassSegmentedBar(
        titles: ViewingReportGranularity.allCases.map(\.shortTitle),
        trackStyle: .rounded
    )
    private let weekStripStack = UIStackView()
    private var dayButtons: [UIControl] = []
    private var dayGlassCapsules: [UIView] = []
    private var dayNumberLabels: [UILabel] = []
    private var dayWeekdayLabels: [UILabel] = []

    private let overviewGlassCard = MarcoLiquidGlassCardView(cornerRadius: 24)
    private let dailyPageContainer = UIView()
    private let periodPageContainer = UIView()
    private let pageDotsStack = UIStackView()
    private var pageDotViews: [UIView] = []
    private var currentPage: Int = 0

    // Page 0: Daily 24-Hour Card (photo-2.jpg exact style)
    private let dayLeadTitleLabel = UILabel()
    private let dayDateRightLabel = UILabel()
    private let dayHoursValueLabel = UILabel()
    private let dayHoursUnitLabel = UILabel()
    private let dayMovieValueLabel = UILabel()
    private let dayMovieUnitLabel = UILabel()
    private let dayEpisodeValueLabel = UILabel()
    private let dayEpisodeUnitLabel = UILabel()
    private let hourlyTimelineView = ViewingHourlyDotTimelineView()

    // Page 1: Period Rolling KPI Summary
    private let periodTitleLabel = UILabel()
    private let durationNumberView = MarcoRollingNumberView(
        font: MarcoTypography.monospacedDigits(size: 32, weight: .bold, textStyle: .largeTitle),
        suffixFont: UIFont.systemFont(ofSize: 14, weight: .semibold),
        textColor: MarcoColors.primaryText,
        suffixColor: MarcoColors.secondaryText
    )
    private let periodMetaLabel = UILabel()
    private let copyButton = MarcoAsyncActionPillButton(
        title: "复制报告摘要",
        symbol: "doc.on.doc",
        accent: UIColor(red: 0.86, green: 0.56, blue: 0.80, alpha: 1.0)
    )

    var onSelectGranularity: ((ViewingReportGranularity) -> Void)?
    var onSelectDayIndex: ((Int) -> Void)?
    var onCopySummary: (() -> String)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        periodBar.addTarget(self, action: #selector(handlePeriodChanged), for: .valueChanged)

        // 7-Day Week Calendar Strip (Sun..Sat)
        weekStripStack.axis = .horizontal
        weekStripStack.distribution = .fillEqually
        weekStripStack.spacing = 4
        for idx in 0..<7 {
            let ctrl = UIControl()
            ctrl.tag = idx
            ctrl.accessibilityIdentifier = "marco.viewing.calendar_day.\(idx)"
            ctrl.translatesAutoresizingMaskIntoConstraints = false
            ctrl.heightAnchor.constraint(equalToConstant: 56).isActive = true
            ctrl.addTarget(self, action: #selector(handleDayButtonTapped(_:)), for: .touchUpInside)

            let highlight = UIView()
            highlight.translatesAutoresizingMaskIntoConstraints = false
            highlight.isUserInteractionEnabled = false
            highlight.applyContinuousCorners(14)
            highlight.layer.borderWidth = 0.75
            ctrl.addSubview(highlight)

            let numLbl = UILabel()
            numLbl.translatesAutoresizingMaskIntoConstraints = false
            numLbl.font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            numLbl.textAlignment = .center
            numLbl.isUserInteractionEnabled = false
            ctrl.addSubview(numLbl)

            let wkLbl = UILabel()
            wkLbl.translatesAutoresizingMaskIntoConstraints = false
            wkLbl.font = UIFont.systemFont(ofSize: 11.5, weight: .medium)
            wkLbl.textAlignment = .center
            wkLbl.isUserInteractionEnabled = false
            ctrl.addSubview(wkLbl)

            NSLayoutConstraint.activate([
                highlight.topAnchor.constraint(equalTo: ctrl.topAnchor, constant: 2),
                highlight.bottomAnchor.constraint(equalTo: ctrl.bottomAnchor, constant: -2),
                highlight.centerXAnchor.constraint(equalTo: ctrl.centerXAnchor),
                highlight.widthAnchor.constraint(equalToConstant: 42),

                numLbl.topAnchor.constraint(equalTo: ctrl.topAnchor, constant: 9),
                numLbl.centerXAnchor.constraint(equalTo: ctrl.centerXAnchor),

                wkLbl.topAnchor.constraint(equalTo: numLbl.bottomAnchor, constant: 3),
                wkLbl.centerXAnchor.constraint(equalTo: ctrl.centerXAnchor),
            ])

            weekStripStack.addArrangedSubview(ctrl)
            dayButtons.append(ctrl)
            dayGlassCapsules.append(highlight)
            dayNumberLabels.append(numLbl)
            dayWeekdayLabels.append(wkLbl)
        }

        // Overview Liquid Glass Card (Swipeable / Tappable 2-Page Card)
        overviewGlassCard.translatesAutoresizingMaskIntoConstraints = false
        let cardTap = UITapGestureRecognizer(target: self, action: #selector(handleOverviewPageToggle))
        overviewGlassCard.addGestureRecognizer(cardTap)
        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        overviewGlassCard.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        overviewGlassCard.addGestureRecognizer(swipeRight)

        buildDailyPage()
        buildPeriodPage()

        overviewGlassCard.contentView.addSubview(dailyPageContainer)
        overviewGlassCard.contentView.addSubview(periodPageContainer)
        dailyPageContainer.translatesAutoresizingMaskIntoConstraints = false
        periodPageContainer.translatesAutoresizingMaskIntoConstraints = false
        periodPageContainer.isHidden = true

        NSLayoutConstraint.activate([
            dailyPageContainer.topAnchor.constraint(equalTo: overviewGlassCard.contentView.topAnchor, constant: 18),
            dailyPageContainer.leadingAnchor.constraint(equalTo: overviewGlassCard.contentView.leadingAnchor, constant: 20),
            dailyPageContainer.trailingAnchor.constraint(equalTo: overviewGlassCard.contentView.trailingAnchor, constant: -20),
            dailyPageContainer.bottomAnchor.constraint(equalTo: overviewGlassCard.contentView.bottomAnchor, constant: -18),

            periodPageContainer.topAnchor.constraint(equalTo: overviewGlassCard.contentView.topAnchor, constant: 18),
            periodPageContainer.leadingAnchor.constraint(equalTo: overviewGlassCard.contentView.leadingAnchor, constant: 20),
            periodPageContainer.trailingAnchor.constraint(equalTo: overviewGlassCard.contentView.trailingAnchor, constant: -20),
            periodPageContainer.bottomAnchor.constraint(equalTo: overviewGlassCard.contentView.bottomAnchor, constant: -18),
        ])

        // 2 Page Indicator Dots (`• •`)
        pageDotsStack.axis = .horizontal
        pageDotsStack.spacing = 7
        pageDotsStack.alignment = .center
        for idx in 0..<2 {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.applyContinuousCorners(3.25)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6.5),
                dot.heightAnchor.constraint(equalToConstant: 6.5),
            ])
            pageDotsStack.addArrangedSubview(dot)
            pageDotViews.append(dot)
            _ = idx
        }
        let dotsRow = UIView()
        pageDotsStack.translatesAutoresizingMaskIntoConstraints = false
        dotsRow.addSubview(pageDotsStack)
        NSLayoutConstraint.activate([
            dotsRow.heightAnchor.constraint(equalToConstant: 12),
            pageDotsStack.centerXAnchor.constraint(equalTo: dotsRow.centerXAnchor),
            pageDotsStack.centerYAnchor.constraint(equalTo: dotsRow.centerYAnchor),
        ])

        let root = UIStackView(arrangedSubviews: [
            periodBar,
            weekStripStack,
            overviewGlassCard,
            dotsRow,
        ])
        root.translatesAutoresizingMaskIntoConstraints = false
        root.axis = .vertical
        root.spacing = 14
        root.setCustomSpacing(10, after: overviewGlassCard)
        contentView.addSubview(root)

        let bottom = root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bottom,
        ])
        updatePageDots()
    }

    private func buildDailyPage() {
        dayLeadTitleLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        dayDateRightLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        dayDateRightLabel.textAlignment = .right

        let topRow = UIStackView(arrangedSubviews: [dayLeadTitleLabel, UIView(), dayDateRightLabel])
        topRow.axis = .horizontal
        topRow.alignment = .center

        func makeMetricRow(valLabel: UILabel, valSize: CGFloat, unitLabel: UILabel, unitText: String) -> UIStackView {
            valLabel.font = UIFont.monospacedDigitSystemFont(ofSize: valSize, weight: .bold)
            unitLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
            unitLabel.text = unitText
            let row = UIStackView(arrangedSubviews: [valLabel, unitLabel, UIView()])
            row.axis = .horizontal
            row.spacing = 5
            row.alignment = .lastBaseline
            return row
        }

        let leftMetrics = UIStackView(arrangedSubviews: [
            makeMetricRow(valLabel: dayHoursValueLabel, valSize: 28, unitLabel: dayHoursUnitLabel, unitText: "小时"),
            makeMetricRow(valLabel: dayMovieValueLabel, valSize: 24, unitLabel: dayMovieUnitLabel, unitText: "部电影"),
            makeMetricRow(valLabel: dayEpisodeValueLabel, valSize: 24, unitLabel: dayEpisodeUnitLabel, unitText: "集剧"),
        ])
        leftMetrics.axis = .vertical
        leftMetrics.spacing = 6
        leftMetrics.setContentHuggingPriority(.required, for: .horizontal)
        leftMetrics.setContentCompressionResistancePriority(.required, for: .horizontal)

        let bottomRow = UIStackView(arrangedSubviews: [leftMetrics, hourlyTimelineView])
        bottomRow.axis = .horizontal
        bottomRow.spacing = 18
        bottomRow.alignment = .bottom

        let vStack = UIStackView(arrangedSubviews: [topRow, bottomRow])
        vStack.translatesAutoresizingMaskIntoConstraints = false
        vStack.axis = .vertical
        vStack.spacing = 20
        dailyPageContainer.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: dailyPageContainer.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: dailyPageContainer.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: dailyPageContainer.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: dailyPageContainer.bottomAnchor),
        ])
    }

    private func buildPeriodPage() {
        periodTitleLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        periodMetaLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
        periodMetaLabel.numberOfLines = 2

        copyButton.onTap = { [weak self] in
            guard let self = self, let text = self.onCopySummary?(), !text.isEmpty else { return }
            UIPasteboard.general.string = text
            self.copyButton.flashCompleted(title: "已复制", symbol: "checkmark.circle.fill")
        }

        let midRow = UIStackView(arrangedSubviews: [durationNumberView, UIView(), copyButton])
        midRow.axis = .horizontal
        midRow.alignment = .center
        midRow.spacing = 10

        let vStack = UIStackView(arrangedSubviews: [periodTitleLabel, midRow, periodMetaLabel])
        vStack.translatesAutoresizingMaskIntoConstraints = false
        vStack.axis = .vertical
        vStack.spacing = 14
        periodPageContainer.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: periodPageContainer.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: periodPageContainer.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: periodPageContainer.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: periodPageContainer.bottomAnchor),
        ])
    }

    func configure(report: ViewingPeriodReport, dashboard: ViewingDashboardSnapshot, animated: Bool) {
        let isDark = traitCollection.userInterfaceStyle != .light
        let primaryInk: UIColor = isDark ? .white : .label
        let mutedInk: UIColor = isDark ? UIColor.white.withAlphaComponent(0.50) : .secondaryLabel
        let roseAccent = MarcoColors.accentTint

        periodBar.setSelectedIndex(report.granularity.rawValue, animated: animated)

        for idx in 0..<min(7, dashboard.weekSlots.count) {
            let slot = dashboard.weekSlots[idx]
            let selected = (idx == dashboard.selectedDayIndex)
            dayNumberLabels[idx].text = slot.dayNumberText
            dayWeekdayLabels[idx].text = slot.weekdayText
            dayNumberLabels[idx].textColor = selected ? primaryInk : primaryInk.withAlphaComponent(0.84)
            dayWeekdayLabels[idx].textColor = selected ? roseAccent : mutedInk

            let pill = dayGlassCapsules[idx]
            if selected {
                pill.backgroundColor = isDark
                    ? UIColor.white.withAlphaComponent(0.11)
                    : UIColor.black.withAlphaComponent(0.06)
                pill.layer.borderColor = (isDark
                    ? UIColor.white.withAlphaComponent(0.22)
                    : UIColor.black.withAlphaComponent(0.12)).cgColor
            } else {
                pill.backgroundColor = .clear
                pill.layer.borderColor = UIColor.clear.cgColor
            }
        }

        if dashboard.weekSlots.indices.contains(dashboard.selectedDayIndex) {
            let slot = dashboard.weekSlots[dashboard.selectedDayIndex]
            dayLeadTitleLabel.text = slot.isToday ? "今天" : slot.weekdayText
            dayDateRightLabel.text = slot.fullDateTitle
            let hours = Double(slot.milliseconds) / 3_600_000.0
            dayHoursValueLabel.text = String(format: "%.1f", hours)
            dayMovieValueLabel.text = "\(slot.movieCount)"
            dayEpisodeValueLabel.text = "\(slot.episodeCount)"
            hourlyTimelineView.configure(weights: slot.hourlyWeights)
        }

        for lbl in [dayLeadTitleLabel, dayHoursValueLabel, dayMovieValueLabel, dayEpisodeValueLabel] {
            lbl.textColor = primaryInk
        }
        for lbl in [dayDateRightLabel, dayHoursUnitLabel, dayMovieUnitLabel, dayEpisodeUnitLabel] {
            lbl.textColor = mutedInk
        }

        periodTitleLabel.text = "\(report.periodLabel)  ·  \(report.bucketUnitHint)"
        periodTitleLabel.textColor = mutedInk
        let dur = viewingDurationNumericAndUnit(report.total)
        durationNumberView.setValue(dur.formatted, numericValue: dur.numeric, suffix: dur.suffix, animated: animated)
        periodMetaLabel.text = "累计观看 \(report.workCount) 部作品  ·  活跃观影 \(report.activeDays) 天（轻点卡片切换单日 / 周期视图）"
        periodMetaLabel.textColor = mutedInk
        updatePageDots()
    }

    private func setPage(_ next: Int, animated: Bool) {
        let clamped = min(max(0, next), 1)
        guard clamped != currentPage else { return }
        currentPage = clamped
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(
                with: overviewGlassCard,
                duration: 0.22,
                options: [.transitionCrossDissolve, .allowUserInteraction]
            ) {
                self.dailyPageContainer.isHidden = (clamped != 0)
                self.periodPageContainer.isHidden = (clamped != 1)
            }
        } else {
            dailyPageContainer.isHidden = (clamped != 0)
            periodPageContainer.isHidden = (clamped != 1)
        }
        updatePageDots()
    }

    private func updatePageDots() {
        let isDark = traitCollection.userInterfaceStyle != .light
        for (idx, dot) in pageDotViews.enumerated() {
            let active = (idx == currentPage)
            dot.backgroundColor = active
                ? (isDark ? UIColor.white.withAlphaComponent(0.92) : UIColor.label)
                : (isDark ? UIColor.white.withAlphaComponent(0.24) : UIColor.black.withAlphaComponent(0.18))
        }
    }

    @objc private func handleOverviewPageToggle() {
        MarcoHaptics.selection()
        setPage(currentPage == 0 ? 1 : 0, animated: true)
    }

    @objc private func handleSwipeLeft() { setPage(1, animated: true) }
    @objc private func handleSwipeRight() { setPage(0, animated: true) }

    @objc private func handlePeriodChanged() {
        guard let next = ViewingReportGranularity(rawValue: periodBar.selectedIndex) else { return }
        onSelectGranularity?(next)
    }

    @objc private func handleDayButtonTapped(_ sender: UIControl) {
        MarcoHaptics.selection()
        setPage(0, animated: false)
        onSelectDayIndex?(sender.tag)
    }
}

// MARK: - Section 1 Cell: Period Trend Bar Chart Liquid Glass Card (photo-3.jpg Upper Card)

@MainActor
private final class ViewingReportTrendBarCardCell: UITableViewCell {
    static let reuseIdentifier = "ViewingReportTrendBarCardCell"

    private let glassCard = MarcoLiquidGlassCardView(cornerRadius: 24)
    private let titleLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let rightPeriodLabel = UILabel()
    private let chartView = ViewingPeriodBarChart()
    private let chartSummaryLabel = UILabel()

    private let emptyWrap = UIView()
    private let emptyIconView = UIImageView()
    private let emptyLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        glassCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(glassCard)

        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)

        badgeContainer.applyContinuousCorners(9)
        badgeContainer.layer.borderWidth = 0.5
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = UIFont.systemFont(ofSize: 11, weight: .medium)
        badgeContainer.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
        ])

        rightPeriodLabel.font = UIFont.systemFont(ofSize: 14.5, weight: .medium)
        rightPeriodLabel.textAlignment = .right

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, badgeContainer, UIView(), rightPeriodLabel])
        headerRow.axis = .horizontal
        headerRow.spacing = 8
        headerRow.alignment = .center

        chartView.addTarget(self, action: #selector(handleChartScrub), for: .valueChanged)
        chartSummaryLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .medium)

        emptyWrap.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.contentMode = .scaleAspectFit
        emptyIconView.image = MarcoSymbols.image("chart.bar.xaxis", pointSize: 28, weight: .regular)?
            .withRenderingMode(.alwaysTemplate)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .regular)
        emptyLabel.textAlignment = .center
        emptyWrap.addSubview(emptyIconView)
        emptyWrap.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyWrap.heightAnchor.constraint(equalToConstant: 156),
            emptyIconView.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
            emptyIconView.centerYAnchor.constraint(equalTo: emptyWrap.centerYAnchor, constant: -14),
            emptyLabel.topAnchor.constraint(equalTo: emptyIconView.bottomAnchor, constant: 10),
            emptyLabel.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
        ])

        let stack = UIStackView(arrangedSubviews: [headerRow, chartView, chartSummaryLabel, emptyWrap])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(8, after: chartView)
        glassCard.contentView.addSubview(stack)

        let bottom = glassCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            glassCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            glassCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            glassCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bottom,

            stack.topAnchor.constraint(equalTo: glassCard.contentView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: glassCard.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: glassCard.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: glassCard.contentView.bottomAnchor, constant: -18),
        ])
    }

    func configure(report: ViewingPeriodReport, animated: Bool) {
        let isDark = traitCollection.userInterfaceStyle != .light
        let primaryInk: UIColor = isDark ? .white : .label
        let mutedInk: UIColor = isDark ? UIColor.white.withAlphaComponent(0.46) : .secondaryLabel

        switch report.granularity {
        case .week:
            titleLabel.text = "本周观看"
            badgeLabel.text = "近 7 天"
            emptyLabel.text = "本周暂无观看记录"
        case .month:
            titleLabel.text = "本月观看"
            badgeLabel.text = "按日分布"
            emptyLabel.text = "本月暂无观看记录"
        case .quarter:
            titleLabel.text = "本季观看"
            badgeLabel.text = "季度分布"
            emptyLabel.text = "本季暂无观看记录"
        case .year:
            titleLabel.text = "年度观看"
            badgeLabel.text = "12 个月"
            emptyLabel.text = "本年暂无观看记录"
        }

        rightPeriodLabel.text = report.menuTitle
        titleLabel.textColor = primaryInk
        rightPeriodLabel.textColor = primaryInk.withAlphaComponent(0.88)
        badgeContainer.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.05)
        badgeContainer.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08)).cgColor
        badgeLabel.textColor = mutedInk
        emptyIconView.tintColor = isDark ? UIColor.white.withAlphaComponent(0.28) : UIColor.tertiaryLabel
        emptyLabel.textColor = mutedInk
        chartSummaryLabel.textColor = MarcoColors.accentTint

        let hasData = report.total > 0
        chartView.isHidden = !hasData
        chartSummaryLabel.isHidden = !hasData
        emptyWrap.isHidden = hasData
        if hasData {
            chartView.configure(report: report, animated: animated)
            chartSummaryLabel.text = chartView.summary
        }
    }

    @objc private func handleChartScrub() {
        chartSummaryLabel.text = chartView.summary
    }
}

// MARK: - Section 2 Cell: Genre Distribution Donut Chart Liquid Glass Card (photo-3.jpg Lower Card)

@MainActor
private final class ViewingReportGenreDonutCardCell: UITableViewCell {
    static let reuseIdentifier = "ViewingReportGenreDonutCardCell"

    private let glassCard = MarcoLiquidGlassCardView(cornerRadius: 24)
    private let titleLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let contentRow = UIStackView()
    private let donutView = ViewingGenreDonutChartView()
    private let legendStack = UIStackView()

    private let emptyWrap = UIView()
    private let emptyIconView = UIImageView()
    private let emptyLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        glassCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(glassCard)

        titleLabel.text = "类型分布"
        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)

        badgeContainer.applyContinuousCorners(9)
        badgeContainer.layer.borderWidth = 0.5
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = UIFont.systemFont(ofSize: 11, weight: .medium)
        badgeLabel.text = "偏好占比"
        badgeContainer.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
        ])

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, badgeContainer, UIView()])
        headerRow.axis = .horizontal
        headerRow.spacing = 8
        headerRow.alignment = .center

        legendStack.axis = .vertical
        legendStack.spacing = 8

        contentRow.axis = .horizontal
        contentRow.spacing = 20
        contentRow.alignment = .center
        contentRow.addArrangedSubview(donutView)
        contentRow.addArrangedSubview(legendStack)

        emptyWrap.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.contentMode = .scaleAspectFit
        emptyIconView.image = UIImage(
            systemName: "chart.pie",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)
        )
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.text = "暂无观看类型数据"
        emptyLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .regular)
        emptyLabel.textAlignment = .center
        emptyWrap.addSubview(emptyIconView)
        emptyWrap.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyWrap.heightAnchor.constraint(equalToConstant: 124),
            emptyIconView.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
            emptyIconView.centerYAnchor.constraint(equalTo: emptyWrap.centerYAnchor, constant: -14),
            emptyLabel.topAnchor.constraint(equalTo: emptyIconView.bottomAnchor, constant: 10),
            emptyLabel.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
        ])

        let stack = UIStackView(arrangedSubviews: [headerRow, contentRow, emptyWrap])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        glassCard.contentView.addSubview(stack)

        let bottom = glassCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            glassCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            glassCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            glassCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bottom,

            stack.topAnchor.constraint(equalTo: glassCard.contentView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: glassCard.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: glassCard.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: glassCard.contentView.bottomAnchor, constant: -18),
        ])
    }

    func configure(genres: [ViewingYear.Rank]) {
        let isDark = traitCollection.userInterfaceStyle != .light
        let primaryInk: UIColor = isDark ? .white : .label
        let mutedInk: UIColor = isDark ? UIColor.white.withAlphaComponent(0.46) : .secondaryLabel

        titleLabel.textColor = primaryInk
        badgeContainer.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.05)
        badgeContainer.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08)).cgColor
        badgeLabel.textColor = mutedInk
        emptyIconView.tintColor = isDark ? UIColor.white.withAlphaComponent(0.28) : UIColor.tertiaryLabel
        emptyLabel.textColor = mutedInk

        for v in legendStack.arrangedSubviews {
            legendStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let hasGenres = !genres.isEmpty
        contentRow.isHidden = !hasGenres
        emptyWrap.isHidden = hasGenres
        guard hasGenres else { return }

        donutView.configure(ranks: genres)
        let top = Array(genres.prefix(ViewingGenreDonutChartView.palette.count))
        let totalW = max(1.0, top.reduce(0.0) { $0 + Double(max($1.milliseconds, $1.works * 60_000, 1)) })

        for (idx, rank) in top.enumerated() {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.alignment = .center

            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = ViewingGenreDonutChartView.palette[idx % ViewingGenreDonutChartView.palette.count]
            dot.applyContinuousCorners(4.5)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 9),
                dot.heightAnchor.constraint(equalToConstant: 9),
            ])

            let nameLbl = UILabel()
            nameLbl.text = rank.name
            nameLbl.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
            nameLbl.textColor = primaryInk.withAlphaComponent(0.92)
            nameLbl.lineBreakMode = .byTruncatingTail

            let weight = Double(max(rank.milliseconds, rank.works * 60_000, 1))
            let pct = max(1, Int((weight / totalW * 100.0).rounded()))
            let pctLbl = UILabel()
            pctLbl.text = "\(pct)% · \(rank.works)部"
            pctLbl.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            pctLbl.textColor = mutedInk
            pctLbl.setContentHuggingPriority(.required, for: .horizontal)

            row.addArrangedSubview(dot)
            row.addArrangedSubview(nameLbl)
            row.addArrangedSubview(UIView())
            row.addArrangedSubview(pctLbl)
            legendStack.addArrangedSubview(row)
        }
    }
}

// MARK: - Section 3 Cell: History Activity Matrix & Creator Footprint Card (photo-2.jpg Lower Card)

@MainActor
private final class ViewingReportHistoryFootprintCell: UITableViewCell {
    static let reuseIdentifier = "ViewingReportHistoryFootprintCell"

    private let glassCard = MarcoLiquidGlassCardView(cornerRadius: 24)
    private let titleLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let rightCountLabel = UILabel()
    private let heatmapGridStack = UIStackView()
    private var heatmapDotViews: [UIView] = []
    private let itemsStack = UIStackView()
    private let creatorsLabel = UILabel()

    private let emptyWrap = UIView()
    private let emptyIconView = UIImageView()
    private let emptyLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        glassCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(glassCard)

        titleLabel.text = "历史观看"
        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)

        badgeContainer.applyContinuousCorners(9)
        badgeContainer.layer.borderWidth = 0.5
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = UIFont.systemFont(ofSize: 11, weight: .medium)
        badgeLabel.text = "近 28 天热力"
        badgeContainer.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
        ])

        rightCountLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        rightCountLabel.textAlignment = .right

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, badgeContainer, UIView(), rightCountLabel])
        headerRow.axis = .horizontal
        headerRow.spacing = 8
        headerRow.alignment = .center

        // 2x14 (28-day) Liquid Glass Activity Heatmap Matrix
        heatmapGridStack.axis = .vertical
        heatmapGridStack.spacing = 5
        for _ in 0..<2 {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 5
            row.distribution = .fillEqually
            for _ in 0..<14 {
                let cell = UIView()
                cell.translatesAutoresizingMaskIntoConstraints = false
                cell.applyContinuousCorners(4)
                cell.heightAnchor.constraint(equalToConstant: 12).isActive = true
                row.addArrangedSubview(cell)
                heatmapDotViews.append(cell)
            }
            heatmapGridStack.addArrangedSubview(row)
        }

        itemsStack.axis = .vertical
        itemsStack.spacing = 8

        creatorsLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .regular)
        creatorsLabel.numberOfLines = 2

        emptyWrap.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.contentMode = .scaleAspectFit
        emptyIconView.image = UIImage(
            systemName: "square.grid.3x3.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .regular)
        )
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.text = "暂无观看记录"
        emptyLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .regular)
        emptyLabel.textAlignment = .center
        emptyWrap.addSubview(emptyIconView)
        emptyWrap.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyWrap.heightAnchor.constraint(equalToConstant: 126),
            emptyIconView.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
            emptyIconView.centerYAnchor.constraint(equalTo: emptyWrap.centerYAnchor, constant: -14),
            emptyLabel.topAnchor.constraint(equalTo: emptyIconView.bottomAnchor, constant: 10),
            emptyLabel.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
        ])

        let stack = UIStackView(arrangedSubviews: [headerRow, heatmapGridStack, itemsStack, creatorsLabel, emptyWrap])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        glassCard.contentView.addSubview(stack)

        let bottom = glassCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            glassCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            glassCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            glassCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bottom,

            stack.topAnchor.constraint(equalTo: glassCard.contentView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: glassCard.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: glassCard.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: glassCard.contentView.bottomAnchor, constant: -18),
        ])
    }

    func configure(report: ViewingPeriodReport, dashboard: ViewingDashboardSnapshot) {
        let isDark = traitCollection.userInterfaceStyle != .light
        let primaryInk: UIColor = isDark ? .white : .label
        let mutedInk: UIColor = isDark ? UIColor.white.withAlphaComponent(0.46) : .secondaryLabel
        let accent = UIColor(red: 0.86, green: 0.52, blue: 0.76, alpha: 1.0)

        titleLabel.textColor = primaryInk
        badgeContainer.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.05)
        badgeContainer.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08)).cgColor
        badgeLabel.textColor = mutedInk
        emptyIconView.tintColor = isDark ? UIColor.white.withAlphaComponent(0.28) : UIColor.tertiaryLabel
        emptyLabel.textColor = mutedInk
        rightCountLabel.textColor = mutedInk
        creatorsLabel.textColor = mutedInk

        for v in itemsStack.arrangedSubviews {
            itemsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let hasAnyActivity = report.total > 0 || !dashboard.recentHistoryTitles.isEmpty
        rightCountLabel.text = hasAnyActivity ? "\(max(report.workCount, dashboard.recentHistoryTitles.count)) 部" : ""
        heatmapGridStack.isHidden = !hasAnyActivity
        itemsStack.isHidden = dashboard.recentHistoryTitles.isEmpty
        emptyWrap.isHidden = hasAnyActivity

        if hasAnyActivity {
            for (idx, dot) in heatmapDotViews.enumerated() {
                let lv = idx < dashboard.recent28DayLevels.count ? dashboard.recent28DayLevels[idx] : 0
                if lv > 0.02 {
                    dot.backgroundColor = accent.withAlphaComponent(CGFloat(0.32 + 0.68 * min(max(lv, 0), 1)))
                } else {
                    dot.backgroundColor = isDark
                        ? UIColor.white.withAlphaComponent(0.09)
                        : UIColor.black.withAlphaComponent(0.06)
                }
            }

            for entry in dashboard.recentHistoryTitles.prefix(3) {
                let row = UIView()
                row.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.06) : UIColor.black.withAlphaComponent(0.035)
                row.applyContinuousCorners(12)

                let tLbl = UILabel()
                tLbl.translatesAutoresizingMaskIntoConstraints = false
                tLbl.text = entry.title
                tLbl.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
                tLbl.textColor = primaryInk.withAlphaComponent(0.92)
                tLbl.lineBreakMode = .byTruncatingTail

                let pLbl = UILabel()
                pLbl.translatesAutoresizingMaskIntoConstraints = false
                pLbl.text = "\(entry.episode) · \(entry.progressText)"
                pLbl.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
                pLbl.textColor = mutedInk
                pLbl.setContentHuggingPriority(.required, for: .horizontal)

                row.addSubview(tLbl)
                row.addSubview(pLbl)
                NSLayoutConstraint.activate([
                    row.heightAnchor.constraint(equalToConstant: 36),
                    tLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
                    tLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                    tLbl.trailingAnchor.constraint(lessThanOrEqualTo: pLbl.leadingAnchor, constant: -8),
                    pLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
                    pLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                ])
                itemsStack.addArrangedSubview(row)
            }
        }

        let topCreators = (report.directors.prefix(2).map(\.name) + report.actors.prefix(3).map(\.name))
        if !topCreators.isEmpty {
            creatorsLabel.text = "常看影人：\(topCreators.joined(separator: "  ·  "))"
            creatorsLabel.isHidden = false
        } else {
            creatorsLabel.isHidden = true
        }
    }
}

// MARK: - Section 4 Cell: AI Taste Portrait & Genre Recommendation Liquid Glass Card

@MainActor
private final class ViewingReportAiGlassCardCell: UITableViewCell {
    static let reuseIdentifier = "ViewingReportAiGlassCardCell"

    private let glassCard = MarcoLiquidGlassCardView(cornerRadius: 24)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let actionButton = MarcoAsyncActionPillButton(
        title: "总结并荐片",
        symbol: "sparkles",
        accent: UIColor(red: 0.84, green: 0.52, blue: 0.82, alpha: 1.0)
    )
    private let genreChipsStack = UIStackView()
    private let summaryLabel = UILabel()
    private let picksStack = UIStackView()

    var onActionTapped: (() -> Void)?
    var onSelectPick: ((AiCuratedPick) -> Void)?
    private var currentPicks: [AiCuratedPick] = []

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        accessibilityIdentifier = "marco.viewing.ai_card"

        glassCard.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(glassCard)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.image = UIImage(
            systemName: "sparkles",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        )
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])

        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)
        titleLabel.text = "AI 观影画像与智能荐片"

        statusLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        statusLabel.numberOfLines = 1

        let titleCol = UIStackView(arrangedSubviews: [titleLabel, statusLabel])
        titleCol.axis = .vertical
        titleCol.spacing = 2
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [iconView, titleCol, actionButton])
        topRow.axis = .horizontal
        topRow.spacing = 10
        topRow.alignment = .center
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)

        genreChipsStack.axis = .horizontal
        genreChipsStack.spacing = 6
        genreChipsStack.alignment = .center
        genreChipsStack.isHidden = true

        summaryLabel.font = UIFont.systemFont(ofSize: 13.5, weight: .regular)
        summaryLabel.numberOfLines = 0

        picksStack.axis = .vertical
        picksStack.spacing = 8
        picksStack.isHidden = true

        actionButton.onTap = { [weak self] in
            self?.onActionTapped?()
        }

        let root = UIStackView(arrangedSubviews: [topRow, genreChipsStack, summaryLabel, picksStack])
        root.translatesAutoresizingMaskIntoConstraints = false
        root.axis = .vertical
        root.spacing = 12
        glassCard.contentView.addSubview(root)

        let bottom = glassCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            glassCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            glassCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            glassCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bottom,

            root.topAnchor.constraint(equalTo: glassCard.contentView.topAnchor, constant: 18),
            root.leadingAnchor.constraint(equalTo: glassCard.contentView.leadingAnchor, constant: 18),
            root.trailingAnchor.constraint(equalTo: glassCard.contentView.trailingAnchor, constant: -18),
            root.bottomAnchor.constraint(equalTo: glassCard.contentView.bottomAnchor, constant: -18),
        ])
    }

    func configure(
        isUnlocked: Bool,
        isConfigured: Bool,
        isAiEnabled: Bool,
        isLoading: Bool,
        insight: AiService.ViewingReportInsight?,
        errorText: String?
    ) {
        let isDark = traitCollection.userInterfaceStyle != .light
        let primaryInk: UIColor = isDark ? .white : .label
        let mutedInk: UIColor = isDark ? UIColor.white.withAlphaComponent(0.56) : .secondaryLabel
        let rosePurple = UIColor(red: 0.84, green: 0.52, blue: 0.82, alpha: 1.0)

        iconView.tintColor = primaryInk.withAlphaComponent(0.90)
        titleLabel.textColor = primaryInk
        statusLabel.textColor = mutedInk
        summaryLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.76) : .secondaryLabel

        for v in genreChipsStack.arrangedSubviews {
            genreChipsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for v in picksStack.arrangedSubviews {
            picksStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        currentPicks = []
        picksStack.isHidden = true

        if !isUnlocked || !isConfigured {
            statusLabel.text = !isUnlocked ? "解锁 AI 实验室并接入模型后可用" : "尚未填入 API Key 或 OAuth 授权"
            actionButton.updateIdleContent(title: "接入 AI 配置", symbol: "slider.horizontal.3", accent: rosePurple)
            genreChipsStack.isHidden = true
            summaryLabel.text = "接入 AI 模型配置后，可一键总结周 / 月 / 季 / 年观影报告、深度剖析最爱影视类型，并生成可直达播放的定制片单。"
            return
        }

        if !isAiEnabled {
            statusLabel.text = "AI 观影总开关当前已关闭"
            actionButton.updateIdleContent(title: "启用 AI 能力", symbol: "switch.2", accent: rosePurple)
            genreChipsStack.isHidden = true
            summaryLabel.text = "您已完成模型配置，开启「启用 AI 观影能力」开关后即可总结当前报告并智能荐片。"
            return
        }

        statusLabel.text = insight == nil ? "结合当前周期报告、观看记录与收藏深度分析" : "AI 已完成最爱类型画像与定制荐片"
        if isLoading {
            actionButton.setLoading(true, loadingTitle: "分析中…")
        } else {
            actionButton.updateIdleContent(
                title: insight == nil ? "总结并荐片" : "重新分析",
                symbol: "sparkles",
                accent: rosePurple
            )
        }

        if let errorText = errorText, !errorText.isEmpty {
            genreChipsStack.isHidden = true
            summaryLabel.text = "AI 分析未能完成：\(errorText)"
            return
        }

        if let insight = insight {
            if !insight.favoriteGenres.isEmpty {
                for genre in insight.favoriteGenres.prefix(4) {
                    genreChipsStack.addArrangedSubview(makeLiquidGlassBadgePill(text: "# \(genre)", isDark: isDark))
                }
                let spacer = UIView()
                spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
                genreChipsStack.addArrangedSubview(spacer)
                genreChipsStack.isHidden = false
            } else {
                genreChipsStack.isHidden = true
            }
            summaryLabel.text = "\(insight.reportSummary)\n\n类型偏好：\(insight.genreAnalysis)"

            currentPicks = insight.picks
            if !currentPicks.isEmpty {
                for (idx, pick) in currentPicks.enumerated() {
                    let btn = UIControl()
                    btn.tag = idx
                    btn.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.07) : UIColor.black.withAlphaComponent(0.04)
                    btn.applyContinuousCorners(14)
                    btn.addTarget(self, action: #selector(handlePickRowTapped(_:)), for: .touchUpInside)

                    let yearPart = pick.year.isEmpty ? "" : " (\(pick.year))"
                    let tagPart = pick.moodTag.isEmpty ? "" : " · \(pick.moodTag)"
                    let tLbl = UILabel()
                    tLbl.translatesAutoresizingMaskIntoConstraints = false
                    tLbl.text = "《\(pick.title)》\(yearPart)\(tagPart)"
                    tLbl.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
                    tLbl.textColor = primaryInk
                    tLbl.numberOfLines = 1
                    tLbl.isUserInteractionEnabled = false

                    let rLbl = UILabel()
                    rLbl.translatesAutoresizingMaskIntoConstraints = false
                    rLbl.text = pick.reason.isEmpty ? "契合你的最爱类型偏好，轻点立即检索片源播放" : pick.reason
                    rLbl.font = UIFont.systemFont(ofSize: 12, weight: .regular)
                    rLbl.textColor = mutedInk
                    rLbl.numberOfLines = 2
                    rLbl.isUserInteractionEnabled = false

                    let chev = UIImageView(image: UIImage(
                        systemName: "chevron.right",
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                    ))
                    chev.translatesAutoresizingMaskIntoConstraints = false
                    chev.tintColor = mutedInk
                    chev.isUserInteractionEnabled = false

                    btn.addSubview(tLbl)
                    btn.addSubview(rLbl)
                    btn.addSubview(chev)
                    NSLayoutConstraint.activate([
                        tLbl.topAnchor.constraint(equalTo: btn.topAnchor, constant: 10),
                        tLbl.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 12),
                        tLbl.trailingAnchor.constraint(equalTo: chev.leadingAnchor, constant: -8),

                        rLbl.topAnchor.constraint(equalTo: tLbl.bottomAnchor, constant: 3),
                        rLbl.leadingAnchor.constraint(equalTo: tLbl.leadingAnchor),
                        rLbl.trailingAnchor.constraint(equalTo: tLbl.trailingAnchor),
                        rLbl.bottomAnchor.constraint(equalTo: btn.bottomAnchor, constant: -10),

                        chev.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -12),
                        chev.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
                        chev.widthAnchor.constraint(equalToConstant: 9),
                    ])
                    picksStack.addArrangedSubview(btn)
                }
                picksStack.isHidden = false
            }
        } else {
            genreChipsStack.isHidden = true
            summaryLabel.text = "轻点右上角「总结并荐片」，AI 将综合当前周期报告统计与收藏历史，提炼你最爱的影视类型并推荐高契合度好片。"
        }
    }

    @objc private func handlePickRowTapped(_ sender: UIControl) {
        guard currentPicks.indices.contains(sender.tag) else { return }
        MarcoHaptics.selection()
        onSelectPick?(currentPicks[sender.tag])
    }
}

// MARK: - Multi-Period iOS 27 Liquid Glass Viewing Report View Controller ("观影报告")

private final class ViewingReportTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var loadTask: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?

    func setLoadTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prev = loadTask
        loadTask = task
        lock.unlock()
        prev?.cancel()
    }

    func cancelLoadTask() {
        setLoadTask(nil)
    }

    func setAiTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prev = aiTask
        aiTask = task
        lock.unlock()
        prev?.cancel()
    }

    func cancelAiTask() {
        setAiTask(nil)
    }

    func cancelAll() {
        lock.lock()
        let prevLoad = loadTask
        let prevAi = aiTask
        loadTask = nil
        aiTask = nil
        lock.unlock()
        prevLoad?.cancel()
        prevAi?.cancel()
    }
}

@MainActor
public final class ViewingYearViewController: UITableViewController {
    private let store: AppStateStore
    private var granularity: ViewingReportGranularity
    private var selectedKey: ViewingPeriodKey
    private var availableKeys: [ViewingPeriodKey] = []
    private var report: ViewingPeriodReport?
    private var fallbackGenres: [ViewingYear.Rank] = []
    private var dashboardSnapshot: ViewingDashboardSnapshot?
    private var selectedWeekDayOffset: Int?
    private let taskBag = ViewingReportTaskBag()

    private var aiInsightByPeriod: [ViewingPeriodKey: AiService.ViewingReportInsight] = [:]
    private var aiErrorText: String?
    private var isAnalyzingAi: Bool = false
    private var shouldAutoRunAiOnce: Bool
    private var hasAnimatedPeriodSwitch: Bool = false

    private let periodItem = UIBarButtonItem(
        image: UIImage(systemName: "calendar"), style: .plain, target: nil, action: nil
    )

    public init(
        store: AppStateStore = .shared,
        initialGranularity: ViewingReportGranularity = .year,
        autoRunAiAnalysis: Bool = false
    ) {
        self.store = store
        self.granularity = initialGranularity
        self.selectedKey = ViewingPeriodKey.current(for: initialGranularity)
        self.shouldAutoRunAiOnce = autoRunAiAnalysis
        super.init(style: .grouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        taskBag.cancelAll()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "观影报告"
        navigationItem.largeTitleDisplayMode = .never
        tableView.accessibilityIdentifier = "marco.viewing.year"
        tableView.backgroundColor = .clear
        tableView.backgroundView = MarcoLiquidGlassBackdropView()
        tableView.separatorStyle = .none
        if #available(iOS 15.0, *) {
            tableView.sectionHeaderTopPadding = 0
        }
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 160
        tableView.contentInset.bottom = 40

        tableView.register(ViewingReportOverviewModuleCell.self, forCellReuseIdentifier: ViewingReportOverviewModuleCell.reuseIdentifier)
        tableView.register(ViewingReportTrendBarCardCell.self, forCellReuseIdentifier: ViewingReportTrendBarCardCell.reuseIdentifier)
        tableView.register(ViewingReportGenreDonutCardCell.self, forCellReuseIdentifier: ViewingReportGenreDonutCardCell.reuseIdentifier)
        tableView.register(ViewingReportHistoryFootprintCell.self, forCellReuseIdentifier: ViewingReportHistoryFootprintCell.reuseIdentifier)
        tableView.register(ViewingReportAiGlassCardCell.self, forCellReuseIdentifier: ViewingReportAiGlassCardCell.reuseIdentifier)

        periodItem.accessibilityIdentifier = "marco.viewing.period"
        periodItem.accessibilityLabel = "选择报告周期"
        periodItem.isEnabled = false
        navigationItem.rightBarButtonItem = periodItem

        for name in [Notification.Name.marcoPrivacyDidChange, .marcoStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A scrolling table header cannot own Back. Keep navigation available even
        // when the report is scrolled, loading, or the period menu is being rebuilt.
        if let nav = navigationController, nav.isNavigationBarHidden {
            nav.setNavigationBarHidden(false, animated: animated && nav.transitionCoordinator?.isInteractive == true)
        }
        if navigationController?.viewControllers.first === self,
           navigationController?.presentingViewController != nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                barButtonSystemItem: .close, target: self, action: #selector(closeReport)
            )
        }
        reload()
    }

    @objc private func closeReport() {
        dismiss(animated: true)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded else { return }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            tableView.reloadData()
        }
    }

    private func switchGranularity(_ next: ViewingReportGranularity) {
        guard next != granularity else { return }
        taskBag.cancelAiTask()
        isAnalyzingAi = false
        granularity = next
        selectedKey = ViewingPeriodKey.current(for: next)
        aiErrorText = nil
        hasAnimatedPeriodSwitch = true
        reload()
    }

    private static nonisolated func buildDashboardSnapshot(
        journal: ViewingJournal,
        history: [WatchHistoryItem],
        selectedOffsetOverride: Int?,
        now: Date = Date()
    ) -> ViewingDashboardSnapshot {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 1 // Sunday..Saturday matching photo-2.jpg

        let todayDayID = makeViewingDayID(from: now, calendar: cal)
        let weekday = cal.component(.weekday, from: now) // 1 = Sun .. 7 = Sat
        let sundayDate = cal.date(byAdding: .day, value: -(weekday - 1), to: cal.startOfDay(for: now)) ?? now
        let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

        let start28Date = cal.date(byAdding: .day, value: -27, to: cal.startOfDay(for: now)) ?? now
        let start28ID = makeViewingDayID(from: start28Date, calendar: cal)
        let endWeekDate = cal.date(byAdding: .day, value: 6, to: sundayDate) ?? now
        let endWeekID = makeViewingDayID(from: endWeekDate, calendar: cal)
        let minQueryID = min(start28ID, makeViewingDayID(from: sundayDate, calendar: cal))
        let maxQueryID = max(todayDayID, endWeekID)
        let durationMap = journal.dailyDurations(from: minQueryID, through: maxQueryID)

        // Index watch history items by local dayID and hour
        var moviesByDay: [Int: Set<String>] = [:]
        var episodesByDay: [Int: Int] = [:]
        var hourlyMsByDay: [Int: [Double]] = [:]

        for item in history where item.updated > 0 {
            let dt = Date(timeIntervalSince1970: TimeInterval(item.updated) / 1000.0)
            let dID = makeViewingDayID(from: dt, calendar: cal)
            let hr = min(max(cal.component(.hour, from: dt), 0), 23)
            let epTrim = item.episode.trimmingCharacters(in: .whitespacesAndNewlines)
            let looksMovie = item.index == 0 && (epTrim.isEmpty || epTrim.contains("正片") || epTrim.contains("HD") || epTrim.contains("1080") || epTrim.contains("4K") || epTrim.contains("蓝光"))
            if looksMovie {
                moviesByDay[dID, default: []].insert(item.key)
            } else {
                episodesByDay[dID, default: 0] += 1
            }
            var arr = hourlyMsByDay[dID] ?? Array(repeating: 0, count: 24)
            arr[hr] += Double(max(item.position, 180_000))
            hourlyMsByDay[dID] = arr
        }

        var slots: [ViewingDaySlot] = []
        var todayIdx = weekday - 1
        for offset in 0..<7 {
            let dt = cal.date(byAdding: .day, value: offset, to: sundayDate) ?? sundayDate
            let dID = makeViewingDayID(from: dt, calendar: cal)
            if dID == todayDayID { todayIdx = offset }
            let comps = cal.dateComponents([.year, .month, .day], from: dt)
            let dayMs = durationMap[dID] ?? 0
            var rawHours = hourlyMsByDay[dID] ?? Array(repeating: 0, count: 24)
            if dayMs > 0 && rawHours.allSatisfy({ $0 == 0 }) {
                let fallbackHour = (dID == todayDayID) ? min(max(cal.component(.hour, from: now), 0), 23) : 21
                rawHours[fallbackHour] = Double(dayMs)
            }
            let peakH = max(rawHours.max() ?? 0, 1)
            let normHours = rawHours.map { $0 > 0 ? max(0.18, $0 / peakH) : 0 }

            slots.append(ViewingDaySlot(
                dayID: dID,
                dayNumberText: "\(comps.day ?? 1)",
                weekdayText: weekdayNames[offset],
                fullDateTitle: "\(comps.year ?? 2026)年\(comps.month ?? 1)月\(comps.day ?? 1)日",
                isToday: dID == todayDayID,
                milliseconds: dayMs,
                movieCount: moviesByDay[dID]?.count ?? 0,
                episodeCount: episodesByDay[dID] ?? 0,
                hourlyWeights: normHours
            ))
        }

        var levels28: [Double] = []
        var raw28: [Int] = []
        for offset in 0..<28 {
            let dt = cal.date(byAdding: .day, value: offset, to: start28Date) ?? start28Date
            let dID = makeViewingDayID(from: dt, calendar: cal)
            raw28.append(durationMap[dID] ?? 0)
        }
        let peak28 = Double(max(raw28.max() ?? 0, 1))
        for val in raw28 {
            levels28.append(val > 0 ? max(0.20, Double(val) / peak28) : 0)
        }

        let recentList: [(String, String, String)] = history.prefix(4).map { h in
            let ep = h.episode.trimmingCharacters(in: .whitespacesAndNewlines)
            let epText = ep.isEmpty ? "第 \(h.index + 1) 集" : ep
            let prog: String
            if h.complete {
                prog = "已看完"
            } else if h.duration > 0 && h.position > 0 {
                prog = "\(max(1, min(99, Int((h.progressFraction * 100).rounded()))))%"
            } else {
                prog = "观看中"
            }
            return (h.title, epText, prog)
        }

        let resolvedDayIdx = min(max(selectedOffsetOverride ?? todayIdx, 0), 6)
        return ViewingDashboardSnapshot(
            weekSlots: slots,
            selectedDayIndex: resolvedDayIdx,
            recent28DayLevels: levels28,
            recentHistoryTitles: recentList
        )
    }

    @objc private func reload() {
        taskBag.cancelLoadTask()
        guard !store.isPrivacySpaceUnlocked else {
            taskBag.cancelAiTask()
            isAnalyzingAi = false
            aiErrorText = nil
            aiInsightByPeriod.removeAll()
            report = nil
            dashboardSnapshot = nil
            fallbackGenres = []
            navigationItem.rightBarButtonItem = nil
            tableView.reloadData()
            if let nav = navigationController {
                if nav.topViewController === self {
                    nav.popViewController(animated: false)
                } else if nav.viewControllers.contains(where: { $0 === self }) {
                    nav.setViewControllers(nav.viewControllers.filter { $0 !== self }, animated: false)
                }
            }
            return
        }

        let storage = store.storage
        let config = store.config
        let visibleHistory = store.visibleWatchHistory()
        let targetGranularity = granularity
        let requestedKey = selectedKey
        let dayOverride = selectedWeekDayOffset

        taskBag.setLoadTask(Task { [weak self] in
            let (periods, computed, dash) = await Task.detached(priority: .userInitiated) {
                let journal = storage.visibleViewingJournal(for: config)
                let periods = journal.availablePeriods(for: targetGranularity)
                let resolvedKey = periods.contains(requestedKey)
                    ? requestedKey
                    : (periods.first ?? ViewingPeriodKey.current(for: targetGranularity))
                let rep = journal.report(for: resolvedKey)
                let snapshot = Self.buildDashboardSnapshot(
                    journal: journal,
                    history: visibleHistory,
                    selectedOffsetOverride: dayOverride
                )
                return (periods, rep, snapshot)
            }.value
            guard !Task.isCancelled, let self, !self.store.isPrivacySpaceUnlocked else { return }
            self.availableKeys = periods
            self.selectedKey = computed.key
            self.report = computed
            self.dashboardSnapshot = dash
            self.fallbackGenres = self.computeCatalogFallbackGenresIfNeeded(primary: computed.genres)
            self.rebuildPeriodNavigationMenu()
            self.tableView.reloadData()

            if self.shouldAutoRunAiOnce {
                self.shouldAutoRunAiOnce = false
                if self.store.isAiLabUnlocked && self.store.hasUsableAiCredentials() && self.store.storage.aiConfig().enabled {
                    self.runAiGenreAnalysisAndRecommend()
                }
            }
        })
    }

    private func computeCatalogFallbackGenresIfNeeded(primary: [ViewingYear.Rank]) -> [ViewingYear.Rank] {
        guard primary.isEmpty else { return primary }
        let watchedTitles = Set(store.visibleWatchHistory().map(\.title))
        guard !watchedTitles.isEmpty else { return [] }
        var counts: [String: Int] = [:]
        for video in store.activeSiteHomeVideos where watchedTitles.contains(video.title) {
            let resolved = HeroEditorialMetadataResolver.resolve(video: video)
            for g in resolved.genres {
                counts[g, default: 0] += 1
            }
        }
        return counts
            .map { ViewingYear.Rank(name: $0.key, milliseconds: $0.value * 1_800_000, works: $0.value) }
            .sorted { $0.works != $1.works ? $0.works > $1.works : $0.name < $1.name }
    }

    private func rebuildPeriodNavigationMenu() {
        guard let currentReport = report else {
            periodItem.menu = nil
            periodItem.isEnabled = false
            return
        }
        let actions = availableKeys.map { key in
            let tempTitle = (key == currentReport.key) ? currentReport.menuTitle : key.menuTitle()
            return UIAction(title: tempTitle, state: key == currentReport.key ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.taskBag.cancelAiTask()
                self.isAnalyzingAi = false
                self.selectedKey = key
                self.aiErrorText = nil
                self.hasAnimatedPeriodSwitch = true
                self.reload()
            }
        }
        periodItem.accessibilityValue = currentReport.menuTitle
        periodItem.isEnabled = !actions.isEmpty
        periodItem.menu = UIMenu(title: "选择\(granularity.shortTitle)周期", children: actions)
    }

    private func composeShareableSummaryText() -> String {
        guard let r = report else { return "" }
        var lines = [
            "🎬 Marco Movie · \(r.periodLabel)观影报告",
            "• 累计时长：\(viewingDuration(r.total))",
            "• 观看作品：\(r.workCount) 部 · 活跃 \(r.activeDays) 天",
        ]
        let topG = (r.genres.isEmpty ? fallbackGenres : r.genres).prefix(3).map(\.name)
        if !topG.isEmpty {
            lines.append("• 最爱类型：\(topG.joined(separator: " / "))")
        }
        if let ai = aiInsightByPeriod[r.key] {
            if !ai.favoriteGenres.isEmpty && topG.isEmpty {
                lines.append("• AI 类型画像：\(ai.favoriteGenres.joined(separator: " / "))")
            }
            lines.append("• AI 总结：\(ai.reportSummary)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - AI Taste Summary & Genre Recommendations

    private func handleAiCardActionTapped() {
        guard !store.isPrivacySpaceUnlocked else { return }
        if !store.isAiLabUnlocked || !store.hasUsableAiCredentials() {
            let aiSettings = AiLabSettingsViewController(store: store)
            if marcoRootCoordinator == nil {
                navigationController?.setNavigationBarHidden(false, animated: true)
            }
            navigationController?.pushViewController(aiSettings, animated: true)
            return
        }
        if !store.storage.aiConfig().enabled {
            let featuresVC = AiFeaturesSubpageViewController(store: store)
            if marcoRootCoordinator == nil {
                navigationController?.setNavigationBarHidden(false, animated: true)
            }
            navigationController?.pushViewController(featuresVC, animated: true)
            return
        }
        runAiGenreAnalysisAndRecommend()
    }

    private func runAiGenreAnalysisAndRecommend() {
        guard !isAnalyzingAi, let currentReport = report, !store.isPrivacySpaceUnlocked else { return }
        guard store.isAiLabUnlocked, store.hasUsableAiCredentials(), store.storage.aiConfig().enabled else { return }

        taskBag.cancelAiTask()
        isAnalyzingAi = true
        aiErrorText = nil
        if tableView.numberOfSections > 4 {
            tableView.reloadSections(IndexSet(integer: 4), with: .none)
        }

        let targetKey = currentReport.key
        let periodLabel = currentReport.periodLabel
        let totalMinutes = currentReport.total / 60_000
        let workCount = currentReport.workCount
        let activeDays = currentReport.activeDays
        let effectiveGenres = currentReport.genres.isEmpty ? fallbackGenres : currentReport.genres
        let topGenres = effectiveGenres.prefix(5).map(\.name)
        let topCreators = (currentReport.directors.prefix(3).map(\.name) + currentReport.actors.prefix(3).map(\.name))
        let historyTitles = store.visibleWatchHistory().prefix(16).map(\.title)
        let favoriteTitles = store.storage.visiblePublicFavorites(for: store.config)
            .prefix(16)
            .map(\.title)
        let catalogTitles = store.activeSiteHomeVideos.prefix(50).map(\.title)
        let aiService = store.aiService

        taskBag.setAiTask(Task { [weak self] in
            do {
                let insight = try await aiService.analyzeViewingReportAndRecommend(
                    periodLabel: periodLabel,
                    totalMinutes: totalMinutes,
                    workCount: max(workCount, historyTitles.count),
                    activeDays: activeDays,
                    topGenres: topGenres,
                    topCreators: topCreators,
                    recentHistoryTitles: Array(historyTitles),
                    favoriteTitles: Array(favoriteTitles),
                    availableCatalogTitles: Array(catalogTitles),
                    isPrivateSpace: false
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self = self,
                          !self.store.isPrivacySpaceUnlocked,
                          self.report != nil,
                          self.tableView.numberOfSections > 4
                    else { return }
                    self.isAnalyzingAi = false
                    self.aiErrorText = nil
                    self.aiInsightByPeriod[targetKey] = insight
                    MarcoHaptics.success()
                    self.tableView.reloadSections(IndexSet(integer: 4), with: .fade)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let msg = AiService.redactSecret(error.localizedDescription)
                await MainActor.run { [weak self] in
                    guard let self = self,
                          !self.store.isPrivacySpaceUnlocked,
                          self.report != nil,
                          self.tableView.numberOfSections > 4
                    else { return }
                    self.isAnalyzingAi = false
                    self.aiErrorText = msg
                    MarcoHaptics.warning()
                    self.tableView.reloadSections(IndexSet(integer: 4), with: .fade)
                }
            }
        })
    }

    private func openRecommendedPick(_ pick: AiCuratedPick) {
        let cleanedTarget = CanonicalTitleCleaner.clean(pick.title).lowercased()
        let rawTarget = pick.title.trimmingCharacters(in: CharacterSet(charactersIn: "《》 \t\r\n"))
        guard !rawTarget.isEmpty else { return }

        if let activeSite = store.activeSite,
           let matchedVideo = store.activeSiteHomeVideos.first(where: {
               $0.title == rawTarget || (!cleanedTarget.isEmpty && CanonicalTitleCleaner.clean($0.title).lowercased() == cleanedTarget)
           })
        {
            let detail = VideoDetailViewController(store: store, site: activeSite, video: matchedVideo, autoResumeHistory: nil)
            if presentingViewController != nil, let coordinator = marcoRootCoordinator {
                presentingViewController?.dismiss(animated: false)
                coordinator.currentActiveNavigationController()?.pushViewController(detail, animated: true)
            } else {
                navigationController?.pushViewController(detail, animated: true)
            }
            return
        }

        if let coordinator = marcoRootCoordinator {
            coordinator.openSearch(withQuery: rawTarget)
        } else {
            let searchVC = SearchViewController(store: store, initialQuery: rawTarget)
            navigationController?.setNavigationBarHidden(false, animated: true)
            navigationController?.pushViewController(searchVC, animated: true)
        }
    }

    // MARK: - UITableViewDataSource & UITableViewDelegate (5 Unified Liquid Glass Modules)

    public override func numberOfSections(in tableView: UITableView) -> Int {
        return report == nil ? 0 : 5
    }

    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        report == nil ? 0 : 1
    }

    public override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        .leastNormalMagnitude
    }

    public override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        UIView()
    }

    public override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 4 ? 34 : .leastNormalMagnitude
    }

    public override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 4 else { return UIView() }
        let footer = UIView()
        let lbl = UILabel()
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.text = "仅统计本机公开观影记录中实际播放的时间  ·  支持按周、月、季、年多维聚合"
        lbl.font = UIFont.systemFont(ofSize: 11.5, weight: .regular)
        lbl.textColor = traitCollection.userInterfaceStyle != .light
            ? UIColor.white.withAlphaComponent(0.38)
            : UIColor.secondaryLabel
        lbl.textAlignment = .center
        lbl.numberOfLines = 2
        footer.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: footer.topAnchor, constant: 6),
            lbl.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 24),
            lbl.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -24),
        ])
        return footer
    }

    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let currentReport = report else {
            return UITableViewCell()
        }
        let dash = dashboardSnapshot ?? Self.buildDashboardSnapshot(
            journal: ViewingJournal(),
            history: [],
            selectedOffsetOverride: selectedWeekDayOffset
        )

        switch indexPath.section {
        case 0:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ViewingReportOverviewModuleCell.reuseIdentifier,
                for: indexPath
            ) as! ViewingReportOverviewModuleCell
            cell.configure(report: currentReport, dashboard: dash, animated: hasAnimatedPeriodSwitch)
            cell.onSelectGranularity = { [weak self] next in
                self?.switchGranularity(next)
            }
            cell.onSelectDayIndex = { [weak self] dayIdx in
                guard let self = self else { return }
                self.selectedWeekDayOffset = dayIdx
                if let snap = self.dashboardSnapshot {
                    self.dashboardSnapshot = ViewingDashboardSnapshot(
                        weekSlots: snap.weekSlots,
                        selectedDayIndex: min(max(dayIdx, 0), 6),
                        recent28DayLevels: snap.recent28DayLevels,
                        recentHistoryTitles: snap.recentHistoryTitles
                    )
                    self.tableView.reloadSections(IndexSet(integer: 0), with: .none)
                }
            }
            cell.onCopySummary = { [weak self] in
                self?.composeShareableSummaryText() ?? ""
            }
            return cell

        case 1:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ViewingReportTrendBarCardCell.reuseIdentifier,
                for: indexPath
            ) as! ViewingReportTrendBarCardCell
            cell.configure(report: currentReport, animated: hasAnimatedPeriodSwitch)
            return cell

        case 2:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ViewingReportGenreDonutCardCell.reuseIdentifier,
                for: indexPath
            ) as! ViewingReportGenreDonutCardCell
            let displayGenres: [ViewingYear.Rank] = {
                if !currentReport.genres.isEmpty { return currentReport.genres }
                if !fallbackGenres.isEmpty { return fallbackGenres }
                if let aiGenres = aiInsightByPeriod[currentReport.key]?.favoriteGenres, !aiGenres.isEmpty {
                    return aiGenres.enumerated().map { idx, g in
                        ViewingYear.Rank(name: g, milliseconds: max(1, 5 - idx) * 1_800_000, works: max(1, 4 - idx))
                    }
                }
                return []
            }()
            cell.configure(genres: displayGenres)
            return cell

        case 3:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ViewingReportHistoryFootprintCell.reuseIdentifier,
                for: indexPath
            ) as! ViewingReportHistoryFootprintCell
            cell.configure(report: currentReport, dashboard: dash)
            return cell

        default:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ViewingReportAiGlassCardCell.reuseIdentifier,
                for: indexPath
            ) as! ViewingReportAiGlassCardCell
            let currentInsight = aiInsightByPeriod[currentReport.key]
            cell.configure(
                isUnlocked: store.isAiLabUnlocked,
                isConfigured: store.hasUsableAiCredentials(),
                isAiEnabled: store.storage.aiConfig().enabled,
                isLoading: isAnalyzingAi,
                insight: currentInsight,
                errorText: aiErrorText
            )
            cell.onActionTapped = { [weak self] in
                self?.handleAiCardActionTapped()
            }
            cell.onSelectPick = { [weak self] pick in
                self?.openRecommendedPick(pick)
            }
            return cell
        }
    }
}
