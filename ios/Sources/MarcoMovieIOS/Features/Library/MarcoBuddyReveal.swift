// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import UIKit
import MarcoIOSCore
import CoreImage

/// The embedded OpenType subset contains only the letters of this product name.
/// Other text, including Chinese characters, retains the system's text styles.
@MainActor
enum MarcoBuddyWordmark {
    static let name = "MarcoBuddy"
    static func font(_ size: CGFloat) -> UIFont {
        UIFont(name: "MarcoBuddy-Regular", size: size) ?? .systemFont(ofSize: size, weight: .semibold)
    }

    static func navigationTitle() -> UILabel {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: font(20), maximumPointSize: 24)
        label.text = name
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        label.accessibilityTraits = .header
        label.accessibilityIdentifier = "marco.buddy.wordmark"
        label.sizeToFit()
        return label
    }

    static func prompt() -> NSAttributedString {
        let text = NSMutableAttributedString(string: "轻擦白色外壳，唤醒 ", attributes: [
            .font: UIFont.preferredFont(forTextStyle: .headline)
        ])
        text.append(NSAttributedString(string: name, attributes: [
            .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: font(18), maximumPointSize: 25)
        ]))
        return text
    }
}

/// One timeline owns both stages. No animation clock runs while waiting for a finger.
final class MarcoBuddyReveal: UIView {
    private weak var origin: MarcoMascotView?
    private let gift = MarcoMascotView(frame: .zero)
    private let buddy = MarcoMascotView(frame: .zero)
    private let veil = BuddyFrost()
    private let title = BuddyArc()
    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let instruction = UILabel()
    private let skip = UIButton(type: .system)
    private let glow = CAGradientLayer()
    private var link: CADisplayLink?
    private var completion: (() -> Void)?
    private var last: Double?
    private var time: Double = 0
    private var exploded = false
    private var phase = Phase.open
    private enum Phase { case open, scratch, awake, finished }
    private let reduced = UIAccessibility.isReduceMotionEnabled
    private var originFrame: CGRect
    private var side: CGFloat { min(420, bounds.width * 0.87, bounds.height * 0.51) }
    private var focus: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY + side * 0.025) }

    init(from source: MarcoMascotView, index: Int, window: UIWindow, completion: @escaping () -> Void) {
        origin = source
        originFrame = source.convert(source.bounds, to: window)
        self.completion = completion
        super.init(frame: window.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityViewIsModal = true
        addSubview(backdrop)
        glow.type = .radial
        glow.colors = [UIColor.systemYellow.withAlphaComponent(0.35).cgColor,
                       UIColor.systemOrange.withAlphaComponent(0.14).cgColor, UIColor.clear.cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glow)
        gift.configure(index: 0)
        buddy.configure(index: index)
        for model in [gift, buddy] {
            model.drivenByCeremony = true
            model.isUserInteractionEnabled = false
            model.isAccessibilityElement = false
            addSubview(model)
        }
        addSubview(veil)
        addSubview(title)
        instruction.font = .preferredFont(forTextStyle: .headline)
        instruction.textAlignment = .center
        instruction.numberOfLines = 2
        instruction.adjustsFontSizeToFitWidth = true
        instruction.minimumScaleFactor = 0.7
        addSubview(instruction)
        skip.accessibilityIdentifier = "marco.buddy.advance"
        skip.setTitle("跳过动画", for: .normal)
        skip.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        skip.addTarget(self, action: #selector(advance), for: .touchUpInside)
        addSubview(skip)
        veil.done = { [weak self] in self?.awaken() }
        for v in [backdrop, buddy, veil, title, instruction] { v.alpha = 0 }
        glow.opacity = 0
        NotificationCenter.default.addObserver(self, selector: #selector(pause),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resume),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        if let origin, origin.window === window { originFrame = origin.convert(origin.bounds, to: self) }
        backdrop.frame = bounds
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        for model in [buddy, gift] { model.bounds = rect }
        veil.bounds = rect
        veil.center = focus
        let width = min(bounds.width - 20, side * 1.13)
        let height = width * 0.29
        title.frame = CGRect(x: bounds.midX - width/2, y: max(safe.minY, focus.y - side*0.43 - height),
                             width: width, height: height)
        skip.frame = CGRect(x: safe.maxX - 108, y: safe.maxY - 49, width: 100, height: 46)
        let bottom = min(skip.frame.minY - 48, focus.y + side * 0.53)
        instruction.frame = CGRect(x: 15, y: bottom, width: bounds.width - 30, height: 48)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.bounds = rect.insetBy(dx: -side*0.35, dy: -side*0.35)
        glow.position = focus
        CATransaction.commit()
        if phase == .scratch { buddy.center = focus }
    }

    func begin() {
        layoutIfNeeded()
        buddy.perform(.wake, at: 0)
        gift.perform(.open, at: 0)
        sampleOpen(0)
        if reduced { waitForScratch() } else { resume() }
        UIAccessibility.post(notification: .screenChanged, argument: skip)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finish() }
    }

    @objc private func pause() {
        link?.invalidate()
        link = nil
        last = nil
    }

    @objc private func resume() {
        guard link == nil, phase == .open || phase == .awake else { return }
        let clock = CADisplayLink(target: self, selector: #selector(tick(_:)))
        clock.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    @objc private func tick(_ sender: CADisplayLink) {
        time += min(0.15, max(0, sender.timestamp - (last ?? sender.timestamp)))
        last = sender.timestamp
        if phase == .open {
            if time < 3.6 { sampleOpen(CGFloat(time)) } else { waitForScratch() }
        } else if phase == .awake {
            if time < 5.35 { sampleWake(CGFloat(time)) } else { finish() }
        }
    }

    private func curve(_ t: CGFloat, _ start: CGFloat, _ duration: CGFloat) -> CGFloat {
        let x = min(1, max(0, (t-start)/duration))
        return x*x*(3-2*x)
    }

    private func travel(_ model: UIView, _ progress: CGFloat, _ bounce: CGFloat, _ tilt: CGFloat = 0) {
        let small = min(originFrame.width, originFrame.height) / max(1,side)
        let scale = small + (1-small)*progress
        let x = originFrame.midX + (focus.x-originFrame.midX)*progress
        let y = originFrame.midY + (focus.y-originFrame.midY)*progress
        model.center = CGPoint(x: x, y: y - bounce*side*scale)
        model.transform = CGAffineTransform(rotationAngle: tilt).scaledBy(x: scale, y: scale)
    }

    private func sampleOpen(_ t: CGFloat) {
        let approach = curve(t, 0.64, 1.42)
        let beat = sin(approach * 6 * .pi)
        let shake = t < 0.64 ? 0.15 * sin(4 * .pi * t/0.64) * sin(.pi * t/0.64) : 0
        let puff = t > 2.06 && t < 2.72 ? 0.095 * abs(sin((t-2.06) * 2 * .pi / 0.66)) : 0
        travel(gift, approach, abs(beat)*0.044, shake + beat*0.063)
        gift.transform = gift.transform.scaledBy(x: 1+puff, y: 1+puff)
        gift.perform(.open, at: Float(curve(t, 2.06, 1.18)))
        backdrop.alpha = curve(t, 0, 1.35)
        glow.opacity = Float(curve(t, 1.35, 1.3))
        if t >= 2.66 && !exploded && !reduced {
            exploded = true
            fireworks()
            MarcoHaptics.success()
        }
        let rise = curve(t, 2.78, 0.82)
        if rise > 0 && !veil.ready {
            buddy.perform(.wake, at: 0)
            veil.prepare(buddy.holdCurrentPose())
        }
        gift.alpha = 1 - curve(t, 2.89, 0.55)
        gift.center.y += side * 0.18 * rise
        veil.center = CGPoint(x: focus.x, y: focus.y + (1-rise)*side*0.16)
        let k = 0.22 + 0.78*rise
        veil.transform = CGAffineTransform(scaleX: k, y: k)
        veil.alpha = rise
        let pop = curve(t, 2.67, 0.54)
        title.alpha = pop
        let scale = 0.42 + 0.58*pop + 0.19*sin(pop * .pi)
        title.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func waitForScratch() {
        pause()
        sampleOpen(3.6)
        phase = .scratch
        gift.isHidden = true
        buddy.center = focus
        buddy.alpha = 1
        veil.isUserInteractionEnabled = true
        instruction.attributedText = MarcoBuddyWordmark.prompt()
        instruction.alpha = 1
        skip.setTitle("直接揭晓", for: .normal)
        UIAccessibility.post(notification: .screenChanged, argument: instruction)
    }

    private func awaken() {
        guard phase == .scratch else { return }
        phase = .awake
        veil.isUserInteractionEnabled = false
        skip.setTitle("跳过动画", for: .normal)
        time = 0
        MarcoHaptics.medium()
        if reduced { finish() } else { resume() }
    }

    private func sampleWake(_ t: CGFloat) {
        // Remove the static frost completely before the first head lift.
        veil.alpha = 1 - curve(t, 0, 0.14)
        if t >= 0.14 { veil.isHidden = true }
        instruction.alpha = 1 - curve(t, 0, 0.18)
        // Let the head lead, then travel. Finish the turn while the face is
        // still large enough to read, before settling into the profile.
        let leave = curve(t, 4.10, 1.25)
        title.alpha = 1 - curve(t, 3.57, 0.55)
        backdrop.alpha = 1 - leave
        glow.opacity = Float(1-leave)
        travel(buddy, 1-leave, 0.065 * sin(.pi * leave))
        if t <= 2.36 {
            if t >= 0.14 { buddy.perform(.wake, at: Float((t - 0.14) / 2.22)) }
        } else if t <= 3.92 {
            buddy.perform(.greet, at: Float((t - 2.36) / 1.56))
        } else {
            buddy.perform(.walk, at: Float((t - 3.92) / 1.43))
        }
    }

    @objc private func advance() {
        switch phase {
        case .open: waitForScratch()
        case .scratch: awaken()
        case .awake, .finished: finish()
        }
    }

    private func finish() {
        guard phase != .finished else { return }
        phase = .finished
        pause()
        completion?()
        completion = nil
        removeFromSuperview()
    }

    private func fireworks() {
        for n in 0..<5 {
            let fountain = CAEmitterLayer()
            fountain.frame = bounds
            let locations: [CGFloat] = [0.5, 0.16, 0.83, 0.32, 0.71]
            let x = locations[n]
            fountain.emitterPosition = CGPoint(x: bounds.width*x, y: bounds.height*(n == 0 ? 0.5 : (n < 3 ? 0.32 : 0.18)))
            let colors: [UIColor] = [.systemYellow, .systemOrange, .systemPink, .systemTeal, .systemIndigo]
            // Bring up a ring of spark trails behind the ribbon shower.
            let rays = UIBezierPath()
            let radius = side * (n == 0 ? 0.76 : 0.30)
            for i in 0..<18 {
                let a = CGFloat(i) * .pi / 9 + CGFloat(n) * 0.12
                let length = radius * (i.isMultiple(of: 2) ? 1 : 0.72)
                let dx = length * cos(a)
                let dy = length * sin(a)
                rays.move(to: CGPoint(x: dx * 0.12, y: dy * 0.12))
                rays.addQuadCurve(to: CGPoint(x: dx, y: dy + length * 0.22),
                                  controlPoint: CGPoint(x: dx * 0.72, y: dy * 0.72))
            }
            let halo = CAShapeLayer()
            halo.path = rays.cgPath
            halo.position = fountain.emitterPosition
            halo.lineCap = .round
            halo.lineWidth = n == 0 ? 3 : 2
            halo.strokeColor = colors[n].cgColor
            halo.fillColor = nil
            halo.opacity = 0
            layer.insertSublayer(halo, below: gift.layer)
            let bloom = CAKeyframeAnimation(keyPath: "transform.scale")
            bloom.values = [0.10, 0.65, 0.88, 1.0]
            let shimmer = CAKeyframeAnimation(keyPath: "opacity")
            shimmer.values = [0, 0.94, 0.48, 0]
            let fireworks = CAAnimationGroup()
            fireworks.duration = 0.82
            bloom.duration = fireworks.duration
            shimmer.duration = fireworks.duration
            fireworks.animations = [bloom, shimmer]
            fireworks.beginTime = halo.convertTime(CACurrentMediaTime(), from: nil) + Double(n)*0.15
            halo.add(fireworks, forKey: "firework")
            DispatchQueue.main.asyncAfter(deadline: .now()+1.6) { [weak halo] in halo?.removeFromSuperlayer() }
            fountain.emitterCells = colors.map { color in
                let ribbon = CAEmitterCell()
                let size = n == 0 ? CGSize(width: 7, height: 20) : CGSize(width: 4, height: 11)
                ribbon.contents = UIGraphicsImageRenderer(size: size).image { _ in
                    color.setFill()
                    UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 2).fill()
                }.cgImage
                ribbon.birthRate = n == 0 ? 128 : 62
                ribbon.lifetime = n == 0 ? 2.5 : 1.7
                ribbon.velocity = n == 0 ? side*1.45 : side*0.59
                ribbon.velocityRange = ribbon.velocity*0.44
                ribbon.emissionLongitude = -.pi/2
                ribbon.emissionRange = 2 * .pi
                ribbon.yAcceleration = 390
                ribbon.spinRange = 7
                ribbon.scale = 1 / UIScreen.main.scale
                ribbon.alphaSpeed = -0.44
                return ribbon
            }
            let burst = CAKeyframeAnimation(keyPath: "birthRate")
            burst.values = [0, 1, 1, 0, 0]
            let delay = 0.03 + Double(n)*0.115
            burst.keyTimes = [0, NSNumber(value: delay), NSNumber(value: delay+0.09), NSNumber(value: delay+0.10), 1]
            burst.duration = 1
            fountain.birthRate = 0
            layer.insertSublayer(fountain, below: title.layer)
            fountain.add(burst, forKey: "burst")
            DispatchQueue.main.asyncAfter(deadline: .now()+3.6) { [weak fountain] in fountain?.removeFromSuperlayer() }
        }
    }

    #if targetEnvironment(simulator)
    var readyForScratchForTesting: Bool { phase == .scratch && veil.ready }

    func sampleScratchForTesting(complete: Bool) {
        if phase == .open { waitForScratch() }
        veil.sweep(complete: complete)
    }
    #endif
}

private final class BuddyArc: UIView {
    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        accessibilityLabel = "Congratulation"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let font = UIFont.systemFont(ofSize: w*0.113, weight: .black)
        let round = font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor
        let letters = "Congratulation".map { String($0) as NSString }
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont(descriptor: round, size: font.pointSize),
            .foregroundColor: UIColor(red: 1, green: 0.87, blue: 0.36, alpha: 1),
            .strokeColor: UIColor(red: 0.49, green: 0.19, blue: 0.07, alpha: 1), .strokeWidth: -4]
        let widths = letters.map { $0.size(withAttributes: attrs).width }
        let length = widths.reduce(0,+)
        let factor = min(1, w*0.9/max(1,length))
        var cursor = -length*0.5
        for (glyph, size) in zip(letters, widths) {
            let x = (cursor+size/2)*factor
            let y = w*0.026 + x*x*0.57/max(1,w)
            ctx.saveGState()
            ctx.translateBy(x: w/2+x, y: y)
            ctx.rotate(by: atan(1.14*x/max(1,w)))
            ctx.scaleBy(x: factor, y: factor)
            ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.11, d: 1, tx: 0, ty: 0))
            ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 1, color: UIColor.systemOrange.cgColor)
            glyph.draw(at: CGPoint(x: -size/2, y: 0), withAttributes: attrs)
            ctx.restoreGState()
            cursor += size
        }
    }
}


/// Sample opacity once, then count only newly exposed cells. Moving outside the
/// silhouette or tracing the same stroke twice never advances the reveal.
private final class BuddyFrost: UIView {
    var done: (() -> Void)?
    private var white: UIImage?
    var ready: Bool { white != nil }
    private let grid = 48
    private var covered = Set<Int>()
    private var initial = 0
    private let strokes = UIBezierPath()
    private var last: CGPoint?
    private let radius: CGFloat = 0.105

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        strokes.lineCapStyle = .round
        strokes.lineJoinStyle = .round
        strokes.lineWidth = radius*2
    }
    required init?(coder: NSCoder) { fatalError() }

    func prepare(_ image: UIImage) {
        guard let cg = image.cgImage else { return }
        // Compress luminance into pearl whites, preserving the actual 3D light,
        // occlusion and fine transparent fur at the outline.
        let input = CIImage(cgImage: cg)
        let v = CIVector(x: 0.041, y: 0.123, z: 0.016, w: 0.82)
        let result = input.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": v, "inputGVector": v, "inputBVector": v
        ])
        if let tinted = CIContext().createCGImage(result, from: input.extent) {
            white = UIImage(cgImage: tinted, scale: image.scale, orientation: .up)
        } else {
            white = image.withTintColor(.white, renderingMode: .alwaysOriginal)
        }
        var pixels = [UInt8](repeating: 0, count: grid*grid*4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: grid, height: grid,
                bitsPerComponent: 8, bytesPerRow: grid*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: grid, height: grid))
        }
        covered = Set((0..<grid*grid).filter { pixels[4*$0+3] > 110 })
        initial = covered.count
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        white?.draw(in: bounds)
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.scaleBy(x: bounds.width, y: bounds.height)
        ctx.setBlendMode(.clear)
        strokes.stroke()
    }

    private func reveal(_ point: CGPoint) {
        let start = last ?? point
        if last == nil { strokes.move(to: point) }
        strokes.addLine(to: point)
        last = point
        let dx = point.x-start.x, dy = point.y-start.y
        let len = max(0.000001, dx*dx+dy*dy)
        covered = covered.filter { i in
            let x = (CGFloat(i%grid)+0.5)/CGFloat(grid) - start.x
            let y = (CGFloat(i/grid)+0.5)/CGFloat(grid) - start.y
            let u = min(1, max(0, (x*dx+y*dy)/len))
            let a = x-u*dx, b = y-u*dy
            return a*a+b*b > radius*radius
        }
        setNeedsDisplay()
        if initial > 0 && covered.count*100 <= initial*32 { done?() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        last = nil
        touchesMoved(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        reveal(CGPoint(x: point.x/max(1,bounds.width), y: point.y/max(1,bounds.height)))
    }

    #if targetEnvironment(simulator)
    func sweep(complete: Bool) {
        for n in (complete ? [1,3,5,7,9] : [5]) {
            last = nil
            reveal(CGPoint(x: 0, y: CGFloat(n)/10))
            reveal(CGPoint(x: 1, y: CGFloat(n)/10))
        }
    }
    #endif
}
