// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
// Marco Movie iOS — Self-sizing header for the danmu gateway form

import MarcoIOSCore
import UIKit

// MARK: - Responsive UITableView Header Host

final class MarcoSettingsTableHeaderHostView: UIView {
    private let contentView: UIView
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    init(content: UIView) {
        self.contentView = content
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 180))
        translatesAutoresizingMaskIntoConstraints = true
        backgroundColor = .clear

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        leadingConstraint = content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
        trailingConstraint = content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)

        let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        bottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            leadingConstraint,
            trailingConstraint,
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateHorizontalInset(_ inset: CGFloat) {
        let clamped = max(16, min(24, inset))
        if abs(leadingConstraint.constant - clamped) > 0.5 {
            leadingConstraint.constant = clamped
            trailingConstraint.constant = -clamped
        }
    }
}
