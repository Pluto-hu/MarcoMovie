// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — Apple Settings-Style Personal Center ("我的"), Real Media Libraries & Viewing Asset Hubs

import ImageIO
import MarcoIOSCore
import PhotosUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Formatting & Grouping Helpers

private func formatHistoryClock(_ ms: Int) -> String {
    let total = max(0, ms) / 1000
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%d:%02d", m, s)
}

private func historyCardSubtitle(_ item: WatchHistoryItem) -> String {
    let epTrim = item.episode.trimmingCharacters(in: .whitespacesAndNewlines)
    let ep = epTrim.isEmpty ? "第 \(item.index + 1) 集" : epTrim
    if item.complete {
        return "\(ep) · 已看完"
    }
    if item.position > 0 {
        return "\(ep) · 看到 \(formatHistoryClock(item.position))"
    }
    return ep
}

private func makeLibraryEmptyStateView(symbol: String, title: String, subtitle: String) -> UIView {
    let container = UIView()
    let stack = UIStackView()
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.spacing = 10
    stack.alignment = .center

    let icon = UIImageView(image: MarcoSymbols.image(
        symbol,
        pointSize: 38,
        weight: .regular,
        hierarchicalColor: MarcoColors.tertiaryText
    ))
    icon.contentMode = .scaleAspectFit

    let titleLabel = UILabel()
    titleLabel.text = title
    titleLabel.font = MarcoTypography.sectionHeader
    titleLabel.textColor = MarcoColors.primaryText
    titleLabel.textAlignment = .center

    let subLabel = UILabel()
    subLabel.text = subtitle
    subLabel.font = MarcoTypography.body
    subLabel.textColor = MarcoColors.secondaryText
    subLabel.textAlignment = .center
    subLabel.numberOfLines = 0

    stack.addArrangedSubview(icon)
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subLabel)
    container.addSubview(stack)
    let lead = stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 32)
    lead.priority = UILayoutPriority(999)
    let trail = stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -32)
    trail.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
        stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -36),
        lead,
        trail,
        stack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
    ])
    return container
}

private struct LibraryDownloadGroup: Hashable {
    let key: String
    let title: String
    let poster: String
    let siteKey: String
    let siteName: String
    let isPrivate: Bool
    var tasks: [DownloadTask]

    var episodeCount: Int { tasks.count }
    var completedCount: Int { tasks.filter { $0.status == .completed }.count }
    var downloadingCount: Int { tasks.filter { $0.status == .downloading }.count }
    var queuedCount: Int { tasks.filter { $0.status == .queued }.count }
    var pausedCount: Int { tasks.filter { $0.status == .paused }.count }
    var failedCount: Int { tasks.filter { $0.status == .failed }.count }
    var hasActive: Bool { downloadingCount + queuedCount > 0 }
    var allCompleted: Bool { !tasks.isEmpty && completedCount == tasks.count }

    var lineNames: [String] {
        var seen: [String] = []
        for t in tasks {
            let clean = t.lineName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !seen.contains(clean) {
                seen.append(clean)
            }
        }
        return seen
    }

    var meanProgress: Double {
        guard !tasks.isEmpty else { return 0 }
        let total = tasks.reduce(0.0) { acc, t in
            acc + (t.status == .completed ? 1.0 : min(max(t.progress, 0), 1))
        }
        return min(max(total / Double(tasks.count), 0), 1)
    }

    var completedBytes: Int64 {
        tasks
            .filter { $0.status == .completed }
            .reduce(0) { $0 + max($1.totalBytes, $1.receivedBytes) }
    }

    var aggregateStatusText: String {
        let total = episodeCount
        let done = completedCount
        if allCompleted {
            if completedBytes > 0 {
                let sz = ByteCountFormatter.string(fromByteCount: completedBytes, countStyle: .file)
                return "已完成 \(done)/\(total) 集 · \(sz)"
            }
            return "已完成 \(done)/\(total) 集 · 可离线播放"
        }
        let pct = Int((meanProgress * 100).rounded())
        var parts: [String] = []
        if downloadingCount > 0 {
            parts.append("下载中")
        } else if queuedCount > 0 {
            parts.append("等待中")
        } else if pausedCount > 0 {
            parts.append("已暂停")
        }
        parts.append("已完成 \(done)/\(total) 集")
        parts.append("\(pct)%")
        if failedCount > 0 {
            parts.append("\(failedCount) 集失败")
        }
        return parts.joined(separator: " · ")
    }

    static func buildGroups(from tasks: [DownloadTask]) -> [LibraryDownloadGroup] {
        var order: [String] = []
        var buckets: [String: [DownloadTask]] = [:]

        for task in tasks {
            let groupKey = identityKey(for: task)
            if buckets[groupKey] == nil {
                order.append(groupKey)
                buckets[groupKey] = [task]
            } else {
                buckets[groupKey]?.append(task)
            }
        }

        return order.compactMap { key -> LibraryDownloadGroup? in
            guard let rawTasks = buckets[key], !rawTasks.isEmpty else { return nil }
            let sorted = rawTasks.sorted { a, b in
                if a.lineName != b.lineName {
                    return a.lineName.localizedStandardCompare(b.lineName) == .orderedAscending
                }
                if a.episodeIndex != b.episodeIndex { return a.episodeIndex < b.episodeIndex }
                let nameCmp = a.episodeName.localizedStandardCompare(b.episodeName)
                if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
                return a.createdAt < b.createdAt
            }
            let lead = sorted[0]
            let isPriv = sorted.contains(where: { $0.isPrivate })
            let poster = isPriv ? "" : (sorted.first(where: { !$0.poster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.poster ?? "")
            let resolvedSiteKey = lead.sourceKey.isEmpty ? lead.siteKey : lead.sourceKey
            return LibraryDownloadGroup(
                key: key,
                title: lead.title.isEmpty ? "未命名影片" : lead.title,
                poster: poster,
                siteKey: resolvedSiteKey,
                siteName: lead.siteName,
                isPrivate: isPriv,
                tasks: sorted
            )
        }
    }

    private static func identityKey(for task: DownloadTask) -> String {
        OfflineDownloadPlaylistBuilder.seriesIdentityKey(for: task)
    }
}

// MARK: - Built-in Punk Little Monster Avatar Artwork Loader (Android-Parity 8 Presets)

private enum MineAvatarArtworkRenderer {
    private static let customAvatarCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 16
        return cache
    }()

    static func invalidateCustomAvatarCache() {
        customAvatarCache.removeAllObjects()
    }

    static func displayName(for presetId: String) -> String {
        UserProfile.presetAvatarDisplayName(for: presetId)
    }

    private static func fileModificationTimestamp(for url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
           let date = values.contentModificationDate
        {
            return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let date = attrs[.modificationDate] as? Date
        {
            return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        }
        return 0
    }

    private static func decodeDownsampledAvatar(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) {
            let downsampleOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            ]
            if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) {
                return UIImage(cgImage: cgThumb)
            }
        }
        return UIImage(contentsOfFile: url.path)
    }

    @MainActor
    static func loadDisplayAvatar(
        for profile: UserProfile,
        storage: IOSStorageManager,
        pointSize: CGFloat = 66
    ) -> UIImage {
        if let customUrl = storage.customAvatarFileURL() {
            let scale = max(UIScreen.main.scale, 2.0)
            let targetSize = max(64, (pointSize * scale).rounded())
            let mtime = fileModificationTimestamp(for: customUrl)
            let cacheKey = "\(customUrl.path)|\(mtime)|\(Int(targetSize))" as NSString
            if let cached = customAvatarCache.object(forKey: cacheKey) {
                return cached
            }
            if let decoded = decodeDownsampledAvatar(at: customUrl, maxPixelSize: targetSize) {
                customAvatarCache.setObject(decoded, forKey: cacheKey)
                return decoded
            }
        }
        return presetImage(for: profile.presetAvatarId, pointSize: pointSize)
    }

    static func centerSquareCroppedJpegData(from image: UIImage, targetSize: CGFloat = 512) -> Data? {
        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let scale = max(targetSize / srcSize.width, targetSize / srcSize.height)
        let drawW = srcSize.width * scale
        let drawH = srcSize.height * scale
        let drawRect = CGRect(
            x: (targetSize - drawW) * 0.5,
            y: (targetSize - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetSize, height: targetSize), format: format)
        let square = renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: targetSize, height: targetSize))
            image.draw(in: drawRect)
        }
        return square.jpegData(compressionQuality: 0.88)
    }

    @MainActor
    static func presetImage(for rawPresetId: String, pointSize: CGFloat = 66) -> UIImage {
        let resolvedId = UserProfile.resolvedPunkPresetAvatarId(for: rawPresetId)
        if let bundled = UIImage(named: resolvedId)?.withRenderingMode(.alwaysOriginal) {
            return bundled
        }
        if let fallbackBundled = UIImage(named: UserProfile.defaultPresetAvatarId)?.withRenderingMode(.alwaysOriginal) {
            return fallbackBundled
        }

        // Pure safety fallback only when running outside a compiled Asset Catalog bundle
        let dim = max(Int(pointSize.rounded()), 44)
        let size = CGSize(width: CGFloat(dim), height: CGFloat(dim))
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(UIScreen.main.scale, 2.0)
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.16, green: 0.24, blue: 0.42, alpha: 1.0).setFill()
            UIBezierPath(ovalIn: rect).fill()
            let symbol = UIImage(systemName: "person.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
            symbol?.draw(in: rect.insetBy(dx: size.width * 0.24, dy: size.height * 0.24))
        }.withRenderingMode(.alwaysOriginal)
    }
}

// MARK: - Companion selection

private final class PresetAvatarPickerCell: UICollectionViewCell {
    static let reuseIdentifier = "PresetAvatarPickerCell"

    private let ringView = UIView()
    private let avatarImageView = UIImageView()
    private let checkBadge = UIImageView()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        ringView.translatesAutoresizingMaskIntoConstraints = false
        ringView.layer.cornerRadius = 34
        ringView.layer.cornerCurve = .continuous
        ringView.layer.borderWidth = 2.5
        ringView.layer.borderColor = UIColor.clear.cgColor
        contentView.addSubview(ringView)

        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.layer.cornerRadius = 12
        avatarImageView.layer.cornerCurve = .continuous
        avatarImageView.clipsToBounds = true
        ringView.addSubview(avatarImageView)

        checkBadge.translatesAutoresizingMaskIntoConstraints = false
        checkBadge.image = MarcoSymbols.image("checkmark.circle.fill", pointSize: 17, weight: .bold, hierarchicalColor: MarcoColors.accentTint)
        checkBadge.backgroundColor = MarcoColors.canvasBackground
        checkBadge.applyContinuousCorners(9.5)
        checkBadge.isHidden = true
        contentView.addSubview(checkBadge)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .medium)
        nameLabel.textColor = MarcoColors.primaryText
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 1
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.85
        contentView.addSubview(nameLabel)

        NSLayoutConstraint.activate([
            ringView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            ringView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            ringView.widthAnchor.constraint(equalToConstant: 68),
            ringView.heightAnchor.constraint(equalToConstant: 68),

            avatarImageView.centerXAnchor.constraint(equalTo: ringView.centerXAnchor),
            avatarImageView.centerYAnchor.constraint(equalTo: ringView.centerYAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: 60),
            avatarImageView.heightAnchor.constraint(equalToConstant: 60),

            checkBadge.trailingAnchor.constraint(equalTo: ringView.trailingAnchor, constant: 1),
            checkBadge.bottomAnchor.constraint(equalTo: ringView.bottomAnchor, constant: 1),
            checkBadge.widthAnchor.constraint(equalToConstant: 19),
            checkBadge.heightAnchor.constraint(equalToConstant: 19),

            nameLabel.topAnchor.constraint(equalTo: ringView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 1),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(presetId: String, selected: Bool, active: Bool, locked: Bool) {
        isAccessibilityElement = true
        accessibilityTraits = selected ? [.button, .selected] : [.button]
        let item = BuddyItem.item(presetId)
        accessibilityLabel = item?.name ?? "不穿戴"
        accessibilityValue = locked ? "未解锁，可预览" : (active ? "当前装扮" : "可选择")
        accessibilityIdentifier = "marco.mine.avatar_preset.\(presetId)"
        avatarImageView.contentMode = item == nil ? .center : .scaleAspectFit
        if let item {
            avatarImageView.image = UIImage(named: "buddy_item_\(item.slot)")
        } else {
            avatarImageView.image = UIImage(systemName: "nosign", withConfiguration: UIImage.SymbolConfiguration(pointSize: 23))
            avatarImageView.tintColor = .secondaryLabel
        }
        nameLabel.text = accessibilityLabel
        ringView.layer.borderColor = selected
            ? MarcoColors.accentTint.cgColor
            : MarcoColors.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        ringView.layer.borderWidth = selected ? 2.5 : 1.0
        checkBadge.isHidden = !active && !locked
        checkBadge.image = UIImage(systemName: locked ? "lock.circle.fill" : "checkmark.circle.fill")
        checkBadge.tintColor = locked ? .secondaryLabel : MarcoColors.accentTint
        avatarImageView.alpha = locked ? 0.78 : 1
        nameLabel.textColor = selected ? MarcoColors.accentTint : MarcoColors.primaryText
        nameLabel.font = UIFont.systemFont(ofSize: 11.5, weight: selected ? .bold : .medium)
    }
}

private final class PresetAvatarPickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    private let categories = UISegmentedControl(items: BuddyItem.Category.allCases.map(\.rawValue))
    private var category: BuddyItem.Category { BuddyItem.Category.allCases[categories.selectedSegmentIndex] }
    private var presets: [String] {
        [MascotProgress.plainID] + BuddyItem.all.filter { $0.category == category }.map(\.id)
    }
    private var draft: [String]
    private var previewID: String {
        draft.first { BuddyItem.item($0)?.category == category } ?? MascotProgress.plainID
    }
    private var beforeVoucher: (items: [String], category: Int)?
    private var gridHeight: NSLayoutConstraint!
    private let reset = UIButton(type: .system)
    private var progress: MascotProgress
    var redeem: ((String, String) throws -> MascotProgress)?
    var replay: (() -> Void)?
    private var pendingVoucher: String?
    private let rewatch = UIButton(type: .system)
    private let privateSpace: Bool
    private let onSelect: ([String]) -> Bool
    private let model = MarcoMascotView(frame: .zero)
    private let name = UILabel()
    private let detail = UILabel()
    private let totals = UILabel()
    private let choose = MarcoPrimaryButton(title: "保存搭配")
    private var collectionView: UICollectionView!

    init(progress: MascotProgress, privateSpace: Bool, onSelect: @escaping ([String]) -> Bool) {
        draft = progress.equipped
        self.progress = progress
        self.privateSpace = privateSpace
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = MarcoBuddyWordmark.name
        navigationItem.titleView = MarcoBuddyWordmark.navigationTitle()
        model.keepsFirstFrame = true
        categories.selectedSegmentIndex = 0
        categories.accessibilityIdentifier = "marco.buddy.categories"
        categories.addTarget(self, action: #selector(categoryChanged), for: .valueChanged)
        if !privateSpace, progress.bonus == nil, BuddyItem.all.contains(where: { !progress.canChoose($0.id) }) {
            let item = UIBarButtonItem(title: "兑换", style: .plain, target: self, action: #selector(redeemTapped))
            item.accessibilityIdentifier = "marco.buddy.redeem"
            navigationItem.rightBarButtonItem = item
        }
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeTapped))
        view.backgroundColor = MarcoColors.canvasBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(100))
            let item = NSCollectionLayoutItem(layoutSize: size)
            return NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitem: item, count: 4))
        }
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.accessibilityIdentifier = "marco.buddy.inventory"
        gridHeight = collectionView.heightAnchor.constraint(equalToConstant: 0)
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.register(PresetAvatarPickerCell.self, forCellWithReuseIdentifier: PresetAvatarPickerCell.reuseIdentifier)
        name.font = .preferredFont(forTextStyle: .title2)
        name.accessibilityTraits = .header
        detail.font = .preferredFont(forTextStyle: .subheadline)
        totals.font = .preferredFont(forTextStyle: .footnote)
        totals.textColor = .secondaryLabel
        for label in [name, detail, totals] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
        }
        model.accessibilityIdentifier = "marco.mine.companion.preview"
        choose.accessibilityIdentifier = "marco.mine.companion.choose"
        choose.addTarget(self, action: #selector(confirmChoice), for: .touchUpInside)
        rewatch.setTitle("  重温初遇", for: .normal)
        rewatch.setImage(UIImage(systemName: "play.circle"), for: .normal)
        rewatch.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        rewatch.titleLabel?.adjustsFontForContentSizeCategory = true
        rewatch.accessibilityLabel = "重温初遇"
        rewatch.accessibilityHint = "回看素身小幽灵的初遇动画，结束后恢复当前装扮"
        rewatch.accessibilityIdentifier = "marco.buddy.replay"
        rewatch.addTarget(self, action: #selector(replayTapped), for: .touchUpInside)
        let inspect = UIButton(type: .system)
        inspect.setTitle("  360° 查看", for: .normal)
        inspect.setImage(UIImage(systemName: "rotate.3d"), for: .normal)
        inspect.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        inspect.titleLabel?.adjustsFontForContentSizeCategory = true
        inspect.accessibilityIdentifier = "marco.buddy.inspect"
        inspect.accessibilityLabel = "全角度查看当前装扮"
        inspect.addTarget(self, action: #selector(inspectTapped), for: .touchUpInside)
        reset.setTitle("恢复素身", for: .normal)
        reset.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        reset.titleLabel?.adjustsFontForContentSizeCategory = true
        reset.accessibilityIdentifier = "marco.buddy.reset"
        reset.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        let tools = UIStackView(arrangedSubviews: [inspect, reset, rewatch])
        tools.spacing = 8
        tools.distribution = .equalSpacing
        tools.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        let stack = UIStackView(arrangedSubviews: [model, name, detail, tools, categories, collectionView, totals, choose])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.setCustomSpacing(16, after: totals)
        scroll.addSubview(stack)
        let frame = scroll.frameLayoutGuide
        let content = scroll.contentLayoutGuide
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -24),
            model.widthAnchor.constraint(equalToConstant: 236),
            model.heightAnchor.constraint(equalToConstant: 202),
            collectionView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            gridHeight,
            categories.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
            tools.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
            name.widthAnchor.constraint(equalTo: stack.widthAnchor),
            reset.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
            totals.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
            inspect.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            rewatch.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            choose.heightAnchor.constraint(greaterThanOrEqualToConstant: 46)
        ])
        refreshPreview()
    }

    @objc private func categoryChanged() {
        if pendingVoucher != nil { draft = progress.equipped }
        refreshPreview()
    }

    @objc private func resetTapped() {
        guard pendingVoucher == nil else { return }
        draft.removeAll()
        refreshPreview()
        MarcoHaptics.selection()
    }

    private func refreshPreview() {
        let piece = BuddyItem.item(previewID)
        let locked = draft.filter { !progress.canChoose($0) }.compactMap { BuddyItem.item($0) }
        let changed = Set(draft) != Set(progress.equipped)
        model.configure(items: draft)
        name.text = piece?.name ?? (draft.isEmpty ? "素身小幽灵" : "未穿戴\(category.rawValue)")
        let minutes = progress.milliseconds / 60_000
        #if MARCO_BUDDY_FITTING_TEST
        totals.text = "测试版 · 全部 \(BuddyItem.all.count) 件单品已解锁"
        let emptyHint = "选择单品，自由搭配"
        #else
        totals.text = privateSpace ? "隐私空间的播放不计入解锁进度" :
            "已观看 \(minutes / 60) 小时 \(minutes % 60) 分钟"
        let emptyHint = "累计观影解锁单品，可自由试穿"
        #endif
        if let voucherItem = locked.first, pendingVoucher != nil {
            detail.text = "确认后将兑换并穿戴这一件单品"
            choose.setContent(title: "兑换「\(voucherItem.name)」", symbolName: "gift.fill")
            choose.isEnabled = true
        } else if pendingVoucher != nil {
            detail.text = "兑换码有效，可跨分类选择一件未解锁单品"
            choose.setContent(title: "请选择带锁的单品", symbolName: "gift.fill")
            choose.isEnabled = false
        } else if !locked.isEmpty {
            if let piece, !progress.canChoose(piece.id) {
                let remaining = max(0, piece.hours * 60 - minutes)
                detail.text = privateSpace ? "在普通空间累计观看 \(piece.hours) 小时解锁" :
                    "累计 \(piece.hours) 小时解锁 · 还差 \(remaining / 60) 小时 \(remaining % 60) 分钟"
            } else {
                detail.text = "试穿中 · " + locked.map(\.name).joined(separator: "、")
            }
            choose.setContent(title: "有 \(locked.count) 件尚未解锁", symbolName: "lock.fill")
            choose.isEnabled = false
        } else {
            detail.text = draft.isEmpty ? emptyHint :
                draft.compactMap { BuddyItem.item($0)?.name }.joined(separator: " · ")
            choose.setContent(title: changed ? "保存搭配" : "当前搭配", symbolName: "checkmark")
            choose.isEnabled = changed
        }
        reset.isEnabled = !draft.isEmpty && pendingVoucher == nil
        rewatch.isEnabled = pendingVoucher == nil
        gridHeight.constant = CGFloat((presets.count + 3) / 4) * 100
        collectionView.reloadData()
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    @objc private func inspectTapped() {
        let viewer = UINavigationController(rootViewController: BuddyOrbitViewController(items: draft))
        viewer.modalPresentationStyle = .fullScreen
        present(viewer, animated: true)
    }

    @objc private func replayTapped() {
        guard let replay, pendingVoucher == nil else { return }
        rewatch.isEnabled = false
        dismiss(animated: true, completion: replay)
    }

    @objc private func redeemTapped() {
        guard !privateSpace, progress.bonus == nil else { return }
        if pendingVoucher != nil {
            pendingVoucher = nil
            if let beforeVoucher {
                draft = beforeVoucher.items
                categories.selectedSegmentIndex = beforeVoucher.category
                self.beforeVoucher = nil
            }
            navigationItem.rightBarButtonItem?.title = "兑换"
            refreshPreview()
            return
        }
        let alert = UIAlertController(title: "输入兑换码", message: "验证后可自选一件未解锁单品，每台设备限一次。", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "输入或粘贴兑换码"
            field.accessibilityIdentifier = "marco.buddy.voucher"
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        let next = UIAlertAction(title: "下一步", style: .default) { [weak self, weak alert] _ in
            guard let self, let code = alert?.textFields?.first?.text else { return }
            do {
                try DevicePasses.shared.validateBuddy(code)
                let current = BuddyItem.item(self.previewID)
                let firstLocked = BuddyItem.all.first { !self.progress.canChoose($0.id) }
                guard let item = self.progress.canChoose(self.previewID) ? firstLocked : current,
                      let section = BuddyItem.Category.allCases.firstIndex(of: item.category) else { return }
                self.beforeVoucher = (self.draft, self.categories.selectedSegmentIndex)
                self.categories.selectedSegmentIndex = section
                self.draft = BuddyItem.replacing(item.category, in: self.progress.equipped, with: item.id)
                self.pendingVoucher = code
                self.navigationItem.rightBarButtonItem?.title = "取消"
                self.refreshPreview()
                UIAccessibility.post(notification: .layoutChanged, argument: self.detail)
            } catch { self.notice(error.localizedDescription) }
        }
        alert.addAction(next)
        alert.preferredAction = next
        present(alert, animated: true)
    }

    private func confirmRedemption(_ code: String) {
        let id = previewID
        guard !privateSpace, progress.bonus == nil, !progress.canChoose(id) else { return }
        guard let item = BuddyItem.item(id) else { return }
        let title = "兑换「\(item.name)」？"
        let alert = UIAlertController(title: title, message: "确认后将使用本机唯一的额外名额，兑换后无法改选其他单品。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "再看看", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认兑换", style: .default) { [weak self] _ in
            guard let self, let redeem = self.redeem else { return }
            do {
                self.progress = try redeem(code, id)
                self.pendingVoucher = nil
                self.beforeVoucher = nil
                self.draft = self.progress.equipped
                self.navigationItem.rightBarButtonItem = nil
                self.refreshPreview()
                self.model.react()
                MarcoHaptics.success()
            } catch { self.notice(error.localizedDescription) }
        })
        present(alert, animated: true)
    }

    private func notice(_ text: String) {
        let alert = UIAlertController(title: "兑换提示", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    @objc private func confirmChoice() {
        if let pendingVoucher { confirmRedemption(pendingVoucher); return }
        guard draft.allSatisfy({ progress.canChoose($0) }), Set(draft) != Set(progress.equipped) else { return }
        guard onSelect(draft) else { return }
        MarcoHaptics.success()
        dismiss(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { presets.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PresetAvatarPickerCell.reuseIdentifier, for: indexPath) as! PresetAvatarPickerCell
        let id = presets[indexPath.item]
        cell.configure(presetId: id, selected: previewID == id, active: progress.equipped.contains(id), locked: !progress.canChoose(id))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        MarcoHaptics.selection()
        guard presets.indices.contains(indexPath.item) else { return }
        let id = presets[indexPath.item]
        let base = pendingVoucher == nil ? draft : progress.equipped
        draft = BuddyItem.replacing(category, in: base, with: id == MascotProgress.plainID ? nil : id)
        refreshPreview()
        model.react()
    }
}

// MARK: - History 2:3 Poster Wall Cell

private final class HistoryPosterWallCell: UICollectionViewCell, UIPointerInteractionDelegate {
    static let reuseIdentifier = "HistoryPosterWallCell"

    private let posterContainer = UIView()
    private let posterImageView = UIImageView()
    private let placeholderIcon = UIImageView()
    private let scrimView = MarcoScrimOverlayView(
        colors: [UIColor.clear, UIColor.black.withAlphaComponent(0.72)],
        locations: [0.42, 1.0]
    )
    private let episodeBadgeLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var currentProgressFraction: CGFloat = 0
    private var currentItemKey: String = ""
    private var hasLoadedRealArtwork: Bool = false
    private var needsArtworkReload: Bool = false
    private var isLoadingArtwork: Bool = false
    private var lastConfig: (item: WatchHistoryItem, headers: [String: String], isPrivate: Bool)?

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private var imageToken: PosterImageLoadToken?

    var zoomSourceView: UIView { posterContainer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
        addInteraction(UIPointerInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        posterContainer.translatesAutoresizingMaskIntoConstraints = false
        posterContainer.backgroundColor = MarcoColors.posterPlaceholderBase
        posterContainer.applyContinuousCorners(MarcoRadii.poster)
        posterContainer.applyHairlineBorder()
        contentView.addSubview(posterContainer)

        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.clipsToBounds = true
        posterContainer.addSubview(posterImageView)

        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        placeholderIcon.image = MarcoSymbols.image("film", pointSize: 24, weight: .regular, hierarchicalColor: MarcoColors.tertiaryText)
        placeholderIcon.contentMode = .scaleAspectFit
        posterContainer.addSubview(placeholderIcon)

        scrimView.translatesAutoresizingMaskIntoConstraints = false
        posterContainer.addSubview(scrimView)

        episodeBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        episodeBadgeLabel.font = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
        episodeBadgeLabel.textColor = UIColor(white: 1.0, alpha: 0.94)
        episodeBadgeLabel.lineBreakMode = .byTruncatingTail
        posterContainer.addSubview(episodeBadgeLabel)

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.backgroundColor = UIColor(white: 1.0, alpha: 0.30)
        progressTrack.applyContinuousCorners(1.75)
        posterContainer.addSubview(progressTrack)

        progressFill.translatesAutoresizingMaskIntoConstraints = true
        progressFill.backgroundColor = UIColor(white: 1.0, alpha: 0.95)
        progressFill.applyContinuousCorners(1.75)
        progressTrack.addSubview(progressFill)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = MarcoTypography.cardTitle
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = MarcoTypography.caption
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(subtitleLabel)

        let aspect = posterContainer.heightAnchor.constraint(equalTo: posterContainer.widthAnchor, multiplier: 1.5)
        aspect.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            posterContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            posterContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            posterContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            aspect,

            posterImageView.topAnchor.constraint(equalTo: posterContainer.topAnchor),
            posterImageView.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor),
            posterImageView.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor),
            posterImageView.bottomAnchor.constraint(equalTo: posterContainer.bottomAnchor),

            scrimView.topAnchor.constraint(equalTo: posterContainer.topAnchor),
            scrimView.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor),
            scrimView.bottomAnchor.constraint(equalTo: posterContainer.bottomAnchor),

            placeholderIcon.centerXAnchor.constraint(equalTo: posterContainer.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: posterContainer.centerYAnchor),

            progressTrack.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor, constant: 8),
            progressTrack.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor, constant: -8),
            progressTrack.bottomAnchor.constraint(equalTo: posterContainer.bottomAnchor, constant: -8),
            progressTrack.heightAnchor.constraint(equalToConstant: 3.5),

            episodeBadgeLabel.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor, constant: 8),
            episodeBadgeLabel.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor, constant: -8),
            episodeBadgeLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -4),

            titleLabel.topAnchor.constraint(equalTo: posterContainer.bottomAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 1),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -1),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateProgressFillFrame()
    }

    private func updateProgressFillFrame() {
        let trackBounds = progressTrack.bounds
        guard !progressTrack.isHidden, trackBounds.width > 0, trackBounds.height > 0 else {
            progressFill.frame = .zero
            return
        }
        let clamped = min(max(currentProgressFraction, 0), 1)
        progressFill.frame = CGRect(x: 0, y: 0, width: trackBounds.width * clamped, height: trackBounds.height)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageToken?.cancel()
        imageToken = nil
        currentItemKey = ""
        hasLoadedRealArtwork = false
        needsArtworkReload = false
        isLoadingArtwork = false
        lastConfig = nil
        currentProgressFraction = 0
        progressFill.frame = .zero
        posterImageView.image = nil
        placeholderIcon.isHidden = false
    }

    func configure(item: WatchHistoryItem, headers: [String: String], isPrivate: Bool) {
        let expectedKey = "\(item.key)|\(item.poster)|\(isPrivate ? 1 : 0)"
        let preserveExistingArtwork = (currentItemKey == expectedKey) && hasLoadedRealArtwork && posterImageView.image != nil
        currentItemKey = expectedKey
        lastConfig = (item, headers, isPrivate)

        titleLabel.text = item.title
        subtitleLabel.text = historyCardSubtitle(item)

        let epTrim = item.episode.trimmingCharacters(in: .whitespacesAndNewlines)
        episodeBadgeLabel.text = epTrim.isEmpty ? "第 \(item.index + 1) 集" : epTrim

        let fraction = item.complete ? 1.0 : min(max(item.progressFraction, 0.0), 1.0)
        let showBar = item.duration > 0 && fraction > 0
        progressTrack.isHidden = !showBar
        currentProgressFraction = showBar ? CGFloat(max(fraction, 0.04)) : 0
        updateProgressFillFrame()

        imageToken?.cancel()
        imageToken = nil
        isLoadingArtwork = false
        placeholderIcon.isHidden = true

        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: item.title,
            maxPixelDimension: 480
        ) {
            posterImageView.image = cached
            hasLoadedRealArtwork = true
            needsArtworkReload = false
            return
        }

        if preserveExistingArtwork {
            needsArtworkReload = false
            return
        }

        hasLoadedRealArtwork = false
        needsArtworkReload = true

        posterImageView.image = PosterImageLoader.makeStudioPlaceholder(
            title: item.title,
            subtitle: item.episode,
            seed: item.key,
            aspectRatio: 2.0 / 3.0,
            includeText: false
        )

        if !item.poster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !item.title.isEmpty {
            isLoadingArtwork = true
            imageToken = PosterImageLoader.shared.loadImage(
                urlString: item.poster,
                headers: headers,
                isPrivate: isPrivate,
                title: item.title,
                maxPixelDimension: 480
            ) { [weak self] img in
                guard let self = self, self.currentItemKey == expectedKey else { return }
                self.isLoadingArtwork = false
                if let img = img {
                    self.hasLoadedRealArtwork = true
                    self.needsArtworkReload = false
                    self.posterImageView.image = img
                } else if !self.hasLoadedRealArtwork {
                    self.needsArtworkReload = true
                    self.posterImageView.image = PosterImageLoader.makeStudioPlaceholder(
                        title: item.title,
                        subtitle: item.episode,
                        seed: item.key,
                        aspectRatio: 2.0 / 3.0,
                        includeText: true
                    )
                }
            }
        }
    }

    func reloadArtworkIfNeeded(force: Bool = false) {
        guard needsArtworkReload,
              !hasLoadedRealArtwork,
              let cfg = lastConfig,
              currentItemKey == "\(cfg.item.key)|\(cfg.item.poster)|\(cfg.isPrivate ? 1 : 0)"
        else {
            return
        }
        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: cfg.item.poster,
            headers: cfg.headers,
            isPrivate: cfg.isPrivate,
            title: cfg.item.title,
            maxPixelDimension: 480
        ) {
            imageToken?.cancel()
            imageToken = nil
            isLoadingArtwork = false
            hasLoadedRealArtwork = true
            needsArtworkReload = false
            posterImageView.image = cached
            return
        }
        if !force && isLoadingArtwork {
            return
        }
        configure(item: cfg.item, headers: cfg.headers, isPrivate: cfg.isPrivate)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(effect: .lift(UITargetedPreview(view: posterContainer)))
    }
}

// MARK: - Collapsible Download Series & Episode Cells

private final class DownloadSeriesHeaderCell: UICollectionViewCell {
    static let reuseIdentifier = "DownloadSeriesHeaderCell"

    private let card = UIView()
    private let posterImageView = UIImageView()
    private let countBadgeLabel = UILabel()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()
    private let trailingActionsStack = UIStackView()
    private let toggleAllButton = UIButton(type: .system)
    private let deleteAllButton = UIButton(type: .system)
    private let chevronView = UIImageView()
    private var imageToken: PosterImageLoadToken?

    var onToggleAll: (() -> Void)?
    var onDeleteAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = MarcoColors.cardSurface
        card.applyContinuousCorners(MarcoRadii.card)
        card.applyHairlineBorder()
        contentView.addSubview(card)

        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.backgroundColor = MarcoColors.posterPlaceholderBase
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.applyContinuousCorners(8)
        card.addSubview(posterImageView)

        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        countBadgeLabel.font = UIFont.systemFont(ofSize: 10, weight: .bold)
        countBadgeLabel.textColor = .white
        countBadgeLabel.backgroundColor = MarcoColors.accentTint
        countBadgeLabel.textAlignment = .center
        countBadgeLabel.applyContinuousCorners(8)
        countBadgeLabel.layer.borderWidth = 1.5
        countBadgeLabel.layer.borderColor = MarcoColors.cardSurface.cgColor
        card.addSubview(countBadgeLabel)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = MarcoTypography.bodySemibold
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        card.addSubview(titleLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = MarcoTypography.caption
        metaLabel.textColor = MarcoColors.secondaryText
        metaLabel.numberOfLines = 1
        card.addSubview(metaLabel)

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.trackTintColor = MarcoColors.subtleFill
        card.addSubview(progressBar)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = MarcoTypography.badge
        statusLabel.numberOfLines = 2
        card.addSubview(statusLabel)

        toggleAllButton.translatesAutoresizingMaskIntoConstraints = false
        toggleAllButton.addTarget(self, action: #selector(handleToggleAll), for: .touchUpInside)

        deleteAllButton.translatesAutoresizingMaskIntoConstraints = false
        deleteAllButton.setImage(
            MarcoSymbols.image("trash", pointSize: 15, weight: .medium, hierarchicalColor: MarcoColors.tertiaryText),
            for: .normal
        )
        deleteAllButton.accessibilityLabel = "删除整部剧集"
        deleteAllButton.addTarget(self, action: #selector(handleDeleteAll), for: .touchUpInside)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = MarcoSymbols.image(
            "chevron.right",
            pointSize: 13,
            weight: .semibold,
            hierarchicalColor: MarcoColors.tertiaryText
        )
        chevronView.contentMode = .scaleAspectFit

        trailingActionsStack.translatesAutoresizingMaskIntoConstraints = false
        trailingActionsStack.axis = .horizontal
        trailingActionsStack.spacing = 0
        trailingActionsStack.alignment = .center
        trailingActionsStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingActionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailingActionsStack.addArrangedSubview(toggleAllButton)
        trailingActionsStack.addArrangedSubview(deleteAllButton)
        trailingActionsStack.addArrangedSubview(chevronView)
        card.addSubview(trailingActionsStack)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            posterImageView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            posterImageView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            posterImageView.widthAnchor.constraint(equalToConstant: 44),
            posterImageView.heightAnchor.constraint(equalToConstant: 62),

            countBadgeLabel.trailingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 4),
            countBadgeLabel.bottomAnchor.constraint(equalTo: posterImageView.bottomAnchor, constant: 4),
            countBadgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            countBadgeLabel.heightAnchor.constraint(equalToConstant: 16),

            trailingActionsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            trailingActionsStack.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            chevronView.widthAnchor.constraint(equalToConstant: 14),
            chevronView.heightAnchor.constraint(equalToConstant: 14),
            deleteAllButton.widthAnchor.constraint(equalToConstant: 44),
            deleteAllButton.heightAnchor.constraint(equalToConstant: 44),
            toggleAllButton.widthAnchor.constraint(equalToConstant: 44),
            toggleAllButton.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingActionsStack.leadingAnchor, constant: -8),

            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingActionsStack.leadingAnchor, constant: -8),

            progressBar.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: 8),
            progressBar.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: trailingActionsStack.leadingAnchor, constant: -10),

            statusLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 5),
            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingActionsStack.leadingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11),
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageToken?.cancel()
        imageToken = nil
        posterImageView.image = nil
    }

    func updateProgress(_ group: LibraryDownloadGroup) {
        let failedOnly = group.failedCount > 0 && !group.hasActive
        let tint: UIColor = group.allCompleted
            ? MarcoColors.success
            : (failedOnly ? MarcoColors.destructive : MarcoColors.accentTint)
        progressBar.progressTintColor = tint
        progressBar.setProgress(Float(group.meanProgress), animated: false)

        statusLabel.text = group.aggregateStatusText
        statusLabel.textColor = group.allCompleted ? MarcoColors.success : (failedOnly ? MarcoColors.destructive : MarcoColors.secondaryText)
    }

    func configure(group: LibraryDownloadGroup, headers: [String: String], expanded: Bool) {
        titleLabel.text = group.title
        countBadgeLabel.text = " \(group.episodeCount) "

        var metaParts = group.lineNames
        metaParts.append("共 \(group.episodeCount) 集")
        if group.isPrivate { metaParts.append("隐私隔离") }
        metaLabel.text = metaParts.joined(separator: " · ")

        updateProgress(group)

        toggleAllButton.isHidden = group.allCompleted
        if !group.allCompleted {
            let sym = group.hasActive ? "pause.circle.fill" : "arrow.clockwise.circle.fill"
            toggleAllButton.setImage(
                MarcoSymbols.image(sym, pointSize: 22, weight: .medium, hierarchicalColor: MarcoColors.accentTint),
                for: .normal
            )
            toggleAllButton.accessibilityLabel = group.hasActive ? "全部暂停" : "全部继续"
        }

        chevronView.transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity

        imageToken?.cancel()
        imageToken = nil

        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: group.poster,
            headers: headers,
            isPrivate: group.isPrivate,
            title: group.title
        ) {
            posterImageView.image = cached
            return
        }

        posterImageView.image = PosterImageLoader.makeStudioPlaceholder(
            title: group.title,
            subtitle: group.siteName,
            seed: group.key,
            aspectRatio: 2.0 / 3.0,
            includeText: false
        )
        if !group.poster.isEmpty || !group.title.isEmpty {
            imageToken = PosterImageLoader.shared.loadImage(
                urlString: group.poster,
                headers: headers,
                isPrivate: group.isPrivate,
                title: group.title
            ) { [weak self] img in
                guard let self = self, let img = img else { return }
                self.posterImageView.image = img
            }
        }
    }

    @objc private func handleToggleAll() {
        MarcoHaptics.selection()
        onToggleAll?()
    }

    @objc private func handleDeleteAll() {
        MarcoHaptics.warning()
        onDeleteAll?()
    }
}

private final class DownloadEpisodeRowCell: UICollectionViewCell {
    static let reuseIdentifier = "DownloadEpisodeRowCell"

    private let card = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let actionButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    var onActionTapped: (() -> Void)?
    var onDeleteTapped: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = MarcoColors.elevatedSurface
        card.applyContinuousCorners(12)
        card.applyHairlineBorder()
        contentView.addSubview(card)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.font = MarcoTypography.cardTitle
        titleLabel.textColor = MarcoColors.primaryText

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = MarcoTypography.caption
        subtitleLabel.textColor = MarcoColors.secondaryText

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.progressTintColor = MarcoColors.accentTint
        progressBar.trackTintColor = MarcoColors.subtleFill

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.titleLabel?.font = MarcoTypography.badge
        actionButton.setTitleColor(MarcoColors.accentTint, for: .normal)
        actionButton.backgroundColor = MarcoColors.accentTint.withAlphaComponent(0.12)
        actionButton.applyContinuousCorners(8)
        actionButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.addTarget(self, action: #selector(handleAction), for: .touchUpInside)

        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(
            MarcoSymbols.image("trash", pointSize: 13.5, weight: .medium, hierarchicalColor: MarcoColors.destructive),
            for: .normal
        )
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)

        card.addSubview(titleLabel)
        card.addSubview(subtitleLabel)
        card.addSubview(progressBar)
        card.addSubview(actionButton)
        card.addSubview(deleteButton)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            deleteButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
            deleteButton.heightAnchor.constraint(equalToConstant: 44),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            actionButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -6),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -8),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -8),

            progressBar.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 7),
            progressBar.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -10),
            progressBar.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
    }

    func configure(task: DownloadTask) {
        titleLabel.text = task.episodeName.isEmpty ? task.title : task.episodeName
        let pct = Int((min(max(task.progress, 0), 1) * 100).rounded())
        progressBar.setProgress(Float(min(max(task.progress, 0), 1)), animated: false)
        progressBar.progressTintColor = task.status == .completed
            ? MarcoColors.success
            : (task.status == .failed ? MarcoColors.destructive : MarcoColors.accentTint)

        subtitleLabel.numberOfLines = task.status == .failed ? 0 : 2
        subtitleLabel.textColor = task.status == .failed ? .systemRed : .secondaryLabel
        let received = ByteCountFormatter.string(fromByteCount: task.receivedBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: task.totalBytes, countStyle: .file)
        var sizeSuffix = task.receivedBytes > 0 ? " · \(received)" : ""
        if task.status == .downloading && task.totalBytes > 0 { sizeSuffix += " / \(total)" }

        let statusText: String
        let buttonTitle: String
        switch task.status {
        case .completed:
            statusText = "已完成\(sizeSuffix)"
            buttonTitle = "离线播放"
        case .downloading:
            statusText = task.receivedBytes == 0 && pct == 0 ? "正在连接下载源…" : "下载中 \(pct)%\(sizeSuffix)"
            buttonTitle = "暂停"
        case .queued:
            statusText = "排队等待中"
            buttonTitle = "暂停"
        case .paused:
            statusText = "已暂停 \(pct)%"
            buttonTitle = "继续"
        case .failed:
            statusText = task.error.isEmpty ? "下载失败" : task.error
            buttonTitle = "重试"
        }
        subtitleLabel.text = statusText
        actionButton.setTitle(buttonTitle, for: .normal)
    }

    @objc private func handleAction() {
        MarcoHaptics.selection()
        onActionTapped?()
    }

    @objc private func handleDelete() {
        MarcoHaptics.warning()
        onDeleteTapped?()
    }
}

// MARK: - Android-Mobile Parity Unified Favorites & Watch History Hub ("收藏与历史")

public class FavoritesHistoryHubViewController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate {

    public enum Segment: Int {
        case favorites = 0
        case history = 1
    }

    private enum HubSection: Int, Hashable {
        case gallery = 0
        case collection = 1
    }

    private enum HubItem: Hashable {
        case galleryStage(Segment)
        case stackDeck(Segment)
        case favorite(FavoriteItem, mode: LibraryCollectionLayoutMode)
        case history(WatchHistoryItem, mode: LibraryCollectionLayoutMode)
    }

    private final class PendingPruneFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var armed = false

        func set(_ value: Bool) {
            lock.lock()
            armed = value
            lock.unlock()
        }

        func take() -> Bool {
            lock.lock()
            let wasArmed = armed
            armed = false
            lock.unlock()
            return wasArmed
        }
    }

    fileprivate let store: AppStateStore
    private nonisolated let storageForCleanup: IOSStorageManager
    private nonisolated let pendingJournalPrune = PendingPruneFlag()
    private var activeSegment: Segment
    private var activeLayoutMode: LibraryCollectionLayoutMode = .cards
    private var stackSpreadPermille: Int = 460
    private var favoriteItems: [FavoriteItem] = []
    private var historyItems: [WatchHistoryItem] = []
    private var galleryEntries: [HubGalleryEntry] = []
    private var focusedFavoritesIndex: Int = 0
    private var focusedHistoryIndex: Int = 0

    private let leftBrowserContainer = UIView()
    private let ambientBackdropView = HubAmbientGlowBackdropView()
    private var hubHeaderTop: NSLayoutConstraint!
    private let segmentedHeaderContainer = MarcoGlassContainerView(spacing: 10)
    private let floatingBackGlass = MarcoGlassSurfaceView(style: .capsule, cornerRadius: 22, isInteractive: true)
    private let floatingBackButton = UIButton(type: .system)
    private let segmentedBar = MarcoGlassSegmentedBar(titles: ["收藏", "历史"], trackStyle: .floatingCapsule)
    private let floatingActionGlass = MarcoGlassSurfaceView(style: .capsule, cornerRadius: 22, isInteractive: true)
    private let floatingActionButton = UIButton(type: .system)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<HubSection, HubItem>!

    private let splitDividerView = UIView()
    private let rightDetailContainer = UIView()
    private let rightPlaceholderView = makeLibraryEmptyStateView(
        symbol: "rectangle.split.2x1",
        title: "选择影片查看详情",
        subtitle: "在左侧切换「收藏」或「历史」，轻点收藏可同屏浏览详情，轻点历史立即回原站点线路续播。"
    )
    private var embeddedDetailNav: UINavigationController?
    private var isSplitLayoutActive: Bool = false
    private var leftPaneFullWidthConstraint: NSLayoutConstraint?
    private var leftPaneSplitWidthConstraint: NSLayoutConstraint?
    private var splitPaneActiveConstraints: [NSLayoutConstraint] = []

    private var needsDataRefresh = false
    private var hasLoadedInitialData = false
    private var isPerformingLocalReorder = false
    private weak var activeLiftedCardOverlay: HubInPlaceLiftedCardOverlayView?

    private let undoToastGlass = MarcoGlassSurfaceView(style: .chrome, cornerRadius: MarcoRadii.card)
    private let undoToastLabel = UILabel()
    private let undoToastButton = UIButton(type: .system)
    private var lastDeletedHistory: (item: WatchHistoryItem, wasPrivate: Bool)?
    private var undoHideTask: Task<Void, Never>?
    private var networkObserver: NSObjectProtocol?
    private var artworkResolveObserver: NSObjectProtocol?
    private var cachedCardSubtitleMode: String = "remarks"
    private var cachedSiteDisplayNames: [String: String] = [:]

    public var currentSegmentForTesting: Segment { activeSegment }
    public var currentLayoutModeForTesting: LibraryCollectionLayoutMode { activeLayoutMode }
    public var segmentedBarFrameForTesting: CGRect { segmentedBar.frame }
    public var segmentedHeaderFrameForTesting: CGRect { segmentedHeaderContainer.frame }
    public var collectionViewFrameForTesting: CGRect { collectionView?.frame ?? .zero }
    public var galleryFocusedIndexForTesting: Int {
        activeSegment == .favorites ? focusedFavoritesIndex : focusedHistoryIndex
    }

    public func setLayoutModeForTesting(_ mode: LibraryCollectionLayoutMode) {
        applyLayoutModeChange(mode, animated: false)
    }

    public func setGalleryFocusedIndexForTesting(_ index: Int) {
        let count = activeSegment == .favorites ? favoriteItems.count : historyItems.count
        guard count > 0 else { return }
        let clamped = min(max(index, 0), count - 1)
        if activeSegment == .favorites {
            focusedFavoritesIndex = clamped
        } else {
            focusedHistoryIndex = clamped
        }
        if let stageCell = visibleGalleryStageCell() {
            stageCell.selectGalleryIndex(clamped, animated: false)
        }
    }

    public init(store: AppStateStore = .shared, initialSegment: Segment = .favorites) {
        self.store = store
        self.storageForCleanup = store.storage
        self.activeSegment = initialSegment
        self.activeLayoutMode = LibraryCollectionLayoutMode.fromStored(store.storage.libraryCollectionLayoutMode())
        self.stackSpreadPermille = store.storage.favoritesStackSpreadPermille()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        undoHideTask?.cancel()
        if pendingJournalPrune.take() {
            storageForCleanup.pruneViewingJournal()
        }
        if let observer = networkObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = artworkResolveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = MarcoColors.canvasBackground

        setupSplitContainersAndHeader()
        setupCollectionView()
        leftBrowserContainer.bringSubviewToFront(segmentedHeaderContainer)
        setupUndoToastBar()
        configureDataSource()
        segmentedBar.setSelectedIndex(activeSegment.rawValue, animated: false)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoStateDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handlePrivacyChanged), name: .marcoPrivacyDidChange, object: nil)
        networkObserver = nc.addObserver(
            forName: .marcoNetworkEnvironmentDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadVisibleArtworkIfNeeded(force: true)
            }
        }
        artworkResolveObserver = nc.addObserver(
            forName: .marcoPosterArtworkDidResolve,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isViewLoaded, self.view.window != nil else { return }
                self.reloadVisibleArtworkIfNeeded()
            }
        }

        hasLoadedInitialData = true
        needsDataRefresh = false
        updateSplitPaneGeometry(animated: false)
        reloadHubData(animated: false)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let nav = navigationController {
            nav.setNavigationBarHidden(true, animated: animated)
            MarcoInteractivePopCoordinator.install(on: nav)
            MarcoInteractivePopCoordinator.ensureActive(on: nav)
        }
        updateFloatingBackButtonVisibility()
        updateSplitPaneGeometry(animated: false)
        let persistedMode = LibraryCollectionLayoutMode.fromStored(store.storage.libraryCollectionLayoutMode())
        let persistedSpread = store.storage.favoritesStackSpreadPermille()
        if persistedMode != activeLayoutMode || persistedSpread != stackSpreadPermille {
            activeLayoutMode = persistedMode
            stackSpreadPermille = persistedSpread
            needsDataRefresh = true
        }
        if needsDataRefresh || !hasLoadedInitialData {
            hasLoadedInitialData = true
            needsDataRefresh = false
            reloadHubData(animated: false)
        }
        reloadVisibleArtworkIfNeeded()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dismissLiftedCardOverlayImmediately()
        if isMovingFromParent || isBeingDismissed {
            undoHideTask?.cancel()
            finalizePendingHistoryDeleteIfNeeded()
            lastDeletedHistory = nil
        }
    }

    public override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        dismissLiftedCardOverlayImmediately()
    }

    public override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        positionHubHeader()
        collectionView?.collectionViewLayout.invalidateLayout()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionHubHeader()
        updateSplitPaneGeometry(animated: false)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded else { return }
        if previousTraitCollection?.horizontalSizeClass != traitCollection.horizontalSizeClass {
            updateSplitPaneGeometry(animated: true)
            collectionView?.collectionViewLayout.invalidateLayout()
        }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateNavigationHeaderActions()
        }
    }

    public func selectHubSegment(_ segment: Segment, animated: Bool = true) {
        let changed = activeSegment != segment
        activeSegment = segment
        if isViewLoaded {
            segmentedBar.setSelectedIndex(segment.rawValue, animated: animated)
            if changed {
                dismissLiftedCardOverlayImmediately()
                reloadHubData(animated: animated)
            }
        }
    }

    private func dismissLiftedCardOverlayImmediately() {
        guard let overlay = activeLiftedCardOverlay else { return }
        activeLiftedCardOverlay = nil
        overlay.dismissImmediately()
    }

    @objc private func handleFloatingBackTapped() {
        MarcoHaptics.selection()
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else if presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    @objc private func handleFloatingContextActionTapped() {
        guard activeSegment == .favorites else { return }
        MarcoHaptics.selection()
        openSeriesCalendar()
    }

    private func updateFloatingBackButtonVisibility() {
        let canPop = (navigationController?.viewControllers.count ?? 0) > 1
        let canDismiss = (presentingViewController != nil) && ((navigationController?.viewControllers.first === self) || navigationController == nil)
        floatingBackGlass.isHidden = !(canPop || canDismiss)
        let backInk: UIColor = .label
        floatingBackButton.accessibilityLabel = canPop ? "返回" : "关闭"
        floatingBackButton.tintColor = backInk
        floatingBackButton.setImage(
            MarcoSymbols.image(canPop ? "chevron.backward" : "xmark", pointSize: 17, weight: .semibold, hierarchicalColor: backInk),
            for: .normal
        )
    }

    // MARK: - Layout & Split Pane Setup

    // The root tab reserves a second row for its editorial bar. The pushed hub
    // has no such bar, including when UIKit still reports that inherited inset.
    private func positionHubHeader() {
        guard let hubHeaderTop else { return }
        let top: CGFloat
        if let window = view.window {
            let local = view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
            top = max(0, local.minY)
        } else {
            top = max(0, view.safeAreaInsets.top - (navigationController?.additionalSafeAreaInsets.top ?? 0))
        }
        if abs(hubHeaderTop.constant - (top + 4)) > 0.5 {
            hubHeaderTop.constant = top + 4
        }
    }

    private func setupSplitContainersAndHeader() {
        leftBrowserContainer.translatesAutoresizingMaskIntoConstraints = false
        leftBrowserContainer.backgroundColor = .clear
        leftBrowserContainer.clipsToBounds = true
        view.addSubview(leftBrowserContainer)

        ambientBackdropView.translatesAutoresizingMaskIntoConstraints = false
        leftBrowserContainer.addSubview(ambientBackdropView)

        splitDividerView.translatesAutoresizingMaskIntoConstraints = false
        splitDividerView.backgroundColor = MarcoColors.separator
        splitDividerView.isHidden = true
        view.addSubview(splitDividerView)

        rightDetailContainer.translatesAutoresizingMaskIntoConstraints = false
        rightDetailContainer.backgroundColor = MarcoColors.canvasBackground
        rightDetailContainer.isHidden = true
        view.addSubview(rightDetailContainer)

        rightPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        rightDetailContainer.addSubview(rightPlaceholderView)

        segmentedHeaderContainer.translatesAutoresizingMaskIntoConstraints = false
        segmentedHeaderContainer.backgroundColor = .clear
        segmentedHeaderContainer.setContentHuggingPriority(.required, for: .vertical)
        segmentedHeaderContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        leftBrowserContainer.addSubview(segmentedHeaderContainer)

        floatingBackGlass.translatesAutoresizingMaskIntoConstraints = false
        segmentedHeaderContainer.contentView.addSubview(floatingBackGlass)

        floatingBackButton.translatesAutoresizingMaskIntoConstraints = false
        floatingBackButton.tintColor = MarcoColors.primaryText
        floatingBackButton.accessibilityLabel = "返回"
        floatingBackButton.accessibilityIdentifier = "marco.library.hub_back"
        floatingBackButton.addTarget(self, action: #selector(handleFloatingBackTapped), for: .touchUpInside)
        floatingBackGlass.contentView.addSubview(floatingBackButton)

        segmentedBar.translatesAutoresizingMaskIntoConstraints = false
        segmentedBar.accessibilityIdentifier = "marco.library.hub_segmented_bar"
        segmentedBar.onSelectionChanged = { [weak self] idx in
            guard let self = self, let next = Segment(rawValue: idx) else { return }
            self.dismissLiftedCardOverlayImmediately()
            self.activeSegment = next
            self.finalizePendingHistoryDeleteIfNeeded()
            self.lastDeletedHistory = nil
            self.hideUndoToast()
            self.reloadHubData(animated: true)
        }
        segmentedHeaderContainer.contentView.addSubview(segmentedBar)

        floatingActionGlass.translatesAutoresizingMaskIntoConstraints = false
        segmentedHeaderContainer.contentView.addSubview(floatingActionGlass)

        floatingActionButton.translatesAutoresizingMaskIntoConstraints = false
        floatingActionButton.tintColor = MarcoColors.primaryText
        floatingActionButton.addTarget(self, action: #selector(handleFloatingContextActionTapped), for: .touchUpInside)
        floatingActionGlass.contentView.addSubview(floatingActionButton)

        let fullW = leftBrowserContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let splitW = leftBrowserContainer.widthAnchor.constraint(equalToConstant: 380)
        leftPaneFullWidthConstraint = fullW
        leftPaneSplitWidthConstraint = splitW

        let guide = view.safeAreaLayoutGuide
        splitPaneActiveConstraints = [
            splitDividerView.topAnchor.constraint(equalTo: view.topAnchor),
            splitDividerView.leadingAnchor.constraint(equalTo: leftBrowserContainer.trailingAnchor),
            splitDividerView.widthAnchor.constraint(equalToConstant: 1.0 / max(UIScreen.main.scale, 1.0)),
            splitDividerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            rightDetailContainer.topAnchor.constraint(equalTo: guide.topAnchor),
            rightDetailContainer.leadingAnchor.constraint(equalTo: splitDividerView.trailingAnchor),
            rightDetailContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rightDetailContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            rightPlaceholderView.topAnchor.constraint(equalTo: rightDetailContainer.topAnchor),
            rightPlaceholderView.leadingAnchor.constraint(equalTo: rightDetailContainer.leadingAnchor),
            rightPlaceholderView.trailingAnchor.constraint(equalTo: rightDetailContainer.trailingAnchor),
            rightPlaceholderView.bottomAnchor.constraint(equalTo: rightDetailContainer.bottomAnchor),
        ]

        hubHeaderTop = segmentedHeaderContainer.topAnchor.constraint(equalTo: view.topAnchor)
        positionHubHeader()
        let hostContent = segmentedHeaderContainer.contentView
        let barLead = segmentedBar.leadingAnchor.constraint(greaterThanOrEqualTo: floatingBackGlass.trailingAnchor, constant: 10)
        barLead.priority = UILayoutPriority(999)
        let barTrail = segmentedBar.trailingAnchor.constraint(lessThanOrEqualTo: floatingActionGlass.leadingAnchor, constant: -10)
        barTrail.priority = UILayoutPriority(999)
        let preferredBarW = segmentedBar.widthAnchor.constraint(equalToConstant: 214)
        preferredBarW.priority = .defaultHigh

        NSLayoutConstraint.activate([
            leftBrowserContainer.topAnchor.constraint(equalTo: view.topAnchor),
            leftBrowserContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            leftBrowserContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            fullW,

            ambientBackdropView.topAnchor.constraint(equalTo: leftBrowserContainer.topAnchor),
            ambientBackdropView.leadingAnchor.constraint(equalTo: leftBrowserContainer.leadingAnchor),
            ambientBackdropView.trailingAnchor.constraint(equalTo: leftBrowserContainer.trailingAnchor),
            ambientBackdropView.heightAnchor.constraint(equalToConstant: 620),

            hubHeaderTop,
            segmentedHeaderContainer.leadingAnchor.constraint(equalTo: leftBrowserContainer.safeAreaLayoutGuide.leadingAnchor),
            segmentedHeaderContainer.trailingAnchor.constraint(equalTo: leftBrowserContainer.safeAreaLayoutGuide.trailingAnchor),
            segmentedHeaderContainer.heightAnchor.constraint(equalToConstant: 44),

            floatingBackGlass.leadingAnchor.constraint(equalTo: hostContent.leadingAnchor, constant: 16),
            floatingBackGlass.centerYAnchor.constraint(equalTo: hostContent.centerYAnchor),
            floatingBackGlass.widthAnchor.constraint(equalToConstant: 44),
            floatingBackGlass.heightAnchor.constraint(equalToConstant: 44),

            floatingBackButton.topAnchor.constraint(equalTo: floatingBackGlass.contentView.topAnchor),
            floatingBackButton.leadingAnchor.constraint(equalTo: floatingBackGlass.contentView.leadingAnchor),
            floatingBackButton.trailingAnchor.constraint(equalTo: floatingBackGlass.contentView.trailingAnchor),
            floatingBackButton.bottomAnchor.constraint(equalTo: floatingBackGlass.contentView.bottomAnchor),

            segmentedBar.centerYAnchor.constraint(equalTo: hostContent.centerYAnchor),
            segmentedBar.heightAnchor.constraint(equalToConstant: MarcoGlassSegmentedBar.preferredHeight),
            segmentedBar.centerXAnchor.constraint(equalTo: hostContent.centerXAnchor),
            segmentedBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 128),
            segmentedBar.widthAnchor.constraint(lessThanOrEqualToConstant: 248),
            preferredBarW,
            barLead,
            barTrail,

            floatingActionGlass.trailingAnchor.constraint(equalTo: hostContent.trailingAnchor, constant: -16),
            floatingActionGlass.centerYAnchor.constraint(equalTo: hostContent.centerYAnchor),
            floatingActionGlass.widthAnchor.constraint(equalToConstant: 44),
            floatingActionGlass.heightAnchor.constraint(equalToConstant: 44),

            floatingActionButton.topAnchor.constraint(equalTo: floatingActionGlass.contentView.topAnchor),
            floatingActionButton.leadingAnchor.constraint(equalTo: floatingActionGlass.contentView.leadingAnchor),
            floatingActionButton.trailingAnchor.constraint(equalTo: floatingActionGlass.contentView.trailingAnchor),
            floatingActionButton.bottomAnchor.constraint(equalTo: floatingActionGlass.contentView.bottomAnchor),
        ])
        updateFloatingBackButtonVisibility()
    }

    private func updateSplitPaneGeometry(animated: Bool) {
        let totalW = view.bounds.width
        guard totalW > 0 else { return }
        let wantSplit = traitCollection.horizontalSizeClass == .regular && totalW >= 740
        let targetLeftW = min(440, max(320, (totalW * 0.38).rounded()))

        let modeChanged = (wantSplit != isSplitLayoutActive)
        let widthChanged = wantSplit && abs((leftPaneSplitWidthConstraint?.constant ?? 0) - targetLeftW) > 1.0
        guard modeChanged || widthChanged else { return }

        if !wantSplit && modeChanged {
            clearInlineDetailPane()
        }
        isSplitLayoutActive = wantSplit
        let applyChanges = {
            if wantSplit {
                self.leftPaneFullWidthConstraint?.isActive = false
                self.leftPaneSplitWidthConstraint?.constant = targetLeftW
                self.leftPaneSplitWidthConstraint?.isActive = true
                NSLayoutConstraint.activate(self.splitPaneActiveConstraints)
                self.splitDividerView.isHidden = false
                self.rightDetailContainer.isHidden = false
            } else {
                NSLayoutConstraint.deactivate(self.splitPaneActiveConstraints)
                self.leftPaneSplitWidthConstraint?.isActive = false
                self.leftPaneFullWidthConstraint?.isActive = true
                self.splitDividerView.isHidden = true
                self.rightDetailContainer.isHidden = true
            }
            self.collectionView?.collectionViewLayout.invalidateLayout()
            if animated && self.view.window != nil {
                self.view.layoutIfNeeded()
            }
        }

        if animated && view.window != nil {
            MarcoMotion.animateSpring(duration: 0.42, dampingRatio: 0.86, animations: applyChanges)
        } else {
            applyChanges()
        }
    }

    private func mountInlineDetailInSplitPane(_ detail: VideoDetailViewController) {
        if let oldNav = embeddedDetailNav {
            oldNav.willMove(toParent: nil)
            oldNav.view.removeFromSuperview()
            oldNav.removeFromParent()
            embeddedDetailNav = nil
        }

        detail.onInlineSplitClose = { [weak self] in
            self?.clearInlineDetailPane()
        }
        detail.outerPlaybackNavigationProvider = { [weak self] in
            self?.navigationController
        }

        let childNav = UINavigationController(rootViewController: detail)
        addChild(childNav)
        childNav.view.translatesAutoresizingMaskIntoConstraints = false
        childNav.view.alpha = 0
        rightDetailContainer.addSubview(childNav.view)
        NSLayoutConstraint.activate([
            childNav.view.topAnchor.constraint(equalTo: rightDetailContainer.topAnchor),
            childNav.view.leadingAnchor.constraint(equalTo: rightDetailContainer.leadingAnchor),
            childNav.view.trailingAnchor.constraint(equalTo: rightDetailContainer.trailingAnchor),
            childNav.view.bottomAnchor.constraint(equalTo: rightDetailContainer.bottomAnchor),
        ])
        childNav.didMove(toParent: self)
        embeddedDetailNav = childNav
        rightPlaceholderView.isHidden = true

        MarcoMotion.animateBezier(duration: 0.24, curve: MarcoMotion.snappyControlPoints) {
            childNav.view.alpha = 1
        }
    }

    private func clearInlineDetailPane() {
        guard let oldNav = embeddedDetailNav else { return }
        oldNav.willMove(toParent: nil)
        oldNav.view.removeFromSuperview()
        oldNav.removeFromParent()
        embeddedDetailNav = nil
        rightPlaceholderView.isHidden = false
    }

    // MARK: - 2-Section Compositional Layout (Top CoverFlow Stage + Bottom 4-Mode Collection)

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIdx, env in
            guard let self = self else { return nil }
            let containerW = env.container.effectiveContentSize.width
            let isSplitLeft = self.isSplitLayoutActive
            let margin: CGFloat = isSplitLeft ? 16 : MarcoSpacing.horizontalMargin(for: env.traitCollection)
            let availW = max(containerW - margin * 2, 240)

            if sectionIdx == HubSection.gallery.rawValue {
                let isEmpty = self.activeSegment == .favorites ? self.favoriteItems.isEmpty : self.historyItems.isEmpty
                let stageH = HubCoverFlowMetrics.stageHeight(
                    forWidth: containerW,
                    isHistory: self.activeSegment == .history,
                    isEmpty: isEmpty
                )
                let item = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(stageH))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(stageH)),
                    subitems: [item]
                )
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
                return sec
            }

            let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(54)),
                elementKind: HubCollectionHeaderView.elementKind,
                alignment: .top
            )

            let activeCount = self.activeSegment == .favorites ? self.favoriteItems.count : self.historyItems.count
            if activeCount == 0 {
                let dummy = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(1))
                )
                let grp = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(1)),
                    subitems: [dummy]
                )
                let sec = NSCollectionLayoutSection(group: grp)
                sec.boundarySupplementaryItems = [headerItem]
                sec.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: margin, bottom: 24, trailing: margin)
                return sec
            }

            switch self.activeLayoutMode {
            case .cards:
                let cols = (!isSplitLeft && availW >= 620) ? 2 : 1
                let spacing: CGFloat = 14
                let colW = (availW - spacing * CGFloat(cols - 1)) / CGFloat(cols)
                let itemH: CGFloat
                if self.activeSegment == .favorites {
                    itemH = (colW / 1.58).rounded()
                } else {
                    itemH = 112
                }
                let item = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / CGFloat(cols)), heightDimension: .absolute(itemH))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(itemH)),
                    subitem: item,
                    count: cols
                )
                group.interItemSpacing = .fixed(spacing)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 14
                sec.boundarySupplementaryItems = [headerItem]
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: margin, bottom: 32, trailing: margin)
                return sec

            case .rows:
                let rowH: CGFloat = 94
                let item = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(rowH))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(rowH)),
                    subitems: [item]
                )
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 0
                sec.boundarySupplementaryItems = [headerItem]
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: margin, bottom: 32, trailing: margin)
                return sec

            case .grid:
                let cols: Int
                if isSplitLeft {
                    cols = availW >= 340 ? 3 : 2
                } else if availW < 420 {
                    cols = 3
                } else if availW < 600 {
                    cols = 4
                } else if availW < 860 {
                    cols = 5
                } else if availW < 1120 {
                    cols = 6
                } else {
                    cols = 7
                }
                let spacing: CGFloat = availW >= 600 ? 14 : 11
                let itemW = (availW - spacing * CGFloat(cols - 1)) / CGFloat(cols)
                let extraCaptionH: CGFloat = self.activeSegment == .favorites ? 60 : 48
                let itemH = (itemW * 1.5 + extraCaptionH).rounded()
                let item = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / CGFloat(cols)), heightDimension: .absolute(itemH))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(itemH)),
                    subitem: item,
                    count: cols
                )
                group.interItemSpacing = .fixed(spacing)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 16
                sec.boundarySupplementaryItems = [headerItem]
                sec.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: margin, bottom: 32, trailing: margin)
                return sec

            case .stack:
                let geom = HubStackDeckMetrics.geometry(
                    containerWidth: availW,
                    itemCount: activeCount,
                    spreadPermille: self.stackSpreadPermille
                )
                let item = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(geom.totalHeight))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(geom.totalHeight)),
                    subitems: [item]
                )
                let sec = NSCollectionLayoutSection(group: group)
                sec.boundarySupplementaryItems = [headerItem]
                sec.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: margin, bottom: 36, trailing: margin)
                return sec
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.clipsToBounds = true
        collectionView.accessibilityIdentifier = "marco.library.hub_collection"
        collectionView.register(HubCoverFlowStageCell.self, forCellWithReuseIdentifier: HubCoverFlowStageCell.reuseIdentifier)
        collectionView.register(HubFavoritePostcardCell.self, forCellWithReuseIdentifier: HubFavoritePostcardCell.reuseIdentifier)
        collectionView.register(HubHistoryCinemaCardCell.self, forCellWithReuseIdentifier: HubHistoryCinemaCardCell.reuseIdentifier)
        collectionView.register(HubDetailRowCell.self, forCellWithReuseIdentifier: HubDetailRowCell.reuseIdentifier)
        collectionView.register(HubPinchableCardStackCell.self, forCellWithReuseIdentifier: HubPinchableCardStackCell.reuseIdentifier)
        collectionView.register(PosterCardCell.self, forCellWithReuseIdentifier: PosterCardCell.reuseIdentifier)
        collectionView.register(HistoryPosterWallCell.self, forCellWithReuseIdentifier: HistoryPosterWallCell.reuseIdentifier)
        collectionView.register(
            HubCollectionHeaderView.self,
            forSupplementaryViewOfKind: HubCollectionHeaderView.elementKind,
            withReuseIdentifier: HubCollectionHeaderView.reuseIdentifier
        )
        leftBrowserContainer.addSubview(collectionView)

        let cvBottom = collectionView.bottomAnchor.constraint(equalTo: leftBrowserContainer.bottomAnchor)
        cvBottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: segmentedHeaderContainer.bottomAnchor, constant: 4),
            collectionView.leadingAnchor.constraint(equalTo: leftBrowserContainer.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: leftBrowserContainer.trailingAnchor),
            cvBottom,
        ])
    }

    private func setupUndoToastBar() {
        undoToastGlass.translatesAutoresizingMaskIntoConstraints = false
        undoToastGlass.isHidden = true
        undoToastGlass.alpha = 0
        view.addSubview(undoToastGlass)

        undoToastLabel.translatesAutoresizingMaskIntoConstraints = false
        undoToastLabel.font = MarcoTypography.cardTitle
        undoToastLabel.textColor = MarcoColors.primaryText
        undoToastLabel.numberOfLines = 1
        undoToastGlass.contentView.addSubview(undoToastLabel)

        undoToastButton.translatesAutoresizingMaskIntoConstraints = false
        undoToastButton.setTitle("撤销删除", for: .normal)
        undoToastButton.titleLabel?.font = MarcoTypography.bodySemibold
        undoToastButton.setTitleColor(MarcoColors.accentTint, for: .normal)
        undoToastButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        undoToastButton.addTarget(self, action: #selector(handleUndoDelete), for: .touchUpInside)
        undoToastGlass.contentView.addSubview(undoToastButton)

        let guide = view.safeAreaLayoutGuide
        let centerToast = undoToastGlass.centerXAnchor.constraint(equalTo: leftBrowserContainer.centerXAnchor)
        centerToast.priority = .defaultHigh
        let toastLeadSafe = undoToastGlass.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16)
        toastLeadSafe.priority = UILayoutPriority(999)
        let toastTrailLeft = undoToastGlass.trailingAnchor.constraint(lessThanOrEqualTo: leftBrowserContainer.trailingAnchor, constant: -16)
        toastTrailLeft.priority = UILayoutPriority(999)
        let toastTrailSafe = undoToastGlass.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -16)
        toastTrailSafe.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            centerToast,
            toastLeadSafe,
            toastTrailLeft,
            toastTrailSafe,
            undoToastGlass.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            undoToastGlass.heightAnchor.constraint(equalToConstant: 48),
            undoToastGlass.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),

            undoToastLabel.leadingAnchor.constraint(equalTo: undoToastGlass.contentView.leadingAnchor, constant: 16),
            undoToastLabel.centerYAnchor.constraint(equalTo: undoToastGlass.contentView.centerYAnchor),
            undoToastLabel.trailingAnchor.constraint(lessThanOrEqualTo: undoToastButton.leadingAnchor, constant: -12),

            undoToastButton.trailingAnchor.constraint(equalTo: undoToastGlass.contentView.trailingAnchor, constant: -16),
            undoToastButton.centerYAnchor.constraint(equalTo: undoToastGlass.contentView.centerYAnchor),
        ])
    }

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<HubSection, HubItem>(collectionView: collectionView) { [weak self] cv, ip, item in
            guard let self = self else { return nil }
            switch item {
            case .galleryStage:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: HubCoverFlowStageCell.reuseIdentifier, for: ip) as! HubCoverFlowStageCell
                self.bindGalleryStageCell(cell)
                return cell

            case .stackDeck:
                let cell = cv.dequeueReusableCell(withReuseIdentifier: HubPinchableCardStackCell.reuseIdentifier, for: ip) as! HubPinchableCardStackCell
                self.bindPinchableStackCell(cell)
                return cell

            case .favorite(let fav, let mode):
                let isPriv = self.store.isPrivacySpaceUnlocked || self.store.config.isPrivateSiteKey(fav.site)
                let headers = self.store.headers(forSiteKey: fav.site)
                switch mode {
                case .cards:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: HubFavoritePostcardCell.reuseIdentifier, for: ip) as! HubFavoritePostcardCell
                    cell.configure(
                        item: fav,
                        siteSubtitle: self.resolvedSiteDisplayName(forSiteKey: fav.site, fallback: fav.remarks),
                        headers: headers,
                        isPrivate: isPriv
                    )
                    cell.onUnfavorite = { [weak self] in
                        self?.removeFavorite(fav)
                    }
                    return cell

                case .rows:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: HubDetailRowCell.reuseIdentifier, for: ip) as! HubDetailRowCell
                    let styleName = FavoritePostcardStyle.forFavoriteKey(fav.key).displayName
                    let siteText = self.resolvedSiteDisplayName(forSiteKey: fav.site, fallback: fav.remarks)
                    let sub = siteText.isEmpty ? styleName : "\(siteText)  ·  \(styleName)"
                    let total = self.favoriteItems.count
                    cell.configure(
                        key: fav.key,
                        title: fav.title,
                        subtitle: sub,
                        posterURL: fav.poster,
                        headers: headers,
                        isPrivate: isPriv,
                        isFavorite: true,
                        isFirst: ip.item == 0,
                        isLast: ip.item >= max(0, total - 1)
                    )
                    cell.onTrailingAction = { [weak self] in
                        self?.removeFavorite(fav)
                    }
                    return cell

                case .grid, .stack:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: PosterCardCell.reuseIdentifier, for: ip) as! PosterCardCell
                    cell.configure(with: PosterCardModel(
                        id: fav.key,
                        title: fav.title,
                        subtitle: self.subtitleText(for: fav, mode: self.cachedCardSubtitleMode),
                        badge: self.store.isPrivacySpaceUnlocked && isPriv ? "私密" : nil,
                        posterURL: fav.poster,
                        headers: headers,
                        isPrivate: isPriv
                    ))
                    return cell
                }

            case .history(let hist, let mode):
                let isPriv = self.store.isPrivacySpaceUnlocked || self.store.config.isPrivateSiteKey(hist.site)
                let headers = self.store.headers(forSiteKey: hist.site)
                let siteName = self.resolvedSiteDisplayName(forSiteKey: hist.site, fallback: hist.line)
                switch mode {
                case .cards:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: HubHistoryCinemaCardCell.reuseIdentifier, for: ip) as! HubHistoryCinemaCardCell
                    cell.configure(item: hist, siteName: siteName, headers: headers, isPrivate: isPriv)
                    cell.onDelete = { [weak self] in
                        self?.deleteHistoryWithUndo(hist)
                    }
                    return cell

                case .rows:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: HubDetailRowCell.reuseIdentifier, for: ip) as! HubDetailRowCell
                    let progressSub = LibraryHubFormatters.compactRowProgressText(for: hist)
                    let sub = siteName.isEmpty ? progressSub : "\(progressSub)  ·  \(siteName)"
                    let total = self.historyItems.count
                    cell.configure(
                        key: hist.key,
                        title: hist.title,
                        subtitle: sub,
                        posterURL: hist.poster,
                        headers: headers,
                        isPrivate: isPriv,
                        isFavorite: false,
                        isFirst: ip.item == 0,
                        isLast: ip.item >= max(0, total - 1)
                    )
                    cell.onTrailingAction = { [weak self] in
                        self?.deleteHistoryWithUndo(hist)
                    }
                    return cell

                case .grid, .stack:
                    let cell = cv.dequeueReusableCell(withReuseIdentifier: HistoryPosterWallCell.reuseIdentifier, for: ip) as! HistoryPosterWallCell
                    cell.configure(item: hist, headers: headers, isPrivate: isPriv)
                    return cell
                }
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, ip in
            guard let self = self, kind == HubCollectionHeaderView.elementKind else { return nil }
            let header = cv.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: HubCollectionHeaderView.reuseIdentifier,
                for: ip
            ) as! HubCollectionHeaderView
            self.bindCollectionHeaderView(header)
            return header
        }
    }

    private func visibleGalleryStageCell() -> HubCoverFlowStageCell? {
        collectionView?.cellForItem(at: IndexPath(item: 0, section: HubSection.gallery.rawValue)) as? HubCoverFlowStageCell
    }

    private func visibleCollectionHeaderView() -> HubCollectionHeaderView? {
        collectionView?.supplementaryView(
            forElementKind: HubCollectionHeaderView.elementKind,
            at: IndexPath(item: 0, section: HubSection.collection.rawValue)
        ) as? HubCollectionHeaderView
    }

    private func bindGalleryStageCell(_ cell: HubCoverFlowStageCell) {
        let isFav = (activeSegment == .favorites)
        let preferred = isFav ? focusedFavoritesIndex : focusedHistoryIndex
        cell.onFocusedEntryChanged = { [weak self] idx, ambientColor in
            guard let self = self else { return }
            if self.activeSegment == .favorites {
                self.focusedFavoritesIndex = idx
            } else {
                self.focusedHistoryIndex = idx
            }
            self.ambientBackdropView.applyTint(ambientColor, animated: self.viewIfLoaded?.window != nil)
        }
        cell.onPrimaryAction = { [weak self] idx, srcView in
            guard let self = self else { return }
            if self.activeSegment == .favorites {
                guard idx >= 0, idx < self.favoriteItems.count else { return }
                self.openFavorite(self.favoriteItems[idx], sourceView: srcView)
            } else {
                guard idx >= 0, idx < self.historyItems.count else { return }
                self.openHistory(self.historyItems[idx], autoResume: true, sourceView: srcView)
            }
        }
        cell.onSecondaryAction = { [weak self] idx in
            guard let self = self else { return }
            if self.activeSegment == .favorites {
                guard idx >= 0, idx < self.favoriteItems.count else { return }
                self.removeFavorite(self.favoriteItems[idx])
            } else {
                guard idx >= 0, idx < self.historyItems.count else { return }
                self.deleteHistoryWithUndo(self.historyItems[idx])
            }
        }
        cell.configure(entries: galleryEntries, isFavorites: isFav, preferredIndex: preferred)
    }

    private func bindCollectionHeaderView(_ header: HubCollectionHeaderView) {
        let isFav = (activeSegment == .favorites)
        let count = isFav ? favoriteItems.count : historyItems.count
        header.configure(
            title: isFav ? "全部收藏" : "观看记录",
            count: count,
            emptyHint: isFav ? "点亮影片详情页爱心即可收集" : "开始观影后将在此展示全部记录",
            layoutMode: activeLayoutMode
        )
        header.onSelectLayoutMode = { [weak self] mode in
            self?.applyLayoutModeChange(mode, animated: true)
        }
    }

    private func bindPinchableStackCell(_ cell: HubPinchableCardStackCell) {
        cell.onSpreadPermilleChanged = { [weak self] permille, finished in
            guard let self = self else { return }
            self.stackSpreadPermille = permille
            self.collectionView.collectionViewLayout.invalidateLayout()
            if finished {
                self.store.storage.setFavoritesStackSpreadPermille(permille)
            }
        }
        cell.onSelectCardIndex = { [weak self] idx, srcView, frontNeighbor in
            self?.presentLiftedStackCardSheet(at: idx, sourceView: srcView, frontNeighborView: frontNeighbor)
        }

        let isPrivSpace = store.isPrivacySpaceUnlocked
        if activeSegment == .favorites {
            cell.configureFavorites(
                items: favoriteItems,
                spreadPermille: stackSpreadPermille,
                headersProvider: { [weak self] siteKey in self?.store.headers(forSiteKey: siteKey) ?? [:] },
                isPrivateProvider: { [weak self] siteKey in
                    isPrivSpace || (self?.store.config.isPrivateSiteKey(siteKey) ?? false)
                }
            )
        } else {
            cell.configureHistory(
                items: historyItems,
                spreadPermille: stackSpreadPermille,
                siteNameProvider: { [weak self] hist in
                    self?.resolvedSiteDisplayName(forSiteKey: hist.site, fallback: hist.line) ?? hist.line
                },
                headersProvider: { [weak self] siteKey in self?.store.headers(forSiteKey: siteKey) ?? [:] },
                isPrivateProvider: { [weak self] siteKey in
                    isPrivSpace || (self?.store.config.isPrivateSiteKey(siteKey) ?? false)
                }
            )
        }
    }

    private func applyLayoutModeChange(_ nextMode: LibraryCollectionLayoutMode, animated: Bool) {
        guard nextMode != activeLayoutMode else { return }
        dismissLiftedCardOverlayImmediately()
        activeLayoutMode = nextMode
        store.storage.setLibraryCollectionLayoutMode(nextMode.rawValue)
        visibleCollectionHeaderView().map { bindCollectionHeaderView($0) }
        collectionView.collectionViewLayout.invalidateLayout()
        applyCurrentSnapshot(animated: animated && view.window != nil)
    }

    private func presentLiftedStackCardSheet(at index: Int, sourceView: UIView, frontNeighborView: UIView? = nil) {
        guard activeLiftedCardOverlay == nil, let hostView = navigationController?.view ?? view else { return }
        let cardSize = sourceView.bounds.size.width > 10 && sourceView.bounds.size.height > 10
            ? sourceView.bounds.size
            : CGSize(width: 340, height: 218)

        if activeSegment == .favorites {
            guard index >= 0, index < favoriteItems.count else { return }
            let fav = favoriteItems[index]
            let style = FavoritePostcardStyle.forFavoriteKey(fav.key)
            let siteName = resolvedSiteDisplayName(forSiteKey: fav.site, fallback: fav.remarks)
            let subParts = [siteName, "珍藏明信片 · \(style.displayName)", "收藏于 \(LibraryHubFormatters.postcardDateStamp(fav.updated))"].filter { !$0.isEmpty }
            let headers = store.headers(forSiteKey: fav.site)
            let isPriv = store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(fav.site)

            let cached = PosterImageLoader.shared.cachedImage(
                urlString: fav.poster,
                headers: headers,
                isPrivate: isPriv,
                title: fav.title,
                maxPixelDimension: 540
            )
            let liveArtwork = (sourceView.subviews.first as? CollectiblePostcardView)?.displayedArtworkImage ?? cached
            let video = CmsVideo(id: fav.id, title: fav.title, poster: fav.poster, remarks: fav.remarks)
            let card = CollectiblePostcardView(
                frame: CGRect(origin: .zero, size: cardSize),
                style: style,
                video: video,
                posterImage: liveArtwork,
                dateStamp: LibraryHubFormatters.postcardDateStamp(fav.updated),
                showDevelopWash: false
            )
            var loadToken: PosterImageLoadToken?
            if cached == nil, (!fav.poster.isEmpty || !fav.title.isEmpty) {
                loadToken = PosterImageLoader.shared.loadImage(
                    urlString: fav.poster,
                    headers: headers,
                    isPrivate: isPriv,
                    title: fav.title,
                    maxPixelDimension: 540
                ) { [weak card] img in
                    guard let img = img else { return }
                    card?.updateArtwork(img, animated: true)
                }
            }

            let overlay = HubInPlaceLiftedCardOverlayView(
                hostView: hostView,
                sourceView: sourceView,
                frontNeighborView: frontNeighborView,
                cardView: card,
                artworkLoadToken: loadToken,
                workTitle: fav.title,
                detailSubtitle: subParts.joined(separator: "  ·  "),
                primaryTitle: "立即品鉴",
                destructiveTitle: "取消收藏",
                destructiveSymbol: "heart.slash",
                onPrimary: { [weak self, weak sourceView] in
                    self?.openFavorite(fav, sourceView: sourceView)
                },
                onDestructive: { [weak self] in
                    self?.removeFavorite(fav)
                },
                onClosed: { [weak self] in
                    self?.activeLiftedCardOverlay = nil
                }
            )
            hostView.addSubview(overlay)
            activeLiftedCardOverlay = overlay
            overlay.present()
        } else {
            guard index >= 0, index < historyItems.count else { return }
            let hist = historyItems[index]
            let siteName = resolvedSiteDisplayName(forSiteKey: hist.site, fallback: hist.line)
            let ep = LibraryHubFormatters.episodeLabel(for: hist)
            let summary = LibraryHubFormatters.progressSummary(for: hist)
            let ago = LibraryHubFormatters.relativeTimeAgo(hist.updated)
            let headers = store.headers(forSiteKey: hist.site)
            let isPriv = store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(hist.site)
            let liveArtwork = (sourceView.subviews.first as? HubStackHistoryCardView)?.displayedArtworkImage

            let card = HubStackHistoryCardView(
                frame: CGRect(origin: .zero, size: cardSize),
                item: hist,
                siteName: siteName,
                headers: headers,
                isPrivate: isPriv,
                initialImage: liveArtwork
            )

            let overlay = HubInPlaceLiftedCardOverlayView(
                hostView: hostView,
                sourceView: sourceView,
                frontNeighborView: frontNeighborView,
                cardView: card,
                artworkLoadToken: nil,
                workTitle: hist.title,
                detailSubtitle: [ep, siteName, summary, ago].filter { !$0.isEmpty }.joined(separator: "  ·  "),
                primaryTitle: "继续品鉴",
                destructiveTitle: "删除记录",
                destructiveSymbol: "trash",
                onPrimary: { [weak self, weak sourceView] in
                    self?.openHistory(hist, autoResume: true, sourceView: sourceView)
                },
                onDestructive: { [weak self] in
                    self?.deleteHistoryWithUndo(hist)
                },
                onClosed: { [weak self] in
                    self?.activeLiftedCardOverlay = nil
                }
            )
            hostView.addSubview(overlay)
            activeLiftedCardOverlay = overlay
            overlay.present()
        }
    }

    private func rebuildSiteDisplayNameIndex() {
        cachedCardSubtitleMode = store.storage.preferences().cardSubtitleMode
        var map: [String: String] = [:]
        let isPriv = store.isPrivacySpaceUnlocked
        func register(_ sites: [CmsSite]) {
            for site in sites where site.isEffectivelyPrivate == isPriv {
                let name = site.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                if map[site.key] == nil { map[site.key] = name }
                if !site.rawKey.isEmpty, map[site.rawKey] == nil { map[site.rawKey] = name }
            }
        }
        register(store.visibleAvailableSites())
        for opt in store.allSelectableDepotOptions() {
            register(store.sitesInDepotOption(opt))
        }
        register(store.config.sites)
        cachedSiteDisplayNames = map
    }

    private func resolvedSiteDisplayName(forSiteKey siteKey: String, fallback: String = "") -> String {
        if let direct = cachedSiteDisplayNames[siteKey], !direct.isEmpty {
            return direct
        }
        if let raw = CmsSite.parseScopedKey(siteKey)?.rawKey,
           let byRaw = cachedSiteDisplayNames[raw],
           !byRaw.isEmpty
        {
            return byRaw
        }
        let cleanFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanFallback.isEmpty {
            return cleanFallback
        }
        if let raw = CmsSite.parseScopedKey(siteKey)?.rawKey, !raw.isEmpty {
            return raw
        }
        return siteKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func subtitleText(for fav: FavoriteItem, mode: String) -> String? {
        let trimmedRemarks = fav.remarks.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case "none":
            return nil
        case "site":
            let resolved = resolvedSiteDisplayName(forSiteKey: fav.site, fallback: trimmedRemarks)
            return resolved.isEmpty ? nil : resolved
        default:
            return trimmedRemarks.isEmpty ? nil : trimmedRemarks
        }
    }

    private func buildGalleryEntries() -> [HubGalleryEntry] {
        let isPrivSpace = store.isPrivacySpaceUnlocked
        switch activeSegment {
        case .favorites:
            return favoriteItems.map { fav in
                let style = FavoritePostcardStyle.forFavoriteKey(fav.key)
                let siteText = resolvedSiteDisplayName(forSiteKey: fav.site, fallback: fav.remarks)
                let remarksTrim = fav.remarks.trimmingCharacters(in: .whitespacesAndNewlines)
                let meta = (!remarksTrim.isEmpty && remarksTrim != siteText) ? remarksTrim : ""
                return HubGalleryEntry(
                    key: fav.key,
                    title: fav.title,
                    subtitle: siteText,
                    metaLine: meta,
                    posterURL: fav.poster,
                    headers: store.headers(forSiteKey: fav.site),
                    isPrivate: isPrivSpace || store.config.isPrivateSiteKey(fav.site),
                    statusDotColor: LibraryHubFormatters.favoriteHeartColor,
                    statusLeadText: "已收藏",
                    statusTrailText: style.displayName,
                    progressFraction: nil,
                    progressBarColor: LibraryHubFormatters.favoriteHeartColor,
                    progressSummaryText: "",
                    primaryButtonTitle: "查看详情",
                    isFavorite: true
                )
            }

        case .history:
            return historyItems.map { hist in
                let isComplete = hist.complete
                let dotColor = isComplete
                    ? LibraryHubFormatters.historyCompleteColor
                    : LibraryHubFormatters.historyWatchingColor
                let frac: Double = isComplete
                    ? 1.0
                    : (hist.duration > 0 ? max(hist.progressFraction, hist.position > 0 ? 0.03 : 0.0) : (hist.position > 0 ? 0.10 : 0.0))
                let siteName = resolvedSiteDisplayName(forSiteKey: hist.site, fallback: hist.line)
                return HubGalleryEntry(
                    key: hist.key,
                    title: hist.title,
                    subtitle: LibraryHubFormatters.episodeLabel(for: hist),
                    metaLine: siteName,
                    posterURL: hist.poster,
                    headers: store.headers(forSiteKey: hist.site),
                    isPrivate: isPrivSpace || store.config.isPrivateSiteKey(hist.site),
                    statusDotColor: dotColor,
                    statusLeadText: isComplete ? "已看完" : "继续观看",
                    statusTrailText: LibraryHubFormatters.relativeTimeAgo(hist.updated),
                    progressFraction: frac,
                    progressBarColor: dotColor,
                    progressSummaryText: LibraryHubFormatters.progressSummary(for: hist),
                    primaryButtonTitle: isComplete ? "重新播放" : "继续播放",
                    isFavorite: false
                )
            }
        }
    }

    // MARK: - Data Loading & Header Actions

    @objc private func handlePrivacyChanged() {
        dismissLiftedCardOverlayImmediately()
        finalizePendingHistoryDeleteIfNeeded()
        lastDeletedHistory = nil
        hideUndoToast()
        clearInlineDetailPane()
        handleStateChanged()
    }

    @objc private func handleStateChanged() {
        if isPerformingLocalReorder { return }
        if viewIfLoaded?.window == nil {
            needsDataRefresh = true
            return
        }
        dismissLiftedCardOverlayImmediately()
        needsDataRefresh = false
        reloadHubData(animated: false)
    }

    private func reloadVisibleArtworkIfNeeded(force: Bool = false) {
        guard isViewLoaded, let cv = collectionView else { return }
        for cell in cv.visibleCells {
            if let historyCell = cell as? HistoryPosterWallCell {
                historyCell.reloadArtworkIfNeeded(force: force)
            } else if let posterCell = cell as? PosterCardCell {
                posterCell.reloadArtworkIfNeeded()
            } else if let landscapeCell = cell as? LandscapeCardCell {
                landscapeCell.reloadArtworkIfNeeded()
            } else if let stageCell = cell as? HubCoverFlowStageCell {
                stageCell.reloadMissingArtworkIfNeeded(force: force)
            }
        }
    }

    private func fetchCurrentFavorites() -> [FavoriteItem] {
        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode {
            var seen = Set<String>()
            return SimulatorDemoFixtures.favorites.filter { seen.insert($0.key).inserted }
        }
        #endif
        if store.isPrivacySpaceUnlocked {
            return store.storage.privateFavorites()
        }
        return store.storage.visiblePublicFavorites(for: store.config)
    }

    private func makePrivacyHistoryIsolationView() -> UIView {
        let container = UIView()
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center

        let icon = UIImageView(image: MarcoSymbols.image(
            "eye.slash.fill",
            pointSize: 40,
            weight: .semibold,
            hierarchicalColor: MarcoColors.privacyAccent
        ))
        icon.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = "隐私模式不保留任何观看历史记录"
        titleLabel.font = MarcoTypography.sectionHeader
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let subLabel = UILabel()
        subLabel.text = "隐私分组中的播放进度、搜索与收藏均与正常模式完全隔离"
        subLabel.font = MarcoTypography.body
        subLabel.textColor = MarcoColors.secondaryText
        subLabel.textAlignment = .center
        subLabel.numberOfLines = 0

        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subLabel)
        container.addSubview(stack)
        let lead = stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 32)
        lead.priority = UILayoutPriority(999)
        let trail = stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -32)
        trail.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -30),
            lead,
            trail,
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        return container
    }

    private func updateNavigationHeaderActions() {
        let isPriv = store.isPrivacySpaceUnlocked
        navigationItem.title = isPriv ? "隐私片库" : "收藏与历史"
        navigationItem.rightBarButtonItems = nil
        updateFloatingBackButtonVisibility()

        guard !isPriv, !store.isSimulatorDemoMode else {
            floatingActionGlass.isHidden = true
            return
        }

        switch activeSegment {
        case .favorites:
            floatingActionButton.menu = nil
            floatingActionButton.showsMenuAsPrimaryAction = false
            let calInk: UIColor = .label
            floatingActionButton.setImage(
                MarcoSymbols.image("calendar", pointSize: 15.5, weight: .semibold, hierarchicalColor: calInk),
                for: .normal
            )
            floatingActionButton.accessibilityLabel = "追剧日历"
            floatingActionButton.accessibilityIdentifier = "marco.library.hub_calendar"
            floatingActionGlass.isHidden = false

        case .history:
            if !historyItems.isEmpty {
                floatingActionButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
                floatingActionButton.accessibilityLabel = "历史记录选项"
                let clear = UIAction(title: "清空全部历史记录", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self = self, self.activeSegment == .history else { return }
                    self.confirmClearAll()
                }
                floatingActionButton.menu = UIMenu(children: [clear])
                floatingActionButton.showsMenuAsPrimaryAction = true
                floatingActionButton.accessibilityIdentifier = "marco.library.hub_clear_history"
                floatingActionGlass.isHidden = false
            } else {
                floatingActionGlass.isHidden = true
            }
        }
    }

    private func reloadHubData(animated: Bool) {
        let isPriv = store.isPrivacySpaceUnlocked
        rebuildSiteDisplayNameIndex()
        favoriteItems = fetchCurrentFavorites()
        if isPriv {
            historyItems = []
        } else {
            var seenHistoryKeys = Set<String>()
            historyItems = store.visibleWatchHistory().filter { seenHistoryKeys.insert($0.key).inserted }
        }

        focusedFavoritesIndex = favoriteItems.isEmpty ? 0 : min(max(focusedFavoritesIndex, 0), favoriteItems.count - 1)
        focusedHistoryIndex = historyItems.isEmpty ? 0 : min(max(focusedHistoryIndex, 0), historyItems.count - 1)
        galleryEntries = buildGalleryEntries()

        segmentedBar.updateBadges([
            favoriteItems.isEmpty ? nil : "\(favoriteItems.count)",
            (!isPriv && !historyItems.isEmpty) ? "\(historyItems.count)" : nil,
        ])
        updateNavigationHeaderActions()
        collectionView.collectionViewLayout.invalidateLayout()
        applyCurrentSnapshot(animated: animated && view.window != nil)
    }

    private func applyCurrentSnapshot(animated: Bool) {
        let isPriv = store.isPrivacySpaceUnlocked
        var snapshot = NSDiffableDataSourceSnapshot<HubSection, HubItem>()

        if activeSegment == .history && isPriv {
            ambientBackdropView.isHidden = true
            collectionView.backgroundView = makePrivacyHistoryIsolationView()
            dataSource.apply(snapshot, animatingDifferences: animated)
            return
        }

        ambientBackdropView.isHidden = false
        collectionView.backgroundView = nil

        snapshot.appendSections([.gallery, .collection])
        snapshot.appendItems([.galleryStage(activeSegment)], toSection: .gallery)

        switch activeSegment {
        case .favorites:
            if activeLayoutMode == .stack && !favoriteItems.isEmpty {
                snapshot.appendItems([.stackDeck(.favorites)], toSection: .collection)
            } else {
                snapshot.appendItems(favoriteItems.map { .favorite($0, mode: activeLayoutMode) }, toSection: .collection)
            }

        case .history:
            if activeLayoutMode == .stack && !historyItems.isEmpty {
                snapshot.appendItems([.stackDeck(.history)], toSection: .collection)
            } else {
                snapshot.appendItems(historyItems.map { .history($0, mode: activeLayoutMode) }, toSection: .collection)
            }
        }

        dataSource.apply(snapshot, animatingDifferences: animated)
        if let stageCell = visibleGalleryStageCell() {
            bindGalleryStageCell(stageCell)
        }
        if let stackCell = collectionView.cellForItem(at: IndexPath(item: 0, section: HubSection.collection.rawValue)) as? HubPinchableCardStackCell {
            bindPinchableStackCell(stackCell)
        }
        if let header = visibleCollectionHeaderView() {
            bindCollectionHeaderView(header)
        }
    }

    // MARK: - Actions & Navigation

    @objc private func openSeriesCalendar() {
        guard !store.isPrivacySpaceUnlocked, !store.isSimulatorDemoMode else { return }
        let calendar = SeriesCalendarViewController(store: store) { [weak self] item in
            self?.openFavorite(item, sourceView: nil, preferFullPush: true)
        }
        navigationController?.pushViewController(calendar, animated: true)
    }

    private func openFavorite(_ fav: FavoriteItem, sourceView: UIView?, preferFullPush: Bool = false) {
        let site = store.resolveSiteForFavorite(fav)
        var video = CmsVideo(id: fav.id, title: fav.title, poster: fav.poster, remarks: fav.remarks)
        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode,
           let demoVideo = SimulatorDemoFixtures.videos.first(where: { $0.id == fav.id })
        {
            video = demoVideo
        }
        #endif
        let detail = VideoDetailViewController(store: store, site: site, video: video, autoResumeHistory: nil)
        if isSplitLayoutActive && !preferFullPush {
            mountInlineDetailInSplitPane(detail)
        } else {
            MarcoZoomTransitionHelper.push(detail, on: navigationController, from: { [weak sourceView] in sourceView })
        }
    }

    private func openHistory(_ hist: WatchHistoryItem, autoResume: Bool, sourceView: UIView?) {
        let site = store.resolveSiteForWatchHistory(hist)
        var video = CmsVideo(id: hist.id, title: hist.title, poster: hist.poster)
        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode,
           let demoVideo = SimulatorDemoFixtures.videos.first(where: { $0.id == hist.id })
        {
            video = demoVideo
        }
        #endif
        if autoResume {
            let mini = SplitMiniPlayerViewController.resuming(hist, store: store, site: site, video: video)
            MarcoZoomTransitionHelper.push(mini, on: navigationController, from: { [weak sourceView] in sourceView })
            return
        }
        let detail = VideoDetailViewController(
            store: store,
            site: site,
            video: video,
            autoResumeHistory: nil
        )
        if !autoResume && isSplitLayoutActive {
            mountInlineDetailInSplitPane(detail)
        } else {
            MarcoZoomTransitionHelper.push(detail, on: navigationController, from: { [weak sourceView] in sourceView })
        }
    }

    private func removeFavorite(_ fav: FavoriteItem) {
        if store.isPrivacySpaceUnlocked {
            let privFavs = store.storage.privateFavorites()
            store.storage.savePrivateFavorites(privFavs.filter { $0.key != fav.key })
            NotificationCenter.default.post(name: .marcoStateDidChange, object: store)
        } else {
            store.storage.removeFavorite(site: fav.site, id: fav.id)
            store.notifyMutatedPublicData()
        }
    }

    private func persistReorderedFavorites(_ reordered: [FavoriteItem]) {
        isPerformingLocalReorder = true
        defer { isPerformingLocalReorder = false }
        if store.isPrivacySpaceUnlocked {
            store.storage.savePrivateFavorites(reordered)
            NotificationCenter.default.post(name: .marcoStateDidChange, object: store)
        } else {
            store.storage.reorderPublicFavorites(reordered, config: store.config)
            store.notifyMutatedPublicData()
        }
    }

    private func zoomSourceViewForCell(at indexPath: IndexPath) -> UIView? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        if let posterCell = cell as? PosterCardCell { return posterCell.zoomSourceView }
        if let postcardCell = cell as? HubFavoritePostcardCell { return postcardCell.zoomSourceView }
        if let histWallCell = cell as? HistoryPosterWallCell { return histWallCell.zoomSourceView }
        if let histCardCell = cell as? HubHistoryCinemaCardCell { return histCardCell.zoomSourceView }
        if let rowCell = cell as? HubDetailRowCell { return rowCell.zoomSourceView }
        return cell.contentView
    }

    // MARK: - UICollectionViewDelegate & Prefetching

    public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            guard let item = dataSource.itemIdentifier(for: ip) else { continue }
            switch item {
            case .galleryStage, .stackDeck:
                continue
            case .favorite(let fav, _):
                PosterImageLoader.shared.prefetch(
                    urlString: fav.poster,
                    headers: store.headers(forSiteKey: fav.site),
                    isPrivate: store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(fav.site),
                    title: fav.title
                )
            case .history(let hist, _):
                PosterImageLoader.shared.prefetch(
                    urlString: hist.poster,
                    headers: store.headers(forSiteKey: hist.site),
                    isPrivate: store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(hist.site),
                    title: hist.title,
                    maxPixelDimension: 480
                )
            }
        }
    }

    public func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            guard let item = dataSource.itemIdentifier(for: ip) else { continue }
            switch item {
            case .galleryStage, .stackDeck:
                continue
            case .favorite(let fav, _):
                PosterImageLoader.shared.cancelPrefetch(
                    urlString: fav.poster,
                    headers: store.headers(forSiteKey: fav.site),
                    isPrivate: store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(fav.site)
                )
            case .history(let hist, _):
                PosterImageLoader.shared.cancelPrefetch(
                    urlString: hist.poster,
                    headers: store.headers(forSiteKey: hist.site),
                    isPrivate: store.isPrivacySpaceUnlocked || store.config.isPrivateSiteKey(hist.site)
                )
            }
        }
    }

    public func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        switch item {
        case .galleryStage, .stackDeck:
            return false
        case .favorite, .history:
            return true
        }
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .galleryStage, .stackDeck:
            return
        case .favorite(let fav, _):
            MarcoHaptics.selection()
            openFavorite(fav, sourceView: zoomSourceViewForCell(at: indexPath))
        case .history(let hist, _):
            MarcoHaptics.selection()
            openHistory(hist, autoResume: true, sourceView: zoomSourceViewForCell(at: indexPath))
        }
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch item {
        case .galleryStage, .stackDeck:
            return nil

        case .favorite(let fav, _):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let src = self?.zoomSourceViewForCell(at: indexPath)
                var actions: [UIAction] = []
                let openAction = UIAction(title: "查看详情", image: UIImage(systemName: "info.circle")) { _ in
                    self?.openFavorite(fav, sourceView: src)
                }
                actions.append(openAction)
                if self?.isSplitLayoutActive == true {
                    let fullAction = UIAction(title: "全屏打开详情", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in
                        self?.openFavorite(fav, sourceView: src, preferFullPush: true)
                    }
                    actions.append(fullAction)
                }
                let removeAction = UIAction(title: "取消收藏", image: UIImage(systemName: "heart.slash"), attributes: .destructive) { _ in
                    self?.removeFavorite(fav)
                }
                actions.append(removeAction)
                return UIMenu(title: fav.title, children: actions)
            }

        case .history(let hist, _):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let src = self?.zoomSourceViewForCell(at: indexPath)
                let resumeAction = UIAction(title: "原站点线路续播", image: UIImage(systemName: "play.fill")) { _ in
                    self?.openHistory(hist, autoResume: true, sourceView: src)
                }
                let detailAction = UIAction(title: "查看详情", image: UIImage(systemName: "info.circle")) { _ in
                    self?.openHistory(hist, autoResume: false, sourceView: src)
                }
                let deleteAction = UIAction(title: "删除记录", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.deleteHistoryWithUndo(hist)
                }
                return UIMenu(title: hist.title, children: [resumeAction, detailAction, deleteAction])
            }
        }
    }

    // MARK: - Drag-and-Drop Favorites Reordering (Collection Section Only)

    public func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard activeSegment == .favorites,
              activeLayoutMode != .stack,
              indexPath.section == HubSection.collection.rawValue,
              !store.isSimulatorDemoMode,
              favoriteItems.count > 1,
              let item = dataSource.itemIdentifier(for: indexPath),
              case .favorite(let fav, _) = item
        else {
            return []
        }
        MarcoHaptics.selection()
        let provider = NSItemProvider(object: fav.key as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = fav
        return [dragItem]
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard activeSegment == .favorites,
              activeLayoutMode != .stack,
              collectionView.hasActiveDrag,
              (destinationIndexPath?.section ?? HubSection.collection.rawValue) == HubSection.collection.rawValue
        else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        guard activeSegment == .favorites,
              activeLayoutMode != .stack,
              !favoriteItems.isEmpty,
              let dropItem = coordinator.items.first,
              let fav = dropItem.dragItem.localObject as? FavoriteItem,
              let sourceRow = favoriteItems.firstIndex(where: { $0.key == fav.key })
        else {
            return
        }

        let maxDest = max(0, favoriteItems.count - 1)
        let rawDestRow = (coordinator.destinationIndexPath?.section == HubSection.collection.rawValue)
            ? (coordinator.destinationIndexPath?.item ?? maxDest)
            : maxDest
        let destRow = min(max(rawDestRow, 0), maxDest)
        let destinationIndexPath = IndexPath(item: destRow, section: HubSection.collection.rawValue)
        guard sourceRow != destRow else {
            coordinator.drop(dropItem.dragItem, toItemAt: destinationIndexPath)
            return
        }

        var updated = favoriteItems
        let moved = updated.remove(at: sourceRow)
        updated.insert(moved, at: destRow)
        favoriteItems = updated

        persistReorderedFavorites(updated)
        let refreshed = fetchCurrentFavorites()
        if !refreshed.isEmpty {
            favoriteItems = refreshed
        }

        galleryEntries = buildGalleryEntries()
        applyCurrentSnapshot(animated: true)
        coordinator.drop(dropItem.dragItem, toItemAt: destinationIndexPath)
        MarcoHaptics.selection()
    }

    // MARK: - Watch History Undo Delete & Clear All

    private func finalizePendingHistoryDeleteIfNeeded() {
        guard pendingJournalPrune.take() else { return }
        store.storage.pruneViewingJournal()
    }

    private func deleteHistoryWithUndo(_ hist: WatchHistoryItem) {
        finalizePendingHistoryDeleteIfNeeded()
        let wasPrivate = store.isPrivacySpaceUnlocked
        lastDeletedHistory = (hist, wasPrivate)
        pendingJournalPrune.set(!wasPrivate)
        store.storage.removeWatchHistory(site: hist.site, id: hist.id, pruneViewingJournal: false)
        if wasPrivate {
            NotificationCenter.default.post(name: .marcoStateDidChange, object: store)
        } else {
            store.notifyMutatedPublicData()
        }
        showUndoToast(for: hist.title)
    }

    private func showUndoToast(for title: String) {
        undoHideTask?.cancel()
        undoToastLabel.text = "已删除《\(title)》观看记录"
        undoToastGlass.isHidden = false
        undoToastGlass.transform = CGAffineTransform(translationX: 0, y: 14)
        MarcoMotion.animateSpring(duration: 0.32, dampingRatio: 0.84) {
            self.undoToastGlass.alpha = 1
            self.undoToastGlass.transform = .identity
        }
        undoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.finalizePendingHistoryDeleteIfNeeded()
            self.lastDeletedHistory = nil
            self.hideUndoToast()
        }
    }

    private func hideUndoToast() {
        undoHideTask?.cancel()
        guard !undoToastGlass.isHidden else { return }
        UIView.animate(
            withDuration: 0.20,
            animations: {
                self.undoToastGlass.alpha = 0
                self.undoToastGlass.transform = CGAffineTransform(translationX: 0, y: 10)
            },
            completion: { _ in
                self.undoToastGlass.isHidden = true
                self.undoToastGlass.transform = .identity
            }
        )
    }

    @objc private func handleUndoDelete() {
        guard let pending = lastDeletedHistory,
              pending.wasPrivate == store.isPrivacySpaceUnlocked
        else {
            finalizePendingHistoryDeleteIfNeeded()
            lastDeletedHistory = nil
            hideUndoToast()
            return
        }
        MarcoHaptics.success()
        pendingJournalPrune.set(false)
        lastDeletedHistory = nil
        hideUndoToast()
        store.storage.upsertWatchHistory(pending.item)
        if pending.wasPrivate {
            NotificationCenter.default.post(name: .marcoStateDidChange, object: store)
        } else {
            store.notifyMutatedPublicData()
        }
    }

    @objc private func confirmClearAll() {
        let alert = UIAlertController(
            title: "清空观看历史",
            message: "确认清空所有观看记录与续播进度？此操作不可撤销。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.pendingJournalPrune.set(false)
            self.lastDeletedHistory = nil
            self.hideUndoToast()
            self.store.storage.clearWatchHistory()
            if self.store.isPrivacySpaceUnlocked {
                NotificationCenter.default.post(name: .marcoStateDidChange, object: self.store)
            } else {
                self.store.notifyMutatedPublicData()
            }
        })
        present(alert, animated: true)
    }
}

public final class FavoritesCollectionViewController: FavoritesHistoryHubViewController {
    public init(store: AppStateStore = .shared) {
        super.init(store: store, initialSegment: .favorites)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public final class WatchHistoryListViewController: FavoritesHistoryHubViewController {
    public init(store: AppStateStore = .shared) {
        super.init(store: store, initialSegment: .history)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Pushed Sub-Page 3: Offline Downloads Manager View Controller

public final class DownloadsManagerViewController: UIViewController, UICollectionViewDelegate {
    private enum DownloadItem: Hashable {
        case seriesHeader(LibraryDownloadGroup, Bool)
        case episode(DownloadTask)
    }

    private let store: AppStateStore
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, DownloadItem>!
    private var cachedDownloads: [DownloadTask] = []
    private var taskIndices: [String: Int] = [:]
    private var expandedSeriesKeys: Set<String> = []
    private var needsDataRefresh = false
    private var hasLoadedInitialData = false

    public init(store: AppStateStore = .shared) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "离线下载管理"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = MarcoColors.canvasBackground

        setupCollectionView()
        configureDataSource()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleProgress(_:)), name: .marcoDownloadsDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoStateDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoPrivacyDidChange, object: nil)
        hasLoadedInitialData = true
        needsDataRefresh = false
        reloadDownloads()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsDataRefresh || !hasLoadedInitialData {
            hasLoadedInitialData = true
            needsDataRefresh = false
            reloadDownloads()
        }
    }

    @objc private func handleProgress(_ notification: Notification) {
        guard let event = notification.object as? DownloadProgressEvent,
              event.status == .downloading, !store.isPrivacySpaceUnlocked,
              viewIfLoaded?.window != nil,
              let index = taskIndices[event.taskId], cachedDownloads[index].status == .downloading else {
            handleStateChanged()
            return
        }
        // Byte updates should not tear down a tapped button or reload every poster.
        cachedDownloads[index].progress = event.progress
        cachedDownloads[index].receivedBytes = event.receivedBytes
        cachedDownloads[index].totalBytes = event.totalBytes
        for path in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: path) else { continue }
            switch item {
            case .episode(let task) where task.id == event.taskId:
                (collectionView.cellForItem(at: path) as? DownloadEpisodeRowCell)?.configure(task: cachedDownloads[index])
            case .seriesHeader(let group, _) where group.tasks.contains(where: { $0.id == event.taskId }):
                (collectionView.cellForItem(at: path) as? DownloadSeriesHeaderCell)?.updateProgress(latestGroup(group))
            default: break
            }
        }
    }

    @objc private func handleStateChanged() {
        if viewIfLoaded?.window == nil {
            needsDataRefresh = true
            return
        }
        needsDataRefresh = false
        reloadDownloads()
    }

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { _, env in
            let margin = MarcoSpacing.horizontalMargin(for: env.traitCollection)
            let item = NSCollectionLayoutItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(88))
            )
            let group = NSCollectionLayoutGroup.vertical(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(88)),
                subitems: [item]
            )
            let sec = NSCollectionLayoutSection(group: group)
            sec.interGroupSpacing = 10
            sec.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: margin, bottom: 24, trailing: margin)
            return sec
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.register(DownloadSeriesHeaderCell.self, forCellWithReuseIdentifier: DownloadSeriesHeaderCell.reuseIdentifier)
        collectionView.register(DownloadEpisodeRowCell.self, forCellWithReuseIdentifier: DownloadEpisodeRowCell.reuseIdentifier)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // The diffable snapshot stays stable during byte updates. Reused cells must
    // read the current progress even if they were offscreen for several ticks.
    private func latestTask(_ task: DownloadTask) -> DownloadTask {
        guard let index = taskIndices[task.id] else { return task }
        return cachedDownloads[index]
    }

    private func latestGroup(_ group: LibraryDownloadGroup) -> LibraryDownloadGroup {
        var current = group
        current.tasks = group.tasks.map { latestTask($0) }
        return current
    }

    private func headers(for group: LibraryDownloadGroup) -> [String: String] {
        if let taskHeaders = group.tasks.first?.headers, !taskHeaders.isEmpty {
            return taskHeaders
        }
        return store.headers(forSiteKey: group.siteKey)
    }

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Int, DownloadItem>(collectionView: collectionView) { [weak self] cv, ip, item in
            guard let self = self else { return nil }
            switch item {
            case .seriesHeader(let snapshotGroup, let expanded):
                let group = self.latestGroup(snapshotGroup)
                let cell = cv.dequeueReusableCell(withReuseIdentifier: DownloadSeriesHeaderCell.reuseIdentifier, for: ip) as! DownloadSeriesHeaderCell
                cell.configure(group: group, headers: self.headers(for: group), expanded: expanded)
                cell.onToggleAll = { [weak self] in self?.toggleDownloadGroup(group) }
                cell.onDeleteAll = { [weak self] in self?.confirmDeleteDownloadGroup(group) }
                return cell
            case .episode(let snapshotTask):
                let task = self.latestTask(snapshotTask)
                let cell = cv.dequeueReusableCell(withReuseIdentifier: DownloadEpisodeRowCell.reuseIdentifier, for: ip) as! DownloadEpisodeRowCell
                cell.configure(task: task)
                cell.onActionTapped = { [weak self] in self?.handleDownloadAction(task) }
                cell.onDeleteTapped = { [weak self] in self?.confirmDeleteSingleDownload(task) }
                return cell
            }
        }
    }

    @objc private func reloadDownloads() {
        Task { [weak self] in
            guard let self = self else { return }
            #if DEBUG || targetEnvironment(simulator)
            if self.store.isSimulatorDemoMode {
                self.cachedDownloads = SimulatorDemoFixtures.downloads
                self.applySnapshot()
                return
            }
            #endif
            if self.store.isPrivacySpaceUnlocked {
                self.cachedDownloads = []
                self.applySnapshot()
                return
            }
            let current = await self.store.downloadManager.allTasks(includePrivate: false)
            self.cachedDownloads = self.store.isPrivacySpaceUnlocked ? [] : current
            self.applySnapshot()
        }
    }

    private func applySnapshot() {
        taskIndices.removeAll(keepingCapacity: true)
        for (index, task) in cachedDownloads.enumerated() { taskIndices[task.id] = index }
        let groups = LibraryDownloadGroup.buildGroups(from: cachedDownloads)
        var snapshot = NSDiffableDataSourceSnapshot<Int, DownloadItem>()
        snapshot.appendSections([0])
        var items: [DownloadItem] = []
        for group in groups {
            let expanded = expandedSeriesKeys.contains(group.key)
            items.append(.seriesHeader(group, expanded))
            if expanded {
                items.append(contentsOf: group.tasks.map { .episode($0) })
            }
        }
        snapshot.appendItems(items, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)

        let emptySubtitle = store.isPrivacySpaceUnlocked
            ? "隐私空间不展示外部正常空间的离线下载内容。"
            : "在影片详情页选择剧集离线缓存，同一剧集将自动折叠归组管理。"
        collectionView.backgroundView = groups.isEmpty
            ? makeLibraryEmptyStateView(
                symbol: "arrow.down.circle",
                title: "暂无离线下载",
                subtitle: emptySubtitle
            )
            : nil
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        MarcoHaptics.selection()
        switch item {
        case .seriesHeader(let group, _):
            if expandedSeriesKeys.contains(group.key) {
                expandedSeriesKeys.remove(group.key)
            } else {
                expandedSeriesKeys.insert(group.key)
            }
            applySnapshot()
        case .episode(let task):
            handleDownloadAction(task)
        }
    }

    private func toggleDownloadGroup(_ group: LibraryDownloadGroup) {
        let shouldPause = group.hasActive
        Task { [weak self] in
            guard let self = self else { return }
            for task in group.tasks {
                if shouldPause {
                    if task.isActive {
                        await self.store.downloadManager.pause(taskId: task.id)
                    }
                } else {
                    if task.status == .paused || task.status == .failed {
                        await self.store.downloadManager.resume(taskId: task.id)
                    }
                }
            }
            self.reloadDownloads()
        }
    }

    private func confirmDeleteDownloadGroup(_ group: LibraryDownloadGroup) {
        let alert = UIAlertController(
            title: "删除整部离线缓存",
            message: "将删除《\(group.title)》全部 \(group.episodeCount) 集缓存记录及本地媒体文件，确认删除？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除整部", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.expandedSeriesKeys.remove(group.key)
            Task { [weak self] in
                guard let self = self else { return }
                for task in group.tasks {
                    await self.store.downloadManager.delete(taskId: task.id, removeFiles: true)
                }
                self.reloadDownloads()
            }
        })
        present(alert, animated: true)
    }

    private func confirmDeleteSingleDownload(_ task: DownloadTask) {
        let alert = UIAlertController(
            title: "删除单集缓存",
            message: "将移除《\(task.title)》\(task.episodeName) 的下载记录与本地文件，确认删除？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            Task { [weak self] in
                guard let self = self else { return }
                await self.store.downloadManager.delete(taskId: task.id, removeFiles: true)
                self.reloadDownloads()
            }
        })
        present(alert, animated: true)
    }

    private func handleDownloadAction(_ task: DownloadTask) {
        switch task.status {
        case .completed:
            let plan = OfflineDownloadPlaylistBuilder.buildPlaybackPlan(
                selectedTask: task,
                allTasks: cachedDownloads
            )
            let site = task.sourceSite
                ?? AppStateStore.makeSyntheticPlaybackSite(
                    key: task.sourceKey.isEmpty ? task.siteKey : task.sourceKey,
                    name: task.siteName,
                    isPrivate: task.isPrivate
                )
            let selectedEpUrl: String = {
                guard plan.lines.indices.contains(plan.initialLineIndex),
                      plan.lines[plan.initialLineIndex].episodes.indices.contains(plan.initialEpisodeIndex)
                else {
                    return task.filePath.isEmpty ? task.sourceUrl : task.filePath
                }
                return plan.lines[plan.initialLineIndex].episodes[plan.initialEpisodeIndex].url
            }()
            let targetMediaId = WatchHistoryItem.mediaIdentityForUrl(selectedEpUrl)
            let matchedHistory = store.storage.watchHistory().first { item in
                guard item.id == task.videoId || (!task.title.isEmpty && item.title == task.title) else {
                    return false
                }
                if !targetMediaId.isEmpty && !item.episodeMediaId.isEmpty && item.episodeMediaId == targetMediaId {
                    return true
                }
                if !task.episodeName.isEmpty && item.episode == task.episodeName {
                    return true
                }
                return item.index == task.episodeIndex && item.site == site.key
            }
            let resumeMs: Int = {
                guard let hist = matchedHistory else { return 0 }
                if hist.duration > 10_000 && hist.resumePosition >= hist.duration - 5_000 {
                    return 0
                }
                return max(0, hist.resumePosition)
            }()
            store.presentPlayer(
                from: self,
                video: plan.video,
                site: site,
                lines: plan.lines,
                initialLineIndex: plan.initialLineIndex,
                initialEpisodeIndex: plan.initialEpisodeIndex,
                startPositionMs: resumeMs
            )
        case .downloading, .queued:
            Task { [weak self] in
                guard let self = self else { return }
                await self.store.downloadManager.pause(taskId: task.id)
                self.reloadDownloads()
            }
        case .paused, .failed:
            let shareURL = CmsClient.decodeCatPawBase64NetdiskShareUrl(task.sourceUrl) ?? task.sourceUrl
            if task.status == .failed, let url = URLComponents(string: shareURL),
               ["mmcloud", "mmwogg"].contains(url.scheme?.lowercased() ?? ""), url.host?.lowercased() == "uc",
               url.queryItems?.contains(where: { ["fid", "file_id"].contains($0.name) && $0.value?.isEmpty == false }) == true,
               NetdiskService.parseUcDualCredential(store.storage.netdiskCredential(for: "uc")).hasPcCookie {
                let alert = UIAlertController(
                    title: "重试 UC 下载",
                    message: "可按原线路重试，或先转存本集再用网盘账号下载。UC TV 线路也可能转存。转存文件会占用 UC 网盘空间，下载后请自行清理 0000temp 目录。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "按原线路重试", style: .default) { [weak self] _ in
                    self?.resumeDownload(task)
                })
                alert.addAction(UIAlertAction(title: "转存并下载", style: .default) { [weak self] _ in
                    guard let self = self else { return }
                    let storage = self.store.storage
                    let credential = storage.netdiskCredential(for: "uc")
                    self.resumeDownload(task) { queued in
                        guard queued.sourceUrl == task.sourceUrl, storage.netdiskCredential(for: "uc") == credential else {
                            throw MarcoError.networkFailure("网盘账号或剧集已变化，请重新选择")
                        }
                        return try await CloudShareClient().resolveUcTransferredDownload(rawUrl: shareURL, credential: credential)
                    }
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
            } else {
                resumeDownload(task)
            }
        }
    }

    private func resumeDownload(_ task: DownloadTask, using resolver: DownloadManager.StreamResolver? = nil) {
        Task { [weak self] in
            guard let self = self else { return }
            await self.store.downloadManager.resume(taskId: task.id, using: resolver)
            self.reloadDownloads()
        }
    }
}

// MARK: - Personal Center ("我的") InsetGrouped Table Cells

private final class BuddyAttentionDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private final class MineCompanionCell: UITableViewCell {
    static let reuseIdentifier = "MineCompanionCell"

    private let attentionDelegate = BuddyAttentionDelegate()
    private let companion = MarcoMascotView(frame: .zero)
    private let picker = MarcoSecondaryGlassButton(title: MarcoBuddyWordmark.name, symbolName: "pawprint.fill")
    private let edit = UIButton(type: .system)
    private let greetingIconView = UIImageView()
    private let greetingLabel = UILabel()
    private let nicknameLabel = UILabel()
    private let bioLabel = UILabel()
    private var photoView = UIImageView()

    var onEdit: (() -> Void)?

    var onAvatarTapped: (() -> Void)?
    private var unopened = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundConfiguration = .clear()
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        accessibilityIdentifier = "marco.mine.companion_header"
        companion.translatesAutoresizingMaskIntoConstraints = false
        companion.accessibilityIdentifier = "marco.mine.companion"
        companion.resident = true
        companion.onPawTap = { [weak self] in
            guard let self, !self.unopened, !UIAccessibility.isReduceMotionEnabled else { return }
            // Acknowledge the visitor without pressing a button on the user's behalf.
            UIView.animateKeyframes(withDuration: 0.42, delay: 0, options: [.allowUserInteraction]) {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.32) {
                    self.edit.transform = CGAffineTransform(rotationAngle: -0.17).scaledBy(x: 1.13, y: 1.13)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.32, relativeDuration: 0.68) {
                    self.edit.transform = .identity
                }
            }
        }
        contentView.addSubview(companion)
        let attention = UILongPressGestureRecognizer(target: self, action: #selector(followFinger(_:)))
        attention.cancelsTouchesInView = false
        attention.delaysTouchesBegan = false
        attention.delaysTouchesEnded = false
        attention.minimumPressDuration = 0.09
        attention.allowableMovement = 18
        attention.delegate = attentionDelegate
        contentView.addGestureRecognizer(attention)
        contentView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(followFinger(_:))))

        greetingLabel.accessibilityIdentifier = "marco.mine.greeting_label"
        greetingLabel.textColor = MarcoColors.accentTint
        greetingLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .semibold))
        greetingLabel.numberOfLines = 0
        companion.onOpen = { [weak self] in self?.handleAvatarTap() }
        greetingIconView.contentMode = .scaleAspectFit
        greetingIconView.setContentHuggingPriority(.required, for: .horizontal)
        let greetingRow = UIStackView(arrangedSubviews: [greetingIconView, greetingLabel])
        greetingRow.spacing = 5
        greetingRow.alignment = .center
        nicknameLabel.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 32, weight: .bold))
        nicknameLabel.minimumScaleFactor = 0.72
        nicknameLabel.adjustsFontSizeToFitWidth = true
        nicknameLabel.textColor = .label
        nicknameLabel.numberOfLines = 2
        nicknameLabel.accessibilityIdentifier = "marco.mine.nickname_label"
        bioLabel.font = .preferredFont(forTextStyle: .body)
        bioLabel.numberOfLines = 2
        bioLabel.textColor = .secondaryLabel
        for label in [greetingLabel, nicknameLabel, bioLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        picker.titleFontProvider = {
            UIFontMetrics(forTextStyle: .body).scaledFont(for: MarcoBuddyWordmark.font(16.5), maximumPointSize: 18)
        }
        picker.accessibilityIdentifier = "marco.mine.companion.picker"
        picker.addTarget(self, action: #selector(handleAvatarTap), for: .touchUpInside)
        edit.accessibilityLabel = "编辑资料与照片"
        edit.setImage(UIImage(systemName: "pencil"), for: .normal)
        edit.tintColor = .secondaryLabel
        edit.addTarget(self, action: #selector(editProfile), for: .touchUpInside)
        photoView.translatesAutoresizingMaskIntoConstraints = false
        photoView.contentMode = .scaleAspectFill
        photoView.clipsToBounds = true
        photoView.layer.cornerRadius = 15
        edit.addSubview(photoView)
        let actions = UIStackView(arrangedSubviews: [picker, edit])
        actions.alignment = .center
        actions.spacing = 4
        let textStack = UIStackView(arrangedSubviews: [greetingRow, nicknameLabel, bioLabel, actions])
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.setCustomSpacing(9, after: nicknameLabel)
        textStack.setCustomSpacing(14, after: bioLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textStack)
        let modelWidth = companion.widthAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: 0.44)
        modelWidth.priority = UILayoutPriority(748)
        let bottom = textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(249)
        NSLayoutConstraint.activate([
            photoView.centerXAnchor.constraint(equalTo: edit.centerXAnchor),
            photoView.centerYAnchor.constraint(equalTo: edit.centerYAnchor),
            photoView.widthAnchor.constraint(equalToConstant: 30),
            photoView.heightAnchor.constraint(equalToConstant: 30),
            edit.widthAnchor.constraint(equalToConstant: 44),
            edit.heightAnchor.constraint(equalToConstant: 44),
            picker.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            textStack.trailingAnchor.constraint(equalTo: companion.leadingAnchor, constant: -4),
            companion.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            companion.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            companion.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            modelWidth,
            companion.widthAnchor.constraint(lessThanOrEqualToConstant: 224),
            companion.heightAnchor.constraint(equalTo: companion.widthAnchor, multiplier: 1.06),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -6),
            bottom
        ])
    }

    @objc private func followFinger(_ gesture: UIGestureRecognizer) {
        let active = gesture.state == .began || gesture.state == .changed
        companion.follow(active ? gesture.location(in: companion) : nil)
    }

    @objc private func editProfile() { onEdit?() }

    func configure(
        profile: UserProfile,
        greeting: UserProfileGreeting,
        progress: MascotProgress,
        photo: UIImage?
    ) {
        unopened = progress.selected == nil
        if unopened { companion.configure(index: 0) }
        else { companion.configure(items: progress.equipped) }
        picker.setContent(title: MarcoBuddyWordmark.name, symbolName: unopened ? "gift.fill" : "tshirt.fill")
        picker.accessibilityLabel = unopened ? "领取 MarcoBuddy" : "打开 MarcoBuddy 衣橱"
        photoView.image = photo
        photoView.isHidden = photo == nil
        edit.setImage(photo == nil ? UIImage(systemName: "pencil") : nil, for: .normal)
        greetingIconView.image = MarcoSymbols.image(
            greeting.symbolName,
            pointSize: 19,
            weight: .semibold,
            hierarchicalColor: MarcoColors.accentTint
        )
        greetingLabel.text = greeting.title
        nicknameLabel.text = profile.nickname
        bioLabel.text = UserProfile.isDefaultBio(profile.bio) ? greeting.subtitle : profile.bio

    }

    func reveal(_ id: String, replay: Bool = false, done: @escaping () -> Void) {
        guard let slot = UserProfile.presetAvatarIds.firstIndex(of: id) else { done(); return }
        companion.unwrap(into: slot + 1, replay: replay, completion: done)
    }

    @objc private func handleAvatarTap() {
        guard !companion.isOpening else { return }
        MarcoHaptics.selection()
        onAvatarTapped?()
    }
}

private final class RecentWatchMiniCardCell: UICollectionViewCell {
    static let reuseIdentifier = "RecentWatchMiniCardCell"

    private let thumbContainer = UIView()
    private let thumbImageView = UIImageView()
    private let scrimView = MarcoScrimOverlayView(
        colors: [.clear, UIColor.black.withAlphaComponent(0.72)],
        locations: [0.40, 1.0]
    )
    private let playBadgePill = UIView()
    private let playBadgeIcon = UIImageView()
    private let badgeLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var currentProgressFraction: CGFloat = 0
    private var currentItemKey: String = ""
    private var rawArtwork: UIImage?
    private var hasLoadedRealArtwork: Bool = false
    private var hasLoadedLandscapeArtwork: Bool = false
    private var needsArtworkReload: Bool = false
    private var isLoadingArtwork: Bool = false
    private var isLoadingLandscapeArtwork: Bool = false
    private var artworkGeneration: UInt64 = 0
    private var lastConfig: (item: WatchHistoryItem, headers: [String: String], isPrivate: Bool)?
    private let titleLabel = UILabel()
    private var imageToken: PosterImageLoadToken?
    private var landscapeToken: PosterImageLoadToken?

    var zoomSourceView: UIView { thumbContainer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        imageToken?.cancel()
        landscapeToken?.cancel()
    }

    private func setup() {
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.backgroundColor = MarcoColors.posterPlaceholderBase
        thumbContainer.applyContinuousCorners(10)
        thumbContainer.applyHairlineBorder()
        contentView.addSubview(thumbContainer)

        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.contentMode = .scaleAspectFill
        thumbImageView.clipsToBounds = true
        thumbContainer.addSubview(thumbImageView)

        scrimView.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(scrimView)

        playBadgePill.translatesAutoresizingMaskIntoConstraints = false
        playBadgePill.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        playBadgePill.applyContinuousCorners(10)
        playBadgePill.applyHairlineBorder(color: UIColor.white.withAlphaComponent(0.22))
        playBadgePill.isUserInteractionEnabled = false
        thumbContainer.addSubview(playBadgePill)

        playBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        playBadgeIcon.image = MarcoSymbols.image("play.fill", pointSize: 8.5, weight: .bold, hierarchicalColor: .white)
        playBadgeIcon.contentMode = .scaleAspectFit
        playBadgePill.addSubview(playBadgeIcon)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = UIColor(white: 1.0, alpha: 0.94)
        badgeLabel.numberOfLines = 1
        thumbContainer.addSubview(badgeLabel)

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.backgroundColor = UIColor(white: 1.0, alpha: 0.30)
        progressTrack.applyContinuousCorners(1.5)
        thumbContainer.addSubview(progressTrack)

        progressFill.translatesAutoresizingMaskIntoConstraints = true
        progressFill.backgroundColor = UIColor(white: 1.0, alpha: 0.96)
        progressFill.applyContinuousCorners(1.5)
        progressTrack.addSubview(progressFill)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            thumbContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbContainer.heightAnchor.constraint(equalToConstant: 80),

            thumbImageView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbImageView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbImageView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            thumbImageView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),

            scrimView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            scrimView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            scrimView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),

            playBadgePill.topAnchor.constraint(equalTo: thumbContainer.topAnchor, constant: 6),
            playBadgePill.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -6),
            playBadgePill.widthAnchor.constraint(equalToConstant: 20),
            playBadgePill.heightAnchor.constraint(equalToConstant: 20),

            playBadgeIcon.centerXAnchor.constraint(equalTo: playBadgePill.centerXAnchor, constant: 0.5),
            playBadgeIcon.centerYAnchor.constraint(equalTo: playBadgePill.centerYAnchor),

            progressTrack.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor, constant: 6),
            progressTrack.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -6),
            progressTrack.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: -6),
            progressTrack.heightAnchor.constraint(equalToConstant: 3),

            badgeLabel.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -6),
            badgeLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -3),

            titleLabel.topAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: 5),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let raw = rawArtwork, thumbContainer.bounds.width > 1, thumbContainer.bounds.height > 1 {
            PosterImageLoader.applyUpperThirdCinematicCrop(
                to: thumbImageView,
                image: raw,
                stageSize: thumbContainer.bounds.size
            )
        }
        updateProgressFillFrame()
    }

    private func updateProgressFillFrame() {
        let trackBounds = progressTrack.bounds
        guard !progressTrack.isHidden, trackBounds.width > 0, trackBounds.height > 0 else {
            progressFill.frame = .zero
            return
        }
        let clamped = min(max(currentProgressFraction, 0), 1)
        progressFill.frame = CGRect(x: 0, y: 0, width: trackBounds.width * clamped, height: trackBounds.height)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkGeneration &+= 1
        imageToken?.cancel()
        imageToken = nil
        landscapeToken?.cancel()
        landscapeToken = nil
        currentItemKey = ""
        rawArtwork = nil
        hasLoadedRealArtwork = false
        hasLoadedLandscapeArtwork = false
        needsArtworkReload = false
        isLoadingArtwork = false
        isLoadingLandscapeArtwork = false
        lastConfig = nil
        currentProgressFraction = 0
        progressFill.frame = .zero
        thumbImageView.image = nil
        thumbImageView.layer.contentsRect = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
    }

    private struct RecentLandscapeQuery {
        let queryTitle: String
        let effectiveYear: String?
        let backdropUrl: String?
        let videoId: String
        let wantMotionComic: Bool
        let isAnime: Bool
    }

    private static func resolvedLandscapeQuery(for item: WatchHistoryItem, isPrivate: Bool) -> RecentLandscapeQuery {
        let matchedOverride: SeriesScrapeOverride?
        if !isPrivate {
            let overrides = IOSStorageManager.shared.seriesScrapeOverrides()
            let rawSiteKey = CmsSite.parseScopedKey(item.site)?.rawKey
            matchedOverride = overrides["\(item.site)\n\(item.id)"]
                ?? rawSiteKey.flatMap { overrides["\($0)\n\(item.id)"] }
        } else {
            matchedOverride = nil
        }

        let trimmedOverrideTitle = (matchedOverride?.matchedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let queryTitle = trimmedOverrideTitle.isEmpty ? item.title : trimmedOverrideTitle
        let trimmedOverrideYear = (matchedOverride?.matchedYear ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveYear = trimmedOverrideYear.isEmpty
            ? CanonicalTitleCleaner.extractYear(from: queryTitle, fallbackYear: nil)
            : trimmedOverrideYear
        let rawOverrideBackdrop = (matchedOverride?.backdropUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let backdropUrl: String? = (!rawOverrideBackdrop.isEmpty && !CuratedDiscoveryService.isLikelyVerticalPosterUrl(rawOverrideBackdrop))
            ? rawOverrideBackdrop
            : nil

        let overrideSubjectId = (matchedOverride?.subjectId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let overrideSource = (matchedOverride?.source ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveVideoId: String
        if !isPrivate && overrideSource == "douban" && !overrideSubjectId.isEmpty {
            effectiveVideoId = "curated:douban:\(overrideSubjectId)"
        } else {
            effectiveVideoId = item.id
        }

        let decision = AnimeContextResolver.resolve(
            title: queryTitle,
            tag: item.episode.isEmpty ? nil : "续播 · \(item.episode)",
            remarks: item.line.isEmpty ? item.episode : item.line,
            wantMotionComic: matchedOverride.map(\.isMotionComic)
        )
        return RecentLandscapeQuery(
            queryTitle: queryTitle,
            effectiveYear: effectiveYear,
            backdropUrl: backdropUrl,
            videoId: effectiveVideoId,
            wantMotionComic: decision.isMotionComic,
            isAnime: decision.isAnime
        )
    }

    func configure(item: WatchHistoryItem, headers: [String: String], isPrivate: Bool) {
        let expectedKey = "\(item.key)|\(item.poster)|\(isPrivate ? 1 : 0)"
        let preserveExistingArtwork = (currentItemKey == expectedKey) && hasLoadedRealArtwork && thumbImageView.image != nil
        let preserveExistingLandscape = (currentItemKey == expectedKey) && hasLoadedLandscapeArtwork && thumbImageView.image != nil
        artworkGeneration &+= 1
        let expectedGen = artworkGeneration
        currentItemKey = expectedKey
        lastConfig = (item, headers, isPrivate)

        titleLabel.text = item.title
        let epTrim = item.episode.trimmingCharacters(in: .whitespacesAndNewlines)
        badgeLabel.text = epTrim.isEmpty ? "第 \(item.index + 1) 集" : epTrim

        let fraction = item.complete ? 1.0 : min(max(item.progressFraction, 0.0), 1.0)
        let showBar = item.duration > 0 && fraction > 0
        progressTrack.isHidden = !showBar
        currentProgressFraction = showBar ? CGFloat(max(fraction, 0.06)) : 0
        updateProgressFillFrame()

        imageToken?.cancel()
        imageToken = nil
        landscapeToken?.cancel()
        landscapeToken = nil
        isLoadingArtwork = false
        isLoadingLandscapeArtwork = false

        let query = Self.resolvedLandscapeQuery(for: item, isPrivate: isPrivate)
        let stageSize = thumbContainer.bounds.width > 1
            ? thumbContainer.bounds.size
            : CGSize(width: 142, height: 80)

        if let cachedLandscape = PosterImageLoader.shared.cachedLandscapeCardArtwork(
            urlString: item.poster,
            backdropUrl: query.backdropUrl,
            headers: headers,
            isPrivate: isPrivate,
            title: query.queryTitle,
            year: query.effectiveYear,
            maxPixelDimension: 780,
            wantMotionComic: query.wantMotionComic,
            isAnime: query.isAnime
        ) {
            rawArtwork = cachedLandscape
            PosterImageLoader.applyUpperThirdCinematicCrop(to: thumbImageView, image: cachedLandscape, stageSize: stageSize)
            thumbImageView.image = cachedLandscape
            hasLoadedRealArtwork = true
            hasLoadedLandscapeArtwork = true
            needsArtworkReload = false
            return
        }

        if let cached = PosterImageLoader.shared.cachedImage(
            urlString: item.poster,
            headers: headers,
            isPrivate: isPrivate,
            title: query.queryTitle,
            year: query.effectiveYear,
            maxPixelDimension: 420,
            preferPortrait: false,
            wantMotionComic: query.wantMotionComic,
            isAnime: query.isAnime
        ) {
            rawArtwork = cached
            PosterImageLoader.applyUpperThirdCinematicCrop(to: thumbImageView, image: cached, stageSize: stageSize)
            thumbImageView.image = cached
            hasLoadedRealArtwork = true
            let isLandscape = PosterImageLoader.isLandscapeCardImage(cached)
            hasLoadedLandscapeArtwork = isLandscape
            needsArtworkReload = false
            if !isLandscape && !isPrivate {
                startBackgroundLandscapeUpgrade(
                    item: item,
                    headers: headers,
                    query: query,
                    expectedKey: expectedKey,
                    expectedGen: expectedGen
                )
            }
            return
        }

        if preserveExistingArtwork {
            hasLoadedLandscapeArtwork = preserveExistingLandscape
            needsArtworkReload = false
            if !preserveExistingLandscape && !isPrivate {
                startBackgroundLandscapeUpgrade(
                    item: item,
                    headers: headers,
                    query: query,
                    expectedKey: expectedKey,
                    expectedGen: expectedGen
                )
            }
            return
        }

        hasLoadedRealArtwork = false
        hasLoadedLandscapeArtwork = false
        needsArtworkReload = true
        rawArtwork = nil
        thumbImageView.layer.contentsRect = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
        thumbImageView.image = PosterImageLoader.makeStudioPlaceholder(
            title: item.title,
            subtitle: item.episode,
            seed: item.key,
            aspectRatio: 16.0 / 9.0,
            includeText: false
        )

        let fallbackToStandardPoster: @MainActor () -> Void = { [weak self] in
            guard let self = self,
                  self.artworkGeneration == expectedGen,
                  self.currentItemKey == expectedKey,
                  !self.hasLoadedLandscapeArtwork
            else { return }
            guard !item.poster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !item.title.isEmpty else {
                return
            }
            self.isLoadingArtwork = true
            self.imageToken = PosterImageLoader.shared.loadImage(
                urlString: item.poster,
                headers: headers,
                isPrivate: isPrivate,
                title: query.queryTitle,
                year: query.effectiveYear,
                maxPixelDimension: 420,
                preferPortrait: false,
                wantMotionComic: query.wantMotionComic,
                isAnime: query.isAnime
            ) { [weak self] img in
                guard let self = self,
                      self.artworkGeneration == expectedGen,
                      self.currentItemKey == expectedKey
                else { return }
                self.isLoadingArtwork = false
                self.imageToken = nil
                if let img = img {
                    if self.hasLoadedLandscapeArtwork { return }
                    self.hasLoadedRealArtwork = true
                    self.hasLoadedLandscapeArtwork = PosterImageLoader.isLandscapeCardImage(img)
                    self.needsArtworkReload = false
                    self.applyArtwork(img)
                } else if !self.hasLoadedRealArtwork {
                    self.needsArtworkReload = true
                    self.rawArtwork = nil
                    self.thumbImageView.layer.contentsRect = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
                    self.thumbImageView.image = PosterImageLoader.makeStudioPlaceholder(
                        title: item.title,
                        subtitle: item.episode,
                        seed: item.key,
                        aspectRatio: 16.0 / 9.0,
                        includeText: true
                    )
                }
            }
        }

        let hasLandscapeSource = !(query.backdropUrl ?? "").isEmpty
            || (!isPrivate && !query.queryTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || PosterImageLoader.isLikelyDirectLandscapeOrLocalUrl(item.poster)
        if hasLandscapeSource {
            isLoadingLandscapeArtwork = true
            landscapeToken = PosterImageLoader.shared.loadLandscapeCardArtwork(
                urlString: item.poster,
                backdropUrl: query.backdropUrl,
                headers: headers,
                isPrivate: isPrivate,
                title: query.queryTitle,
                year: query.effectiveYear,
                videoId: query.videoId,
                maxPixelDimension: 780,
                priority: .visibleCard,
                wantMotionComic: query.wantMotionComic,
                isAnime: query.isAnime
            ) { [weak self] landscapeImage in
                guard let self = self,
                      self.artworkGeneration == expectedGen,
                      self.currentItemKey == expectedKey
                else { return }
                self.isLoadingLandscapeArtwork = false
                self.landscapeToken = nil
                if let landscapeImage = landscapeImage {
                    self.imageToken?.cancel()
                    self.imageToken = nil
                    self.isLoadingArtwork = false
                    self.hasLoadedRealArtwork = true
                    self.hasLoadedLandscapeArtwork = true
                    self.needsArtworkReload = false
                    self.applyArtwork(landscapeImage)
                } else if !self.hasLoadedRealArtwork {
                    fallbackToStandardPoster()
                }
            }
        } else {
            fallbackToStandardPoster()
        }
    }

    private func startBackgroundLandscapeUpgrade(
        item: WatchHistoryItem,
        headers: [String: String],
        query: RecentLandscapeQuery,
        expectedKey: String,
        expectedGen: UInt64
    ) {
        landscapeToken?.cancel()
        isLoadingLandscapeArtwork = true
        landscapeToken = PosterImageLoader.shared.loadLandscapeCardArtwork(
            urlString: item.poster,
            backdropUrl: query.backdropUrl,
            headers: headers,
            isPrivate: false,
            title: query.queryTitle,
            year: query.effectiveYear,
            videoId: query.videoId,
            maxPixelDimension: 780,
            priority: .visibleCard,
            wantMotionComic: query.wantMotionComic,
            isAnime: query.isAnime
        ) { [weak self] landscapeImage in
            guard let self = self,
                  self.artworkGeneration == expectedGen,
                  self.currentItemKey == expectedKey
            else { return }
            self.isLoadingLandscapeArtwork = false
            self.landscapeToken = nil
            guard let landscapeImage = landscapeImage else { return }
            self.imageToken?.cancel()
            self.imageToken = nil
            self.isLoadingArtwork = false
            self.hasLoadedRealArtwork = true
            self.hasLoadedLandscapeArtwork = true
            self.needsArtworkReload = false
            self.applyArtwork(landscapeImage)
        }
    }

    private func applyArtwork(_ image: UIImage) {
        rawArtwork = image
        let stageSize = thumbContainer.bounds.width > 1
            ? thumbContainer.bounds.size
            : CGSize(width: 142, height: 80)
        PosterImageLoader.applyUpperThirdCinematicCrop(to: thumbImageView, image: image, stageSize: stageSize)
        if UIAccessibility.isReduceMotionEnabled {
            thumbImageView.image = image
        } else {
            UIView.transition(
                with: thumbImageView,
                duration: 0.20,
                options: [.transitionCrossDissolve, .allowUserInteraction]
            ) {
                self.thumbImageView.image = image
            }
        }
    }

    func reloadArtworkIfNeeded(force: Bool = false) {
        guard let cfg = lastConfig,
              currentItemKey == "\(cfg.item.key)|\(cfg.item.poster)|\(cfg.isPrivate ? 1 : 0)"
        else {
            return
        }
        if hasLoadedRealArtwork && hasLoadedLandscapeArtwork && !force {
            return
        }
        let query = Self.resolvedLandscapeQuery(for: cfg.item, isPrivate: cfg.isPrivate)
        if !hasLoadedLandscapeArtwork,
           let cachedLandscape = PosterImageLoader.shared.cachedLandscapeCardArtwork(
               urlString: cfg.item.poster,
               backdropUrl: query.backdropUrl,
               headers: cfg.headers,
               isPrivate: cfg.isPrivate,
               title: query.queryTitle,
               year: query.effectiveYear,
               maxPixelDimension: 780,
               wantMotionComic: query.wantMotionComic,
               isAnime: query.isAnime
           ) {
            imageToken?.cancel()
            imageToken = nil
            landscapeToken?.cancel()
            landscapeToken = nil
            isLoadingArtwork = false
            isLoadingLandscapeArtwork = false
            hasLoadedRealArtwork = true
            hasLoadedLandscapeArtwork = true
            needsArtworkReload = false
            applyArtwork(cachedLandscape)
            return
        }
        if !hasLoadedRealArtwork,
           let cached = PosterImageLoader.shared.cachedImage(
               urlString: cfg.item.poster,
               headers: cfg.headers,
               isPrivate: cfg.isPrivate,
               title: query.queryTitle,
               year: query.effectiveYear,
               maxPixelDimension: 420,
               preferPortrait: false,
               wantMotionComic: query.wantMotionComic,
               isAnime: query.isAnime
           ) {
            imageToken?.cancel()
            imageToken = nil
            isLoadingArtwork = false
            hasLoadedRealArtwork = true
            let isLandscape = PosterImageLoader.isLandscapeCardImage(cached)
            hasLoadedLandscapeArtwork = isLandscape
            needsArtworkReload = false
            applyArtwork(cached)
            if !isLandscape && !cfg.isPrivate && !isLoadingLandscapeArtwork {
                artworkGeneration &+= 1
                startBackgroundLandscapeUpgrade(
                    item: cfg.item,
                    headers: cfg.headers,
                    query: query,
                    expectedKey: currentItemKey,
                    expectedGen: artworkGeneration
                )
            }
            return
        }
        if hasLoadedRealArtwork && !hasLoadedLandscapeArtwork {
            guard force, !cfg.isPrivate, !isLoadingLandscapeArtwork else { return }
            artworkGeneration &+= 1
            startBackgroundLandscapeUpgrade(
                item: cfg.item,
                headers: cfg.headers,
                query: query,
                expectedKey: currentItemKey,
                expectedGen: artworkGeneration
            )
            return
        }
        guard needsArtworkReload, (force || (!isLoadingArtwork && !isLoadingLandscapeArtwork)) else {
            return
        }
        configure(item: cfg.item, headers: cfg.headers, isPrivate: cfg.isPrivate)
    }
}

private final class MineRecentWatchStripCell: UITableViewCell, UICollectionViewDataSource, UICollectionViewDelegate {
    static let reuseIdentifier = "MineRecentWatchStripCell"

    private let headerLabel = UILabel()
    private let viewAllButton = UIButton(type: .system)
    private var collectionView: UICollectionView!

    private var items: [WatchHistoryItem] = []
    private var lastItemsSignature: String = ""
    private var headersProvider: ((String) -> [String: String])?
    private var isPrivateProvider: ((String) -> Bool)?
    var onSelectHistory: ((WatchHistoryItem, UIView?) -> Void)?
    var onViewAllTapped: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = MarcoColors.cardSurface
        selectionStyle = .none
        accessibilityIdentifier = "marco.mine.recent_watch_strip"

        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.text = "继续观看"
        headerLabel.font = MarcoTypography.cardTitle
        headerLabel.textColor = MarcoColors.primaryText
        contentView.addSubview(headerLabel)

        viewAllButton.translatesAutoresizingMaskIntoConstraints = false
        viewAllButton.setTitle("全部记录 ›", for: .normal)
        viewAllButton.titleLabel?.font = MarcoTypography.captionSemibold
        viewAllButton.setTitleColor(MarcoColors.accentTint, for: .normal)
        viewAllButton.addTarget(self, action: #selector(handleViewAllTap), for: .touchUpInside)
        contentView.addSubview(viewAllButton)

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 142, height: 104)
        layout.minimumLineSpacing = 10
        layout.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(RecentWatchMiniCardCell.self, forCellWithReuseIdentifier: RecentWatchMiniCardCell.reuseIdentifier)
        contentView.addSubview(collectionView)

        let cvBottom = collectionView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        cvBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),

            viewAllButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            viewAllButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            collectionView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 10),
            collectionView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: 108),
            cvBottom,
        ])
    }

    @objc private func handleViewAllTap() {
        MarcoHaptics.selection()
        onViewAllTapped?()
    }

    private static func makeItemsSignature(_ items: [WatchHistoryItem]) -> String {
        items.map { item in
            "\(item.key)|\(item.id)|\(item.episode)|\(item.index)|\(item.position)|\(item.duration)|\(item.complete ? 1 : 0)|\(item.poster)"
        }.joined(separator: "||")
    }

    func configure(
        items: [WatchHistoryItem],
        headersProvider: @escaping (String) -> [String: String],
        isPrivateProvider: @escaping (String) -> Bool
    ) {
        let sliced = Array(items.prefix(12))
        let nextSignature = Self.makeItemsSignature(sliced)
        self.headersProvider = headersProvider
        self.isPrivateProvider = isPrivateProvider
        guard nextSignature != lastItemsSignature else { return }
        self.lastItemsSignature = nextSignature
        self.items = sliced
        collectionView.reloadData()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: RecentWatchMiniCardCell.reuseIdentifier,
            for: indexPath
        ) as! RecentWatchMiniCardCell
        let item = items[indexPath.item]
        cell.configure(
            item: item,
            headers: headersProvider?(item.site) ?? [:],
            isPrivate: isPrivateProvider?(item.site) ?? false
        )
        return cell
    }

    func reloadVisibleArtworkIfNeeded(force: Bool = false) {
        for cell in collectionView.visibleCells {
            (cell as? RecentWatchMiniCardCell)?.reloadArtworkIfNeeded(force: force)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < items.count else { return }
        MarcoHaptics.selection()
        let cell = collectionView.cellForItem(at: indexPath) as? RecentWatchMiniCardCell
        onSelectHistory?(items[indexPath.item], cell?.zoomSourceView)
    }
}

private final class MineBentoTileControl: UIControl {
    let iconBadge = MarcoGradientSquircleView(cornerRadius: 10, iconSize: 20)
    let badgePill = UIView()
    let badgeLabel = UILabel()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let chevronView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = MarcoColors.cardSurface
        applyContinuousCorners(MarcoRadii.card)
        applyHairlineBorder()

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.isUserInteractionEnabled = false
        addSubview(iconBadge)

        badgePill.translatesAutoresizingMaskIntoConstraints = false
        badgePill.backgroundColor = MarcoColors.subtleFill
        badgePill.applyContinuousCorners(10)
        badgePill.isUserInteractionEnabled = false
        addSubview(badgePill)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = MarcoTypography.monospacedDigits(size: 11.5, weight: .semibold, textStyle: .caption2)
        badgeLabel.textColor = MarcoColors.secondaryText
        badgeLabel.numberOfLines = 1
        badgeLabel.adjustsFontSizeToFitWidth = true
        badgeLabel.minimumScaleFactor = 0.75
        badgePill.addSubview(badgeLabel)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = MarcoSymbols.image("chevron.right", pointSize: 11, weight: .semibold, hierarchicalColor: MarcoColors.tertiaryText)
        chevronView.contentMode = .scaleAspectFit
        chevronView.isUserInteractionEnabled = false
        addSubview(chevronView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.isUserInteractionEnabled = false
        addSubview(titleLabel)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.numberOfLines = 2
        subtitleLabel.isUserInteractionEnabled = false
        addSubview(subtitleLabel)

        addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
        addTarget(self, action: #selector(handlePressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])

        let tileMinH = heightAnchor.constraint(greaterThanOrEqualToConstant: 112)
        tileMinH.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            tileMinH,

            iconBadge.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            iconBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconBadge.widthAnchor.constraint(equalToConstant: 38),
            iconBadge.heightAnchor.constraint(equalToConstant: 38),

            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            chevronView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 12),

            badgePill.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -6),
            badgePill.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            badgePill.leadingAnchor.constraint(greaterThanOrEqualTo: iconBadge.trailingAnchor, constant: 8),
            badgePill.heightAnchor.constraint(equalToConstant: 21),

            badgeLabel.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgePill.trailingAnchor, constant: -8),
            badgeLabel.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: iconBadge.bottomAnchor, constant: 13),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -13),
        ])
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyHairlineBorder(color: MarcoColors.hairlineBorder.resolvedColor(with: traitCollection))
        }
    }

    @objc private func handlePressDown() {
        MarcoMotion.animateSpring(duration: 0.20, dampingRatio: 0.80) {
            self.transform = CGAffineTransform(scaleX: 0.968, y: 0.968)
        }
    }

    @objc private func handlePressUp() {
        MarcoMotion.animateSpring(duration: 0.30, dampingRatio: 0.76) {
            self.transform = .identity
        }
    }
}

private final class MineBentoDualCardCell: UITableViewCell {
    static let reuseIdentifier = "MineBentoDualCardCell"

    private let gridStack = UIStackView()
    private let hubTile = MineBentoTileControl()
    private let reportTile = MineBentoTileControl()

    var onOpenHub: (() -> Void)?
    var onOpenViewingReport: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        let clearBg = UIView()
        clearBg.backgroundColor = .clear
        backgroundView = clearBg
        selectedBackgroundView = UIView()
        selectionStyle = .none

        hubTile.translatesAutoresizingMaskIntoConstraints = false
        hubTile.accessibilityIdentifier = "marco.mine.bento.library_hub"
        hubTile.addTarget(self, action: #selector(handleHubTap), for: .touchUpInside)

        reportTile.translatesAutoresizingMaskIntoConstraints = false
        reportTile.accessibilityIdentifier = "marco.mine.row.viewingYear"
        reportTile.addTarget(self, action: #selector(handleReportTap), for: .touchUpInside)

        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridStack.axis = .horizontal
        gridStack.spacing = 12
        gridStack.distribution = .fillEqually
        gridStack.addArrangedSubview(hubTile)
        gridStack.addArrangedSubview(reportTile)
        contentView.addSubview(gridStack)

        let gridBottom = gridStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
        gridBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            gridStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            gridStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            gridStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            gridBottom,
        ])
    }

    func configure(
        favoritesCount: Int,
        historyCount: Int,
        reportBadgeText: String,
        reportSubtitle: String,
        isPrivacyMode: Bool
    ) {
        let hubImg = MarcoSymbols.image("rectangle.stack.fill", pointSize: 18, weight: .semibold, hierarchicalColor: .white)
        hubTile.iconBadge.configure(
            colorStart: UIColor(red: 0.96, green: 0.32, blue: 0.44, alpha: 1.0),
            colorEnd: UIColor(red: 0.24, green: 0.46, blue: 0.96, alpha: 1.0),
            image: hubImg,
            iconSize: 20,
            cornerRadius: 10
        )
        hubTile.titleLabel.text = isPrivacyMode ? "隐私片库" : "收藏与历史"
        let total = favoritesCount + (isPrivacyMode ? 0 : historyCount)
        hubTile.badgeLabel.text = "\(total)"
        hubTile.subtitleLabel.text = isPrivacyMode
            ? "私密收藏 \(favoritesCount) 部 · 历史零留痕"
            : "收藏 \(favoritesCount) · 历史 \(historyCount)"

        let reportImg = MarcoSymbols.image("chart.bar.fill", pointSize: 18, weight: .semibold, hierarchicalColor: .white)
        reportTile.iconBadge.configure(
            colorStart: UIColor(red: 0.07, green: 0.71, blue: 0.68, alpha: 1.0),
            colorEnd: UIColor(red: 0.05, green: 0.38, blue: 0.64, alpha: 1.0),
            image: reportImg,
            iconSize: 20,
            cornerRadius: 10
        )
        reportTile.titleLabel.text = "观影报告"
        reportTile.badgeLabel.text = reportBadgeText
        reportTile.subtitleLabel.text = reportSubtitle
        reportTile.alpha = isPrivacyMode ? 0.58 : 1.0
    }

    @objc private func handleHubTap() {
        MarcoHaptics.selection()
        onOpenHub?()
    }

    @objc private func handleReportTap() {
        MarcoHaptics.selection()
        onOpenViewingReport?()
    }
}

private final class MineAssetRowCell: UITableViewCell {
    static let reuseIdentifier = "MineAssetRowCell"

    private let iconBadge = MarcoGradientSquircleView(cornerRadius: 9, iconSize: 18)
    private let titleLabel = UILabel()
    private let countPillView = UIView()
    private let countLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = MarcoColors.cardSurface
        accessoryType = .disclosureIndicator

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconBadge)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = MarcoTypography.body
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        contentView.addSubview(titleLabel)

        countPillView.translatesAutoresizingMaskIntoConstraints = false
        countPillView.applyContinuousCorners(11)
        countPillView.setContentHuggingPriority(.required, for: .horizontal)
        countPillView.setContentCompressionResistancePriority(.required, for: .horizontal)
        contentView.addSubview(countPillView)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = MarcoTypography.monospacedDigits(size: 13, weight: .semibold, textStyle: .footnote)
        countLabel.textColor = MarcoColors.secondaryText
        countLabel.textAlignment = .center
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countPillView.addSubview(countLabel)

        let minH = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 54)
        minH.priority = .defaultHigh

        NSLayoutConstraint.activate([
            minH,
            iconBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            iconBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 36),
            iconBadge.heightAnchor.constraint(equalToConstant: 36),

            countPillView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            countPillView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            countPillView.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
            countPillView.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),

            countLabel.topAnchor.constraint(equalTo: countPillView.topAnchor, constant: 3),
            countLabel.bottomAnchor.constraint(equalTo: countPillView.bottomAnchor, constant: -3),
            countLabel.leadingAnchor.constraint(equalTo: countPillView.leadingAnchor, constant: 8),
            countLabel.trailingAnchor.constraint(equalTo: countPillView.trailingAnchor, constant: -8),

            titleLabel.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPillView.leadingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    func configure(
        title: String,
        countText: String,
        symbol: String,
        colorStart: UIColor,
        colorEnd: UIColor,
        accessibilityId: String
    ) {
        accessibilityIdentifier = accessibilityId
        titleLabel.text = title
        countLabel.text = countText
        let numericCount = Int(countText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let hasItems = numericCount > 0
        countPillView.isHidden = !hasItems
        countPillView.backgroundColor = hasItems ? MarcoColors.subtleFill : .clear
        countLabel.textColor = hasItems ? MarcoColors.primaryText : MarcoColors.tertiaryText
        let img = MarcoSymbols.image(symbol, pointSize: 17, weight: .semibold, hierarchicalColor: .white)
        iconBadge.configure(
            colorStart: colorStart,
            colorEnd: colorEnd,
            image: img,
            iconSize: 19,
            cornerRadius: 9
        )
    }
}

private final class MineMediaLibraryRowCell: UITableViewCell {
    static let reuseIdentifier = "MineMediaLibraryRowCell"

    private let iconBadge = MarcoGradientSquircleView(cornerRadius: 9, iconSize: 22)
    private let rowStack = UIStackView()
    private let textStack = UIStackView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let statusPillView = UIView()
    private let statusLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = MarcoColors.cardSurface
        accessoryType = .disclosureIndicator

        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconBadge)

        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .horizontal
        rowStack.spacing = 8
        rowStack.alignment = .center
        contentView.addSubview(rowStack)

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.alignment = .fill
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        titleLabel.font = MarcoTypography.body
        titleLabel.textColor = MarcoColors.primaryText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = MarcoTypography.caption
        subtitleLabel.textColor = MarcoColors.secondaryText
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail

        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        statusPillView.translatesAutoresizingMaskIntoConstraints = false
        statusPillView.backgroundColor = MarcoColors.success.withAlphaComponent(0.14)
        statusPillView.applyContinuousCorners(9)
        statusPillView.setContentHuggingPriority(.required, for: .horizontal)
        statusPillView.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusPillView.isHidden = true

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
        statusLabel.textColor = MarcoColors.success
        statusLabel.numberOfLines = 1
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusPillView.addSubview(statusLabel)

        rowStack.addArrangedSubview(textStack)
        rowStack.addArrangedSubview(statusPillView)

        let minH = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 58)
        minH.priority = .defaultHigh
        let rowBottom = rowStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -9)
        rowBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            minH,
            iconBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            iconBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 36),
            iconBadge.heightAnchor.constraint(equalToConstant: 36),

            statusLabel.topAnchor.constraint(equalTo: statusPillView.topAnchor, constant: 3),
            statusLabel.bottomAnchor.constraint(equalTo: statusPillView.bottomAnchor, constant: -3),
            statusLabel.leadingAnchor.constraint(equalTo: statusPillView.leadingAnchor, constant: 7),
            statusLabel.trailingAnchor.constraint(equalTo: statusPillView.trailingAnchor, constant: -7),

            rowStack.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 12),
            rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            rowStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            rowStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 9),
            rowBottom,
        ])
    }

    func configure(
        brand: MarcoResourceBrandIcon,
        title: String,
        subtitle: String,
        statusBadgeText: String? = nil,
        accessibilityId: String? = nil
    ) {
        accessibilityIdentifier = accessibilityId
        titleLabel.text = title
        titleLabel.font = MarcoTypography.body
        titleLabel.textColor = MarcoColors.primaryText
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        if let badge = statusBadgeText, !badge.isEmpty {
            statusLabel.text = badge
            statusPillView.isHidden = false
        } else {
            statusLabel.text = nil
            statusPillView.isHidden = true
        }
        iconBadge.configure(brand: brand, iconSize: 24, cornerRadius: 9)
        accessoryType = .disclosureIndicator
    }

    func configureAddAction() {
        accessibilityIdentifier = "marco.mine.add_resource_button"
        titleLabel.text = "添加个人资源库"
        titleLabel.font = MarcoTypography.bodySemibold
        titleLabel.textColor = MarcoColors.accentTint
        subtitleLabel.text = "Emby · Jellyfin · Plex · WebDAV · SMB · AList"
        subtitleLabel.isHidden = false
        statusLabel.text = nil
        statusPillView.isHidden = true
        let plusImg = MarcoSymbols.image("plus.circle.fill", pointSize: 18, weight: .semibold, hierarchicalColor: .white)
        iconBadge.configure(
            colorStart: MarcoColors.accentTint,
            colorEnd: MarcoColors.accentTint.withAlphaComponent(0.78),
            image: plusImg,
            iconSize: 20,
            cornerRadius: 9
        )
        accessoryType = .disclosureIndicator
    }
}

/// Nonisolated bridge so Objective-C `NSItemProvider` completion blocks
/// (invoked on background queues) never inherit `@MainActor` isolation under Swift 6 SE-0423.
private enum AvatarItemProviderLoader {
    static func loadCroppedAvatarJpeg(
        from provider: NSItemProvider,
        targetSize: CGFloat,
        completion: @escaping @Sendable (Data) -> Void
    ) {
        if provider.canLoadObject(ofClass: UIImage.self) {
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let rawImage = object as? UIImage,
                      let jpegData = MineAvatarArtworkRenderer.centerSquareCroppedJpegData(from: rawImage, targetSize: targetSize)
                else { return }
                completion(jpegData)
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data = data,
                      let rawImage = UIImage(data: data),
                      let jpegData = MineAvatarArtworkRenderer.centerSquareCroppedJpegData(from: rawImage, targetSize: targetSize)
                else { return }
                completion(jpegData)
            }
        }
    }
}

// MARK: - Apple Settings-Style Personal Center ("我的") View Controller

public final class LibraryViewController: UIViewController,
    UITableViewDataSource,
    UITableViewDelegate,
    UITableViewDragDelegate,
    UITableViewDropDelegate,
    PHPickerViewControllerDelegate {

    private enum MineCenterRow: Equatable {
        case recentWatch
        case downloads
    }

    private let mediaLibrariesSection = 3
    private let store: AppStateStore

    private let inlineHeaderView = MarcoInlinePageHeaderView(title: "我的")
    private var usesExternalEditorialTopBar: Bool = false

    public func setEditorialTopBarMode(_ active: Bool) {
        guard usesExternalEditorialTopBar != active else { return }
        usesExternalEditorialTopBar = active
        guard isViewLoaded else { return }
        applyAdaptiveHeaderLayout(for: traitCollection)
    }
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    private var compactHeaderConstraints: [NSLayoutConstraint] = []
    private var duoHeaderCenterYConstraint: NSLayoutConstraint?
    private var duoHeaderHeightConstraint: NSLayoutConstraint?
    private var duoHeaderLeadingConstraint: NSLayoutConstraint?
    private var duoHeaderTrailingConstraint: NSLayoutConstraint?
    private var compactTableTopConstraint: NSLayoutConstraint?
    private var duoTableTopConstraint: NSLayoutConstraint?
    private var regularTableTopConstraint: NSLayoutConstraint?
    private var tableLeadingConstraint: NSLayoutConstraint?
    private var tableTrailingConstraint: NSLayoutConstraint?
    private var isRegularHeaderLayoutActive: Bool?

    private var recentWatchHistory: [WatchHistoryItem] = []
    private var committedCenterRows: [MineCenterRow] = [.downloads]
    private var favoritesCount: Int = 0
    private var downloadsCount: Int = 0
    private var downloadsCountTask: Task<Void, Never>?
    private var mountedMediaEntries: [MountedMediaLibraryEntry] = []
    private var pendingShortcutSegment: Int?
    private var needsDataRefresh = false
    private var hasLoadedInitialData = false
    private var isPerformingLocalLibraryReorder = false

    // MARK: - Testing Hooks

    public var pageTitleTopViewForTesting: UIView {
        inlineHeaderView.isHidden ? view : inlineHeaderView.titleLabelForTesting
    }

    public var tableViewForTesting: UITableView {
        tableView
    }

    public var profileNicknameForTesting: String {
        store.storage.userProfile().nickname
    }

    public var profileGreetingForTesting: String {
        UserProfile.timeOfDayGreeting(isPrivate: store.isPrivacySpaceUnlocked).title
    }

    public var mountedMediaLibraryCountForTesting: Int {
        refreshMountedLibrariesSync()
        return mountedMediaEntries.count
    }

    @discardableResult
    public func openPersonalMediaLibraryForTesting(at index: Int) -> UIViewController? {
        refreshMountedLibrariesSync()
        guard index >= 0, index < mountedMediaEntries.count else { return nil }
        let entry = mountedMediaEntries[index]
        let vc = makeBrowserViewController(for: entry)
        navigationController?.pushViewController(vc, animated: false)
        return vc
    }

    // MARK: - Init

    private var networkObserver: NSObjectProtocol?
    private var postureObserver: NSObjectProtocol?
    private var artworkResolveObserver: NSObjectProtocol?

    public init(store: AppStateStore = .shared) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        downloadsCountTask?.cancel()
        if let observer = networkObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = postureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = artworkResolveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Dock Long-Press Compatibility API

    public func selectSegment(_ index: Int) {
        guard isViewLoaded else {
            pendingShortcutSegment = index
            return
        }
        applySegmentShortcut(index)
    }

    private func applySegmentShortcut(_ index: Int) {
        switch index {
        case 0:
            pushAssetSubController(FavoritesHistoryHubViewController(store: store, initialSegment: .favorites))
        case 1:
            pushAssetSubController(FavoritesHistoryHubViewController(store: store, initialSegment: .history))
        case 2:
            pushAssetSubController(DownloadsManagerViewController(store: store))
        case 3:
            navigationController?.popToViewController(self, animated: false)
            scrollToPersonalMediaLibrariesSection()
        default:
            break
        }
    }

    private func scrollToPersonalMediaLibrariesSection() {
        guard tableView.numberOfSections > mediaLibrariesSection,
              tableView.numberOfRows(inSection: mediaLibrariesSection) > 0
        else { return }
        tableView.scrollToRow(at: IndexPath(row: 0, section: mediaLibrariesSection), at: .top, animated: true)
    }

    private func pushAssetSubController(_ controller: UIViewController) {
        guard let nav = navigationController else { return }
        if nav.topViewController !== self {
            nav.popToViewController(self, animated: false)
        }
        nav.pushViewController(controller, animated: true)
    }

    public func presentAddResourceLibrary() {
        MarcoHaptics.selection()
        AddResourceLibraryViewController.presentSheet(from: self, store: store)
    }

    // MARK: - Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "我的"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = MarcoColors.canvasBackground

        setupViews()
        setupHeaderActions()
        if #available(iOS 15.0, *) {
            setContentScrollView(tableView, for: .all)
        }
        applyAdaptiveHeaderLayout(for: traitCollection)
        observeUpdates()
        hasLoadedInitialData = true
        needsDataRefresh = false
        reloadAllData()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAdaptiveHeaderLayout(for: traitCollection)
        if needsDataRefresh || !hasLoadedInitialData {
            hasLoadedInitialData = true
            needsDataRefresh = false
            reloadAllData()
        } else {
            refreshDownloadsCountSilently()
            refreshProfileCardGreetingSilently()
        }
        reloadVisibleRecentArtworkIfNeeded()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyAdaptiveHeaderLayout(for: traitCollection)
        handleGreetingRefreshNeeded()
        if let pending = pendingShortcutSegment {
            pendingShortcutSegment = nil
            applySegmentShortcut(pending)
        }
    }

    public override func updateViewConstraints() {
        MarcoFormFactorPostureCoordinator.shared.touchReservedRegionsForUIKitTracking(on: view)
        super.updateViewConstraints()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyAdaptiveHeaderLayout(for: traitCollection)
    }

    public override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applyAdaptiveHeaderLayout(for: traitCollection)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded else { return }
        if previousTraitCollection?.horizontalSizeClass != traitCollection.horizontalSizeClass
            || previousTraitCollection?.verticalSizeClass != traitCollection.verticalSizeClass
        {
            applyAdaptiveHeaderLayout(for: traitCollection)
        }
    }

    // MARK: - View Setup

    private func setupViews() {
        inlineHeaderView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inlineHeaderView)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = MarcoColors.canvasBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 6))
        tableView.contentInset.bottom = 32
        tableView.verticalScrollIndicatorInsets.bottom = 32
        tableView.dataSource = self
        tableView.delegate = self
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        tableView.register(MineCompanionCell.self, forCellReuseIdentifier: MineCompanionCell.reuseIdentifier)
        tableView.register(MineBentoDualCardCell.self, forCellReuseIdentifier: MineBentoDualCardCell.reuseIdentifier)
        tableView.register(MineRecentWatchStripCell.self, forCellReuseIdentifier: MineRecentWatchStripCell.reuseIdentifier)
        tableView.register(MineAssetRowCell.self, forCellReuseIdentifier: MineAssetRowCell.reuseIdentifier)
        tableView.register(MineMediaLibraryRowCell.self, forCellReuseIdentifier: MineMediaLibraryRowCell.reuseIdentifier)
        view.addSubview(tableView)

        let guide = view.safeAreaLayoutGuide
        compactTableTopConstraint = tableView.topAnchor.constraint(equalTo: inlineHeaderView.bottomAnchor, constant: 4)
        duoTableTopConstraint = tableView.topAnchor.constraint(equalTo: view.topAnchor, constant: 76.0)
        regularTableTopConstraint = tableView.topAnchor.constraint(equalTo: guide.topAnchor)

        compactHeaderConstraints = [
            inlineHeaderView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            inlineHeaderView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            inlineHeaderView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
        ]

        let duoCY = inlineHeaderView.centerYAnchor.constraint(equalTo: view.topAnchor, constant: 48.0)
        let duoH = inlineHeaderView.heightAnchor.constraint(equalToConstant: 44.0)
        duoH.priority = UILayoutPriority(999)
        let duoLead = inlineHeaderView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20.0)
        let duoTrail = inlineHeaderView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -116.0)
        duoHeaderCenterYConstraint = duoCY
        duoHeaderHeightConstraint = duoH
        duoHeaderLeadingConstraint = duoLead
        duoHeaderTrailingConstraint = duoTrail

        let tLead = tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let tTrail = tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        tableLeadingConstraint = tLead
        tableTrailingConstraint = tTrail

        NSLayoutConstraint.activate(compactHeaderConstraints + [
            tLead,
            tTrail,
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupHeaderActions() {
        let addItem = UIBarButtonItem(
            image: MarcoSymbols.image("plus", pointSize: 17, weight: .semibold),
            style: .plain,
            target: self,
            action: #selector(handleAddResourceLibraryTapped)
        )
        addItem.accessibilityLabel = "添加个人资源库"
        navigationItem.rightBarButtonItem = addItem

        let addGlassBtn = MarcoInlinePageHeaderView.makeGlassActionButton(
            symbol: "plus",
            title: nil,
            accessibilityLabel: "添加个人资源库"
        ) { [weak self] in
            self?.presentAddResourceLibrary()
        }
        inlineHeaderView.setTrailingViews([addGlassBtn])
    }

    @objc private func handleAddResourceLibraryTapped() {
        presentAddResourceLibrary()
    }

    private func applyAdaptiveHeaderLayout(for traits: UITraitCollection) {
        let snapshot = MarcoFormFactorPostureCoordinator.shared.snapshot(for: self)
        let isPadRegularNav = snapshot.usesTopGlassCapsuleNav
            || (!snapshot.isAnyDuoPosture && traits.horizontalSizeClass == .regular)
        isRegularHeaderLayoutActive = isPadRegularNav

        let hideInlineTitle = isPadRegularNav || usesExternalEditorialTopBar
        inlineHeaderView.isHidden = hideInlineTitle

        if snapshot.isAnyDuoPosture && !isPadRegularNav {
            NSLayoutConstraint.deactivate(compactHeaderConstraints)
            compactTableTopConstraint?.isActive = false
            let header = snapshot.statusHeaderGeometry
            let row1CenterY = CGFloat(header.rowCenterY > 0.0 ? header.rowCenterY : Double(snapshot.topRowCenterY > 0 ? snapshot.topRowCenterY : 48.0))
            let belowStatusMinY = max(CGFloat(header.contentBelowStatusMinY), row1CenterY + 22.0)
            let physSafeLeft = view.window?.safeAreaInsets.left ?? view.safeAreaInsets.left
            let physSafeRight = view.window?.safeAreaInsets.right ?? view.safeAreaInsets.right
            let dockBand = CGFloat(DuoPostureLayoutMath.defaultVerticalDockPhysicalBandWidth)

            let leadAvoid = max(20.0, CGFloat(header.topRowLeadingAvoidance))
            let trailAvoid = max(20.0, CGFloat(header.topRowTrailingAvoidance))

            if let cy = duoHeaderCenterYConstraint {
                if abs(cy.constant - row1CenterY) > 0.5 { cy.constant = row1CenterY }
                cy.isActive = true
            }
            if let h = duoHeaderHeightConstraint {
                if abs(h.constant - 44.0) > 0.5 { h.constant = 44.0 }
                h.isActive = true
            }
            if let lead = duoHeaderLeadingConstraint {
                if abs(lead.constant - leadAvoid) > 0.5 { lead.constant = leadAvoid }
                lead.isActive = true
            }
            if let trail = duoHeaderTrailingConstraint {
                if abs(trail.constant - (-trailAvoid)) > 0.5 { trail.constant = -trailAvoid }
                trail.isActive = true
            }
            if usesExternalEditorialTopBar {
                duoTableTopConstraint?.isActive = false
                regularTableTopConstraint?.isActive = true
            } else {
                regularTableTopConstraint?.isActive = false
                if let tableTop = duoTableTopConstraint {
                    if abs(tableTop.constant - belowStatusMinY) > 0.5 { tableTop.constant = belowStatusMinY }
                    tableTop.isActive = true
                }
            }

            // Guarantee non-double-indented clearance on the vertical dock edge (`max(physicalSafeEdge, 84pt) + 16pt`
            // total because `.insetGrouped` adds 16pt inner horizontal margin when `insetsContentViewsToSafeArea = false`).
            tableView.insetsContentViewsToSafeArea = false
            let tableLead: CGFloat = (snapshot.usesVerticalSideDock && snapshot.verticalBarEdge == .leading)
                ? max(physSafeLeft, dockBand)
                : 0.0
            let tableTrail: CGFloat = (snapshot.usesVerticalSideDock && snapshot.verticalBarEdge == .trailing)
                ? -max(physSafeRight, dockBand)
                : 0.0
            if let tl = tableLeadingConstraint, abs(tl.constant - tableLead) > 0.5 {
                tl.constant = tableLead
            }
            if let tt = tableTrailingConstraint, abs(tt.constant - tableTrail) > 0.5 {
                tt.constant = tableTrail
            }
        } else {
            duoHeaderCenterYConstraint?.isActive = false
            duoHeaderHeightConstraint?.isActive = false
            duoHeaderLeadingConstraint?.isActive = false
            duoHeaderTrailingConstraint?.isActive = false
            duoTableTopConstraint?.isActive = false
            regularTableTopConstraint?.isActive = hideInlineTitle
            compactTableTopConstraint?.isActive = !hideInlineTitle
            NSLayoutConstraint.activate(compactHeaderConstraints)
            tableView.insetsContentViewsToSafeArea = true
            if let tl = tableLeadingConstraint, abs(tl.constant - 0.0) > 0.5 {
                tl.constant = 0.0
            }
            if let tt = tableTrailingConstraint, abs(tt.constant - 0.0) > 0.5 {
                tt.constant = 0.0
            }
        }

        let bottomInset: CGFloat = snapshot.usesBottomFloatingDock ? 96.0 : (isPadRegularNav ? 24.0 : 32.0)
        if abs(tableView.contentInset.bottom - bottomInset) > 0.5 {
            tableView.contentInset.bottom = bottomInset
            tableView.verticalScrollIndicatorInsets.bottom = bottomInset
        }
    }

    private func reloadVisibleRecentArtworkIfNeeded(force: Bool = false) {
        guard isViewLoaded else { return }
        for cell in tableView.visibleCells {
            (cell as? MineRecentWatchStripCell)?.reloadVisibleArtworkIfNeeded(force: force)
        }
    }

    // MARK: - Observation & Data Loading

    private func observeUpdates() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoStateDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoPrivacyDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handleStateChanged), name: .marcoDownloadsDidChange, object: nil)
        nc.addObserver(self, selector: #selector(handleGreetingRefreshNeeded), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleGreetingRefreshNeeded), name: UIApplication.significantTimeChangeNotification, object: nil)
        postureObserver = nc.addObserver(
            forName: .marcoDevicePostureDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isViewLoaded else { return }
                self.applyAdaptiveHeaderLayout(for: self.traitCollection)
            }
        }
        networkObserver = nc.addObserver(
            forName: .marcoNetworkEnvironmentDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadVisibleRecentArtworkIfNeeded(force: true)
            }
        }
        artworkResolveObserver = nc.addObserver(
            forName: .marcoPosterArtworkDidResolve,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isViewLoaded, self.view.window != nil else { return }
                self.reloadVisibleRecentArtworkIfNeeded()
            }
        }
    }

    private var greetingTimer: Timer?

    @objc private func handleGreetingRefreshNeeded() {
        greetingTimer?.invalidate()
        guard viewIfLoaded?.window != nil else { return }
        refreshProfileCardGreetingSilently()
        guard let next = Calendar.current.dateInterval(of: .hour, for: Date())?.end else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleGreetingRefreshNeeded() }
        }
        greetingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        greetingTimer?.invalidate()
        greetingTimer = nil
    }

    private func refreshProfileCardGreetingSilently() {
        guard isViewLoaded, view.window != nil,
              tableView.numberOfSections > 0,
              tableView.numberOfRows(inSection: 0) > 0
        else { return }
        let idx = IndexPath(row: 0, section: 0)
        if let cell = tableView.cellForRow(at: idx) as? MineCompanionCell {
            let profile = store.storage.userProfile()
            let greeting = UserProfile.timeOfDayGreeting(isPrivate: store.isPrivacySpaceUnlocked)
            let photo = store.storage.customAvatarFileURL().map { _ in
                MineAvatarArtworkRenderer.loadDisplayAvatar(for: profile, storage: store.storage, pointSize: 30)
            }
            cell.configure(
                profile: profile,
                greeting: greeting,
                progress: store.storage.mascotProgress(config: store.config),
                photo: photo
            )
        }
    }

    @objc private func handleStateChanged() {
        if isPerformingLocalLibraryReorder { return }
        if viewIfLoaded?.window == nil {
            needsDataRefresh = true
            return
        }
        needsDataRefresh = false
        reloadAllData()
    }

    private func refreshMountedLibrariesSync() {
        mountedMediaEntries = store.mountedMediaLibraries()
    }

    private func computeCenterRows() -> [MineCenterRow] {
        var rows: [MineCenterRow] = []
        if !recentWatchHistory.isEmpty {
            rows.append(.recentWatch)
        }
        rows.append(.downloads)
        return rows
    }

    private func configureDownloadsAssetRowCell(_ cell: MineAssetRowCell) {
        cell.configure(
            title: "离线下载管理",
            countText: "\(downloadsCount)",
            symbol: "arrow.down.circle.fill",
            colorStart: UIColor(red: 0.16, green: 0.72, blue: 0.44, alpha: 1.0),
            colorEnd: UIColor(red: 0.08, green: 0.56, blue: 0.34, alpha: 1.0),
            accessibilityId: "marco.mine.row.downloads"
        )
    }

    private func reloadAllData() {
        downloadsCountTask?.cancel()
        refreshMountedLibrariesSync()
        recentWatchHistory = store.isPrivacySpaceUnlocked ? [] : store.visibleWatchHistory()
        committedCenterRows = computeCenterRows()

        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode {
            favoritesCount = SimulatorDemoFixtures.favorites.count
            downloadsCount = SimulatorDemoFixtures.downloads.count
            tableView.reloadData()
            return
        }
        #endif

        if store.isPrivacySpaceUnlocked {
            favoritesCount = store.storage.privateFavorites().count
            downloadsCount = 0
            tableView.reloadData()
            return
        }

        favoritesCount = store.storage.visiblePublicFavorites(for: store.config).count
        downloadsCount = store.storage.downloadTasks().filter { !DownloadManager.isTaskPrivate($0) }.count
        tableView.reloadData()

        refreshDownloadsCountSilently()
    }

    private func refreshDownloadsCountSilently() {
        downloadsCountTask?.cancel()
        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode {
            downloadsCount = SimulatorDemoFixtures.downloads.count
            return
        }
        #endif
        if store.isPrivacySpaceUnlocked {
            if downloadsCount != 0 {
                downloadsCount = 0
                reloadDownloadsRowIfVisible()
            }
            return
        }
        let syncCount = store.storage.downloadTasks().filter { !DownloadManager.isTaskPrivate($0) }.count
        if syncCount != downloadsCount {
            downloadsCount = syncCount
            reloadDownloadsRowIfVisible()
        }
        downloadsCountTask = Task { [weak self] in
            guard let self = self else { return }
            let tasks = await self.store.downloadManager.allTasks(includePrivate: false)
            guard !Task.isCancelled else { return }
            let newDownloadsCount = self.store.isPrivacySpaceUnlocked ? 0 : tasks.count
            guard newDownloadsCount != self.downloadsCount else { return }
            self.downloadsCount = newDownloadsCount
            if self.viewIfLoaded?.window == nil {
                self.needsDataRefresh = true
                return
            }
            self.reloadDownloadsRowIfVisible()
        }
    }

    private func reloadDownloadsRowIfVisible() {
        guard isViewLoaded else { return }
        let liveRows = computeCenterRows()
        if needsDataRefresh || committedCenterRows != liveRows || tableView.numberOfSections != 4 {
            needsDataRefresh = false
            reloadAllData()
            return
        }
        if let downloadsRow = committedCenterRows.firstIndex(of: .downloads),
           let cell = tableView.cellForRow(at: IndexPath(row: downloadsRow, section: 2)) as? MineAssetRowCell
        {
            configureDownloadsAssetRowCell(cell)
        }
    }

    // MARK: - Profile & Avatar Actions

    private func presentAvatarActionSheet(sourceView: UIView?) {
        let sheet = UIAlertController(title: "个人资料", message: nil, preferredStyle: .actionSheet)
        anchorPopover(sheet, to: sourceView)
        sheet.addAction(UIAlertAction(title: "编辑昵称与签名", style: .default) { [weak self] _ in
            self?.presentEditProfileAlert()
        })
        sheet.addAction(UIAlertAction(title: "从相册选取照片", style: .default) { [weak self] _ in
            self?.presentPhotoPicker()
        })
        if store.storage.customAvatarFileURL() != nil {
            sheet.addAction(UIAlertAction(title: "移除个人照片", style: .destructive) { [weak self] _ in
                guard let self = self else { return }
                self.store.storage.removeCustomAvatar()
                MineAvatarArtworkRenderer.invalidateCustomAvatarCache()
                MarcoHaptics.selection()
                NotificationCenter.default.post(name: .marcoStateDidChange, object: self.store)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }

        AvatarItemProviderLoader.loadCroppedAvatarJpeg(from: provider, targetSize: 512) { [weak self] jpegData in
            Task { @MainActor [weak self] in
                self?.applyPickedAvatarJpegData(jpegData)
            }
        }
    }

    private func applyPickedAvatarJpegData(_ jpegData: Data) {
        _ = store.storage.saveCustomAvatarImageData(jpegData)
        MineAvatarArtworkRenderer.invalidateCustomAvatarCache()
        MarcoHaptics.success()
        NotificationCenter.default.post(name: .marcoStateDidChange, object: store)
    }

    private func presentPresetAvatarPicker() {
        let progress = store.storage.mascotProgress(config: store.config)
        guard progress.selected != nil else { return }
        let privateSpace = store.isPrivacySpaceUnlocked
        let picker = PresetAvatarPickerViewController(
            progress: progress,
            privateSpace: privateSpace
        ) { [weak self] items in
            guard let self, self.store.isPrivacySpaceUnlocked == privateSpace,
                  self.store.storage.equipBuddy(items, config: self.store.config, inPrivateSpace: privateSpace)
            else { return false }
            self.refreshProfileCardGreetingSilently()
            return true
        }
        picker.replay = { [weak self] in
            guard let self, self.store.isPrivacySpaceUnlocked == privateSpace,
                  progress.starter != nil,
                  let cell = self.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? MineCompanionCell
            else { return }
            cell.reveal(MascotProgress.plainID, replay: true) { [weak self] in
                self?.refreshProfileCardGreetingSilently()
            }
        }
        picker.redeem = { [weak self] code, id in
            guard let self, !self.store.isPrivacySpaceUnlocked else { throw MarcoError.invalidFormat("请在普通空间兑换") }
            let result = try self.store.storage.redeemBuddy(code, id: id, config: self.store.config)
            self.refreshProfileCardGreetingSilently()
            return result
        }
        let options = MarcoModalOptions(
            detents: [.large],
            preferredFormSheetSize: CGSize(width: 450, height: 740),
            prefersGrabberVisible: true,
            wrapInNavigationController: true
        )
        MarcoModalPresenter.present(picker, from: self, options: options)
    }

    private func presentEditProfileAlert() {
        let profile = store.storage.userProfile()
        let alert = UIAlertController(
            title: "编辑个人资料",
            message: "自定义您的影迷昵称与个人观影签名。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "影迷昵称"
            field.text = profile.nickname
            field.clearButtonMode = .whileEditing
        }
        alert.addTextField { field in
            field.placeholder = "个人签名（留空随时间显示动态欢迎语）"
            field.text = UserProfile.isDefaultBio(profile.bio) ? "" : profile.bio
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self = self, let fields = alert?.textFields, fields.count >= 2 else { return }
            let newNick = fields[0].text ?? ""
            let newBio = fields[1].text ?? ""
            self.store.storage.updateUserProfile { next in
                next.nickname = newNick
                next.bio = newBio
            }
            MarcoHaptics.success()
            NotificationCenter.default.post(name: .marcoStateDidChange, object: self.store)
        })
        present(alert, animated: true)
    }

    // MARK: - Media Library Routing & Swipe Actions

    private static func displayHost(from rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let comps = URLComponents(string: trimmed), let host = comps.host, !host.isEmpty {
            if let port = comps.port {
                return "\(host):\(port)"
            }
            return host
        }
        return trimmed
    }

    private func makeBrowserViewController(for entry: MountedMediaLibraryEntry) -> UIViewController {
        store.makeBrowserViewController(for: entry)
    }

    private func openRecentWatch(_ hist: WatchHistoryItem, sourceView: UIView?) {
        let site = store.resolveSiteForWatchHistory(hist)
        var video = CmsVideo(id: hist.id, title: hist.title, poster: hist.poster)
        #if DEBUG || targetEnvironment(simulator)
        if store.isSimulatorDemoMode,
           let demoVideo = SimulatorDemoFixtures.videos.first(where: { $0.id == hist.id })
        {
            video = demoVideo
        }
        #endif
        let detail = SplitMiniPlayerViewController.resuming(hist, store: store, site: site, video: video)
        MarcoZoomTransitionHelper.push(detail, on: navigationController, from: { [weak sourceView] in sourceView })
    }

    private func openViewingReportFromMine(autoRunAi: Bool = false) {
        guard !store.isPrivacySpaceUnlocked else {
            showAlert(title: "隐私空间已隔离", message: "隐私模式下不保留公开观影记录与外部 AI 分析。")
            return
        }
        if store.isSimulatorDemoMode {
            let vc = ViewingYearViewController(store: store, initialGranularity: .month, autoRunAiAnalysis: false)
            navigationController?.pushViewController(vc, animated: true)
            return
        }
        let vc = ViewingYearViewController(
            store: store,
            initialGranularity: .month,
            autoRunAiAnalysis: autoRunAi
        )
        navigationController?.pushViewController(vc, animated: true)
    }

    private func makeViewingReportTileSummary() -> (badge: String, subtitle: String) {
        if store.isPrivacySpaceUnlocked {
            return ("已隔离", "隐私空间不记录观影报告")
        }
        if store.isSimulatorDemoMode {
            return ("周·月·季·年", "多维观影统计与 AI 类型荐片")
        }
        let currentMonth = ViewingPeriodKey.current(for: .month)
        let rpt = store.storage.visibleViewingJournal(for: store.config).report(for: currentMonth)
        if rpt.total >= 60_000 {
            let mins = rpt.total / 60_000
            let durationText = mins >= 60
                ? String(format: "%.1f 小时", Double(mins) / 60.0)
                : "\(mins) 分钟"
            return ("周·月·季·年", "本月 \(rpt.workCount) 部 · \(durationText)")
        }
        return ("周·月·季·年", "周 / 月 / 季 / 年多维统计与荐片")
    }

    private func removeMountedEntry(_ entry: MountedMediaLibraryEntry) {
        switch entry {
        case .emby(let acc):
            store.storage.deleteEmbyAccount(key: acc.key)
        case .mediaAccount(let acc):
            store.storage.deleteMediaLibraryAccount(kind: acc.kind, key: acc.key)
        case .netdisk:
            return
        }
        store.reloadConfig()
        MarcoHaptics.warning()
    }

    private func editMountedEntry(_ entry: MountedMediaLibraryEntry) {
        switch entry {
        case .emby(let acc):
            AddResourceLibraryViewController.presentEditSheet(from: self, store: store, emby: acc) { [weak self] in
                guard let self = self, self.needsDataRefresh else { return }
                self.needsDataRefresh = false
                self.reloadAllData()
            }
        case .mediaAccount(let acc):
            AddResourceLibraryViewController.presentEditSheet(from: self, store: store, mediaAccount: acc) { [weak self] in
                guard let self = self, self.needsDataRefresh else { return }
                self.needsDataRefresh = false
                self.reloadAllData()
            }
        case .netdisk(let provider):
            ConfigCenterViewController.presentSheet(from: self, store: store, initialDriveFilter: provider)
        }
    }

    private func testConnectivityForMountedEntry(_ entry: MountedMediaLibraryEntry) {
        let title: String
        switch entry {
        case .emby(let acc):
            title = acc.label.isEmpty ? "Emby" : acc.label
        case .mediaAccount(let acc):
            title = acc.label.isEmpty ? acc.kind.displayName : acc.label
        case .netdisk:
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            let start = Date()
            do {
                let resultMsg: String
                switch entry {
                case .emby(let acc):
                    let inline = acc.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = !inline.isEmpty ? inline : (self.store.storage.embyAccessToken(forAccountId: acc.id) ?? "")
                    resultMsg = try await ExternalMediaLibraryDispatcher.testConnectivity(
                        kind: .emby,
                        hostUrl: acc.baseUrl,
                        username: acc.userId.isEmpty ? acc.username : acc.userId,
                        secret: token,
                        allowInvalidCert: acc.allowInvalidCert
                    )
                case .mediaAccount(let acc):
                    let secret = self.store.storage.mediaLibrarySecret(for: acc)
                    let user = (acc.kind == .jellyfin && !acc.userId.isEmpty) ? acc.userId : acc.username
                    resultMsg = try await ExternalMediaLibraryDispatcher.testConnectivity(
                        kind: acc.kind,
                        hostUrl: acc.kind == .smb2 ? acc.host : acc.baseUrl,
                        username: user,
                        secret: secret,
                        shareName: acc.shareName,
                        rootPath: acc.path.isEmpty ? "/" : acc.path,
                        port: acc.port ?? 445,
                        allowInvalidCert: acc.allowInvalidCert
                    )
                case .netdisk:
                    return
                }
                let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                MarcoHaptics.success()
                self.showAlert(title: "\(title) · 连通正常", message: "\(resultMsg)（耗时 \(ms) ms）")
            } catch {
                MarcoHaptics.error()
                self.showAlert(title: "\(title) · 连接失败", message: error.localizedDescription)
            }
        }
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好的", style: .default))
        present(alert, animated: true)
    }

    private func anchorPopover(_ alert: UIAlertController, to sourceView: UIView?) {
        guard let pop = alert.popoverPresentationController else { return }
        let anchor = sourceView ?? view
        pop.sourceView = anchor
        pop.sourceRect = anchor?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        pop.permittedArrowDirections = [.up, .down]
    }

    // MARK: - UITableViewDataSource (4-Section Bento Layout)

    public func numberOfSections(in tableView: UITableView) -> Int {
        4
    }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return nil
        case 1: return "观影中心"
        case 2: return "继续观看与下载"
        case 3: return "个人媒体资源库"
        default: return nil
        }
    }

    public func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == mediaLibrariesSection {
            return mountedMediaEntries.isEmpty
                ? "暂未挂载个人媒体库或已授权网盘，轻点「添加个人资源库」立即直连 Emby、Jellyfin、Plex、WebDAV、SMB、AList 或 11 大网盘。"
                : "长按拖拽可自由排序个人资源库；左滑条目可快速测速连通性、编辑参数或移除。"
        }
        return nil
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0:
            return 1
        case 1:
            return 1
        case 2:
            return committedCenterRows.count
        case 3:
            return mountedMediaEntries.count + 1
        default:
            return 0
        }
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: MineCompanionCell.reuseIdentifier,
                for: indexPath
            ) as! MineCompanionCell
            let profile = store.storage.userProfile()
            let greeting = UserProfile.timeOfDayGreeting(isPrivate: store.isPrivacySpaceUnlocked)
            let photo = store.storage.customAvatarFileURL().map { _ in
                MineAvatarArtworkRenderer.loadDisplayAvatar(for: profile, storage: store.storage, pointSize: 30)
            }
            cell.configure(
                profile: profile,
                greeting: greeting,
                progress: store.storage.mascotProgress(config: store.config),
                photo: photo
            )
            cell.onAvatarTapped = { [weak self, weak cell] in
                guard let self, let cell else { return }
                let storage = self.store.storage
                let config = self.store.config
                let space = self.store.isPrivacySpaceUnlocked
                if storage.mascotProgress(config: config).starter != nil {
                    self.presentPresetAvatarPicker()
                } else if let id = storage.drawMascot(config: config, inPrivateSpace: space) {
                    cell.reveal(id) { [weak self] in
                        self?.refreshProfileCardGreetingSilently()
                    }
                } else {
                    self.refreshProfileCardGreetingSilently()
                    if storage.mascotProgress(config: config).starter == nil {
                        let alert = UIAlertController(title: "暂时无法领取", message: "请解锁设备，确认本机钥匙串可用后再试。", preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "好", style: .default))
                        self.present(alert, animated: true)
                    }
                }
            }
            cell.onEdit = { [weak self, weak cell] in
                self?.presentAvatarActionSheet(sourceView: cell)
            }
            return cell

        case 1:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: MineBentoDualCardCell.reuseIdentifier,
                for: indexPath
            ) as! MineBentoDualCardCell
            let reportSummary = makeViewingReportTileSummary()
            cell.configure(
                favoritesCount: favoritesCount,
                historyCount: recentWatchHistory.count,
                reportBadgeText: reportSummary.badge,
                reportSubtitle: reportSummary.subtitle,
                isPrivacyMode: store.isPrivacySpaceUnlocked
            )
            cell.onOpenHub = { [weak self] in
                guard let self = self else { return }
                let hub = FavoritesHistoryHubViewController(store: self.store, initialSegment: .favorites)
                self.navigationController?.pushViewController(hub, animated: true)
            }
            cell.onOpenViewingReport = { [weak self] in
                self?.openViewingReportFromMine(autoRunAi: false)
            }
            return cell

        case 2:
            let rows = committedCenterRows
            let rowKind = indexPath.row < rows.count ? rows[indexPath.row] : .downloads
            switch rowKind {
            case .recentWatch:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: MineRecentWatchStripCell.reuseIdentifier,
                    for: indexPath
                ) as! MineRecentWatchStripCell
                cell.configure(
                    items: recentWatchHistory,
                    headersProvider: { [weak self] siteKey in self?.store.headers(forSiteKey: siteKey) ?? [:] },
                    isPrivateProvider: { [weak self] siteKey in
                        (self?.store.isPrivacySpaceUnlocked ?? false)
                            || (self?.store.config.isPrivateSiteKey(siteKey) ?? false)
                    }
                )
                cell.onSelectHistory = { [weak self] hist, sourceView in
                    self?.openRecentWatch(hist, sourceView: sourceView)
                }
                cell.onViewAllTapped = { [weak self] in
                    guard let self = self else { return }
                    let hub = FavoritesHistoryHubViewController(store: self.store, initialSegment: .history)
                    self.navigationController?.pushViewController(hub, animated: true)
                }
                return cell

            case .downloads:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: MineAssetRowCell.reuseIdentifier,
                    for: indexPath
                ) as! MineAssetRowCell
                configureDownloadsAssetRowCell(cell)
                return cell
            }

        default:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: MineMediaLibraryRowCell.reuseIdentifier,
                for: indexPath
            ) as! MineMediaLibraryRowCell
            if indexPath.row == mountedMediaEntries.count {
                cell.configureAddAction()
                return cell
            }

            let entry = mountedMediaEntries[indexPath.row]
            switch entry {
            case .emby(let acc):
                let host = Self.displayHost(from: acc.baseUrl)
                cell.configure(
                    brand: .emby,
                    title: acc.label.isEmpty ? "Emby" : acc.label,
                    subtitle: host.isEmpty ? "Emby 媒体服务器" : "Emby · \(host)",
                    statusBadgeText: "已连接",
                    accessibilityId: "marco.mine.media.emby.\(acc.key)"
                )
            case .mediaAccount(let acc):
                let addr: String = {
                    if acc.kind == .smb2 {
                        return acc.shareName.isEmpty ? acc.host : "\(acc.host)/\(acc.shareName)"
                    }
                    if acc.kind == .local {
                        return acc.path
                    }
                    let h = Self.displayHost(from: acc.baseUrl)
                    return h.isEmpty ? acc.path : h
                }()
                cell.configure(
                    brand: MarcoResourceBrandIcon.from(mediaKind: acc.kind),
                    title: acc.label.isEmpty ? acc.kind.displayName : acc.label,
                    subtitle: addr.isEmpty ? acc.kind.displayName : "\(acc.kind.displayName) · \(addr)",
                    statusBadgeText: "已连接",
                    accessibilityId: "marco.mine.media.\(acc.kind.rawValue).\(acc.key)"
                )
            case .netdisk(let provider):
                cell.configure(
                    brand: MarcoResourceBrandIcon.from(provider: provider),
                    title: provider.displayName,
                    subtitle: "\(provider.displayName) · 个人云盘",
                    statusBadgeText: "已授权",
                    accessibilityId: "marco.mine.media.netdisk.\(provider.rawValue)"
                )
            }
            return cell
        }
    }

    // MARK: - UITableViewDelegate

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        switch indexPath.section {
        case 0:
            break

        case 1:
            break

        case 2:
            let rows = committedCenterRows
            guard indexPath.row < rows.count else { return }
            switch rows[indexPath.row] {
            case .recentWatch:
                return
            case .downloads:
                MarcoHaptics.selection()
                navigationController?.pushViewController(DownloadsManagerViewController(store: store), animated: true)
            }

        case 3:
            MarcoHaptics.selection()
            if indexPath.row == mountedMediaEntries.count {
                presentAddResourceLibrary()
                return
            }
            guard indexPath.row < mountedMediaEntries.count else { return }
            let entry = mountedMediaEntries[indexPath.row]
            let browser = makeBrowserViewController(for: entry)
            navigationController?.pushViewController(browser, animated: true)

        default:
            break
        }
    }

    // MARK: - Drag-and-Drop Reordering for Personal Media Libraries (dnd-kit Neighbor Displacement)

    public func tableView(
        _ tableView: UITableView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard indexPath.section == mediaLibrariesSection,
              !store.isSimulatorDemoMode,
              mountedMediaEntries.count > 1,
              indexPath.row < mountedMediaEntries.count
        else {
            return []
        }
        MarcoHaptics.selection()
        let entry = mountedMediaEntries[indexPath.row]
        let provider = NSItemProvider(object: entry.stableId as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = entry
        return [dragItem]
    }

    public func tableView(
        _ tableView: UITableView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UITableViewDropProposal {
        guard tableView.hasActiveDrag, !mountedMediaEntries.isEmpty else {
            return UITableViewDropProposal(operation: .forbidden)
        }
        if let dest = destinationIndexPath,
           dest.section != mediaLibrariesSection || dest.row >= mountedMediaEntries.count
        {
            return UITableViewDropProposal(operation: .forbidden)
        }
        return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    public func tableView(
        _ tableView: UITableView,
        targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
        toProposedIndexPath proposedDestinationIndexPath: IndexPath
    ) -> IndexPath {
        guard mountedMediaEntries.count > 0 else { return sourceIndexPath }
        if proposedDestinationIndexPath.section < mediaLibrariesSection {
            return IndexPath(row: 0, section: mediaLibrariesSection)
        }
        let maxRow = max(0, mountedMediaEntries.count - 1)
        return IndexPath(row: min(proposedDestinationIndexPath.row, maxRow), section: mediaLibrariesSection)
    }

    public func tableView(
        _ tableView: UITableView,
        performDropWith coordinator: UITableViewDropCoordinator
    ) {
        guard !mountedMediaEntries.isEmpty,
              let item = coordinator.items.first,
              let draggedEntry = item.dragItem.localObject as? MountedMediaLibraryEntry,
              let sourceRow = mountedMediaEntries.firstIndex(where: { $0.stableId == draggedEntry.stableId })
        else {
            return
        }
        let sourceIndexPath = IndexPath(row: sourceRow, section: mediaLibrariesSection)
        let maxRow = max(0, mountedMediaEntries.count - 1)
        let rawDest = coordinator.destinationIndexPath?.row ?? maxRow
        let destRow = min(max(rawDest, 0), maxRow)
        let destinationIndexPath = IndexPath(row: destRow, section: mediaLibrariesSection)
        guard sourceIndexPath != destinationIndexPath else {
            coordinator.drop(item.dragItem, toRowAt: destinationIndexPath)
            return
        }

        isPerformingLocalLibraryReorder = true
        defer { isPerformingLocalLibraryReorder = false }

        tableView.performBatchUpdates {
            let moved = mountedMediaEntries.remove(at: sourceRow)
            mountedMediaEntries.insert(moved, at: destRow)
            tableView.moveRow(at: sourceIndexPath, to: destinationIndexPath)
        }
        coordinator.drop(item.dragItem, toRowAt: destinationIndexPath)
        MarcoHaptics.selection()
        store.saveMountedMediaLibraryOrder(mountedMediaEntries)
    }

    public func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == mediaLibrariesSection, indexPath.row < mountedMediaEntries.count else { return nil }
        let entry = mountedMediaEntries[indexPath.row]

        switch entry {
        case .emby, .mediaAccount:
            let removeAction = UIContextualAction(style: .destructive, title: "移除") { [weak self] _, _, done in
                self?.removeMountedEntry(entry)
                done(true)
            }
            removeAction.image = MarcoSymbols.image("trash", pointSize: 15, weight: .semibold, hierarchicalColor: .white)

            let editAction = UIContextualAction(style: .normal, title: "编辑") { [weak self] _, _, done in
                self?.editMountedEntry(entry)
                done(true)
            }
            editAction.backgroundColor = MarcoColors.accentTint
            editAction.image = MarcoSymbols.image("pencil", pointSize: 15, weight: .semibold, hierarchicalColor: .white)

            let testAction = UIContextualAction(style: .normal, title: "测速/连通") { [weak self] _, _, done in
                self?.testConnectivityForMountedEntry(entry)
                done(true)
            }
            testAction.backgroundColor = MarcoColors.success
            testAction.image = MarcoSymbols.image("bolt.fill", pointSize: 15, weight: .semibold, hierarchicalColor: .white)

            let cfg = UISwipeActionsConfiguration(actions: [removeAction, editAction, testAction])
            cfg.performsFirstActionWithFullSwipe = false
            return cfg

        case .netdisk(let provider):
            let manageAction = UIContextualAction(style: .normal, title: "管理授权") { [weak self] _, _, done in
                guard let self = self else { done(false); return }
                ConfigCenterViewController.presentSheet(from: self, store: self.store, initialDriveFilter: provider)
                done(true)
            }
            manageAction.backgroundColor = MarcoColors.accentTint
            let cfg = UISwipeActionsConfiguration(actions: [manageAction])
            cfg.performsFirstActionWithFullSwipe = false
            return cfg
        }
    }
}
