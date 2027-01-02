// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import MarcoIOSCore
import SceneKit
import simd
import UIKit

/// A transparent, on-demand stage. Only visible motion uses a display link.
final class MarcoMascotView: UIView {
    private let stage = SCNView(frame: .zero)
    private let camera = SCNCamera()
    private let turntable = SCNNode()
    private var yaw: Float = 0
    private var elevation: Float = 0
    private var zoom: CGFloat = 1
    private var holding = false
    private var grip = CGPoint.zero
    private var displacement = CGPoint.zero
    private var releaseWeight: Float = 0
    private var focusWeight: Float = 0
    private var sway: Float = 0
    private var releaseSway: Float = 0
    var onManualOrbit: (() -> Void)?
    var inspecting = false {
        didSet { ground.isHidden = inspecting; setNeedsLayout() }
    }

    enum Viewpoint: Int, CaseIterable {
        case front, back, left, right, top, bottom

        var label: String {
            switch self {
            case .front: return "正面"
            case .back: return "背面"
            case .left: return "左侧"
            case .right: return "右侧"
            case .top: return "俯视"
            case .bottom: return "仰视"
            }
        }
    }

    func look(from point: Viewpoint, animated: Bool = true) {
        if zoom != 1 { zoom = 1; setNeedsLayout() }
        switch point {
        case .front: (yaw, elevation) = (0, 0)
        case .back: (yaw, elevation) = (.pi, 0)
        case .left: (yaw, elevation) = (.pi / 2, 0)
        case .right: (yaw, elevation) = (-.pi / 2, 0)
        case .top: (yaw, elevation) = (0, .pi / 2)
        case .bottom: (yaw, elevation) = (0, -.pi / 2)
        }
        rotateStage(animated: animated && !UIAccessibility.isReduceMotionEnabled)
        accessibilityValue = point.label
    }

    private func rotateStage(animated: Bool) {
        let tilt = simd_quatf(angle: elevation, axis: SIMD3<Float>(1, 0, 0))
        let spin = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        SCNTransaction.begin()
        SCNTransaction.disableActions = !animated
        SCNTransaction.animationDuration = animated ? 0.32 : 0
        turntable.simdOrientation = tilt * spin
        SCNTransaction.commit()
        stage.setNeedsDisplay()
    }
    private let ground = CAGradientLayer()
    private var rig: CompanionRig?
    private var link: CADisplayLink?
    private var idle: Timer?
    private var start: CFTimeInterval = 0
    private var action = Motion.breathe
    private var drag: Float = 0
    private var previous: Motion?
    var resident = false
    var onPawTap: (() -> Void)?
    private var idleBeat = 0
    private var didReach = false
    private var pointer = SIMD2<Float>.zero
    private var looking = false
    private var ear: Float = 1
    private let cover = UIImageView()
    var keepsFirstFrame = false
    // During a ceremony its display link is the sole pose owner, even after
    // reactivation or a long wait at the scratch step.
    var drivenByCeremony = false
    private func showStill(_ hold: Bool) {
        // Never composite two sets of semi-transparent fur edges or an old
        // silhouette over the moving mesh. Keep the renderer attached.
        cover.isHidden = !hold
        stage.alpha = hold ? 0 : 1
    }
    var onOpen: (() -> Void)?
    private(set) var isOpening = false
    var displayedIndex: Int? { rig?.index }
    var displayedItems: Set<Int> { rig?.loadedItems ?? [] }

    enum Motion {
        case breathe, greet, hop, signature, settle, open, arrive, blink, wake, walk
        case nuzzle, twitch, stroll, peek, focus, lift, tease

        var duration: Double {
            switch self {
            case .open: return 0.72
            case .arrive: return 0.78
            case .blink: return 0.22
            case .settle: return 0.42
            case .hop: return 1.08
            case .stroll: return 4.2
            case .nuzzle: return 1.3
            case .tease: return 1.62
            case .twitch: return 0.89
            case .peek: return 2.12
            case .focus: return 0.36
            case .lift: return 0.48
            case .greet: return 2.24
            case .breathe: return 1.94
            default: return 1.58
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        ground.type = .radial
        ground.colors = [UIColor.black.withAlphaComponent(0.25).cgColor, UIColor.clear.cgColor]
        ground.startPoint = CGPoint(x: 0.5, y: 0.5)
        ground.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(ground)

        stage.isOpaque = false
        stage.backgroundColor = .clear
        stage.isUserInteractionEnabled = false
        stage.antialiasingMode = .multisampling4X
        stage.rendersContinuously = false
        addSubview(stage)
        cover.isHidden = true
        addSubview(cover)
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        let lens = SCNNode()
        camera.projectionDirection = .vertical
        camera.zNear = 60
        camera.zFar = 1800
        lens.camera = camera
        lens.position = SCNVector3(0, 0, 1150)
        scene.rootNode.addChildNode(lens)
        scene.rootNode.addChildNode(turntable)
        stage.scene = scene
        stage.pointOfView = lens

        func illuminate(_ type: SCNLight.LightType, _ color: UIColor, _ at: SCNVector3) {
            let node = SCNNode()
            let light = SCNLight()
            light.type = type
            light.color = color
            node.light = light
            node.position = at
            scene.rootNode.addChildNode(node)
        }
        illuminate(.ambient, UIColor(white: 0.66, alpha: 1), SCNVector3Zero)
        illuminate(.omni, UIColor(red: 0.56, green: 0.53, blue: 0.51, alpha: 1), SCNVector3(-420, 660, 800))
        illuminate(.omni, UIColor(red: 0.38, green: 0.44, blue: 0.58, alpha: 1), SCNVector3(560, 290, -540))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoomStage(_:))))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(liftBuddy(_:)))
        hold.minimumPressDuration = 0.34
        addGestureRecognizer(hold)
        isAccessibilityElement = true
        accessibilityTraits = .button
        for name in [UIApplication.willResignActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(stopMotion), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleIdle),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if stage.bounds.size != bounds.size { cover.image = nil }
        stage.frame = bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let width: CGFloat = inspecting ? 340 : (rig?.hasFace == true ? 278 : 318)
        let framing: CGFloat = inspecting ? 346 : (rig?.hasFace == true ? 312 : 366)
        let height = max(framing, width * bounds.height / bounds.width) / zoom
        camera.fieldOfView = 2 * atan(height / 2300) * 180 / .pi
        let unit = bounds.height / height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ground.bounds = CGRect(x: 0, y: 0, width: 208 * unit, height: 36 * unit)
        ground.position = CGPoint(x: bounds.midX, y: bounds.midY + (rig?.index == 0 ? 142 : (rig?.floorDepth ?? 156)) * unit)
        CATransaction.commit()
        stage.setNeedsDisplay()
        holdFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopMotion() }
        else { scheduleIdle(); stage.setNeedsDisplay(); setNeedsLayout() }
    }

    func configure(items: [String]) {
        let pieces = items.compactMap { BuddyItem.item($0) }
        configure(index: pieces.last?.slot ?? 1, slots: Set(pieces.map(\.slot)))
    }

    func configure(index: Int) {
        configure(index: index, slots: index > 1 ? [index] : [])
    }

    private func configure(index: Int, slots: Set<Int>) {
        guard !isOpening, index >= 0, rig?.index != index || rig?.loadedItems != slots else { return }
        stopMotion()
        cover.image = nil
        if let rig, index > 0, rig.index > 0 {
            // Keep the face, body, camera and skeleton alive while changing a single layer.
            rig.dress(index: index, slots: slots)
        } else {
            let model = CompanionRig(index: index)
            if index > 0 { model.dress(index: index, slots: slots) }
            rig?.root.removeFromParentNode()
            turntable.addChildNode(model.root)
            rig = model
        }
        accessibilityLabel = index == 0 ? "MarcoBuddy 礼盒" : (slots.isEmpty ? "素身" :
            BuddyItem.all.filter { slots.contains($0.slot) }.map(\.name).joined(separator: "、"))
        accessibilityHint = index == 0 ? "轻点两下，迎接小幽灵" : "轻点两下和小幽灵互动"
        setNeedsLayout()
        stage.setNeedsDisplay()
        scheduleIdle()
    }

    func unwrap(into index: Int, replay: Bool = false, completion: @escaping () -> Void) {
        guard !isOpening else { return }
        guard let window else { if !replay { configure(index: index) }; completion(); return }
        stopMotion()
        isOpening = true
        isHidden = true
        let ceremony = MarcoBuddyReveal(from: self, index: index, window: window) { [weak self] in
            self?.isOpening = false
            if !replay { self?.configure(index: index) }
            completion()
            self?.isHidden = false
            self?.scheduleIdle()
            MarcoHaptics.success()
            let message = replay ? "重播结束" : "已领取小幽灵"
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        window.addSubview(ceremony)
        ceremony.begin()
    }

    func perform(_ motion: Motion, at progress: Float) {
        idle?.invalidate()
        showStill(false)
        rig?.pose(motion, progress, drag: 0)
        stage.setNeedsDisplay()
    }

    func holdCurrentPose() -> UIImage {
        let frame = still()
        cover.frame = bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.image = frame
        showStill(true)
        return frame
    }

    func still() -> UIImage {
        layoutIfNeeded()
        stage.layoutIfNeeded()
        SCNTransaction.flush()
        return stage.snapshot()
    }

    // A non-continuous SCNView may miss its first drawable when presented in a sheet.
    // Keep the actual posed mesh visible until we start drawing live frames.
    private func holdFrame() {
        guard keepsFirstFrame, window != nil, bounds.width > 1, bounds.height > 1,
              rig != nil, link == nil, !isOpening else { return }
        cover.frame = bounds
        if cover.image == nil {
            stage.layoutIfNeeded()
            SCNTransaction.flush()
            cover.image = stage.snapshot()
        }
        showStill(true)
    }

    override func accessibilityActivate() -> Bool {
        react()
        return true
    }

    #if targetEnvironment(simulator)
    func inspectForTesting(_ point: Viewpoint) -> UIImage {
        stopMotion()
        look(from: point, animated: false)
        let result = still()
        look(from: .front, animated: false)
        return result
    }

    func sampleReactionForTesting(_ motion: Motion, t: Float) -> UIImage {
        stopMotion()
        rig?.pose(motion, t, drag: -1, pitch: 0.5)
        SCNTransaction.flush()
        let image = stage.snapshot()
        stopMotion()
        return image
    }

    func sampleTurnForTesting() -> UIImage {
        stopMotion()
        rig?.pose(.walk, 0.43, drag: 0)
        SCNTransaction.flush()
        let image = stage.snapshot()
        stopMotion()
        return image
    }

    func sampleGreetingForTesting(blink: Bool = false) -> UIImage {
        stopMotion()
        rig?.pose(blink ? .blink : .greet, blink ? 0.5 : 0.47, drag: 0)
        let image = stage.snapshot()
        stopMotion()
        return image
    }
    #endif

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !isOpening, !drivenByCeremony else { return }
        guard let rig, rig.hasFace, !UIAccessibility.isReduceMotionEnabled else { react(); return }
        let point = tap.location(in: stage)
        if let mouth = rig.visibleMouth {
            let screen = stage.projectPoint(mouth)
            let dx = point.x - CGFloat(screen.x), dy = point.y - CGFloat(screen.y)
            if hypot(dx, dy) <= max(20, min(bounds.width, bounds.height) * 0.13 * zoom) {
                guard interruptible else { return }
                MarcoHaptics.selection()
                ear = dx < 0 ? -1 : 1
                play(.tease)
                return
            }
        }
        guard !inspecting else { react(); return }
        let x = point.x / max(1, bounds.width)
        let y = point.y / max(1, bounds.height)
        guard y < 0.49 else { react(); return }
        guard interruptible else { return }
        MarcoHaptics.selection()
        ear = x < 0.5 ? -1 : 1
        play(abs(x - 0.5) > 0.115 && y < 0.36 ? .twitch : .nuzzle)
    }

    private var interruptible: Bool {
        link == nil || action == .breathe || action == .stroll || action == .peek || action == .focus
    }

    // The header observes touches without swallowing taps or vertical scroll.
    func follow(_ point: CGPoint?) {
        guard resident, !isOpening, !drivenByCeremony, rig?.hasFace == true,
              !UIAccessibility.isReduceMotionEnabled, interruptible else { return }
        if let point {
            pointer = SIMD2(Float(tanh((point.x - bounds.midX) / max(1, bounds.width * 0.45))),
                            Float(tanh((bounds.height * 0.34 - point.y) / max(1, bounds.height * 0.42))))
            if !looking {
                focusWeight = 0
                play(.focus)
                looking = true
            }
        } else if looking {
            looking = false
            start = CACurrentMediaTime()
        }
    }

    @objc func react() {
        guard !isOpening, let rig else { return }
        if rig.index == 0 { onOpen?(); return }
        guard interruptible else { return }
        MarcoHaptics.selection()
        let options: [Motion] = [.greet, .hop, .signature]
        let next = options.filter { $0 != previous }.randomElement() ?? .signature
        previous = next
        play(UIAccessibility.isReduceMotionEnabled ? .blink : next)
    }

    @objc private func zoomStage(_ pinch: UIPinchGestureRecognizer) {
        guard inspecting, pinch.state == .began || pinch.state == .changed else { return }
        zoom = min(2.4, max(1, zoom * pinch.scale))
        pinch.scale = 1
        setNeedsLayout()
    }

    @objc private func liftBuddy(_ hold: UILongPressGestureRecognizer) {
        guard let parent = superview else { return }
        let location = hold.location(in: parent)
        switch hold.state {
        case .began:
            guard visible else { return }
            stopMotion()
            grip = location
            play(.lift)
            holding = true
            MarcoHaptics.selection()
        case .changed where holding:
            let w = max(1, bounds.width * 0.25)
            let h = max(1, bounds.height * 0.24)
            displacement.x = w * tanh((location.x - grip.x) / w)
            displacement.y = min(h * 0.43, h * tanh((location.y - grip.y) / h))
        case .ended, .cancelled, .failed:
            guard holding else { return }
            holding = false
            releaseWeight = min(1, Float((CACurrentMediaTime() - start) * 5))
            releaseSway = sway
            displacement = CGPoint(x: transform.tx, y: transform.ty)
            start = CACurrentMediaTime()
        default: break
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPinchGestureRecognizer { return inspecting }
        if gestureRecognizer is UILongPressGestureRecognizer {
            return resident && !inspecting && !isOpening && !drivenByCeremony && rig?.hasFace == true
                && !UIAccessibility.isReduceMotionEnabled && interruptible
        }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === self else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        if inspecting { return true }
        let v = pan.velocity(in: self)
        return !isOpening && !holding && !drivenByCeremony && !UIAccessibility.isReduceMotionEnabled && abs(v.x) > abs(v.y)
    }

    @objc private func track(_ pan: UIPanGestureRecognizer) {
        guard !isOpening else { return }
        if inspecting {
            guard pan.state == .began || pan.state == .changed else { return }
            if pan.state == .began {
                turntable.removeAllAnimations()
                onManualOrbit?()
                accessibilityValue = "自由视角"
            }
            let delta = pan.translation(in: self)
            pan.setTranslation(.zero, in: self)
            let gain = Float.pi / Float(max(80, min(bounds.width, bounds.height) * 0.8))
            yaw = (yaw + Float(delta.x) * gain).truncatingRemainder(dividingBy: 2 * .pi)
            elevation = max(-.pi / 2, min(.pi / 2, elevation + Float(delta.y) * gain))
            rotateStage(animated: false)
            return
        }
        switch pan.state {
        case .began, .changed:
            if pan.state == .began { stopMotion() }
            showStill(false)
            drag = Float(tanh(pan.translation(in: self).x / max(1, bounds.width * 0.32)))
            rig?.pose(.settle, 0, drag: drag)
            stage.setNeedsDisplay()
        case .ended, .cancelled, .failed: play(.settle)
        default: break
        }
    }

    private var visible: Bool {
        guard let window, !isHidden, UIApplication.shared.applicationState == .active else { return false }
        return window.bounds.intersects(convert(bounds, to: window))
    }

    @objc private func scheduleIdle() {
        idle?.invalidate()
        guard !drivenByCeremony, window != nil, !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        idle = Timer.scheduledTimer(withTimeInterval: Double.random(in: 2.6...4.6), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.visible, self.link == nil, !self.isOpening else { return }
                self.idleBeat = (self.idleBeat + 1) % 5
                let cycle: [Motion] = [.breathe, .peek, .breathe, .stroll, .breathe]
                self.play(self.resident && self.rig?.hasFace == true ? cycle[self.idleBeat] : .breathe)
            }
        }
    }

    private func play(_ next: Motion) {
        idle?.invalidate()
        link?.invalidate()
        link = nil
        guard visible else { stopMotion(); return }
        if keepsFirstFrame { layoutIfNeeded(); holdFrame() }
        if next != .focus { looking = false }
        transform = .identity
        didReach = false
        action = next
        start = CACurrentMediaTime()
        let timer = CADisplayLink(target: self, selector: #selector(tick))
        timer.preferredFramesPerSecond = next == .breathe || ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        stage.preferredFramesPerSecond = timer.preferredFramesPerSecond
        link = timer
        rig?.pose(next, 0, drag: drag)
        timer.add(to: .main, forMode: .common)
        stage.isPlaying = true
        if keepsFirstFrame { showStill(false) }
    }

    @objc private func tick() {
        guard visible else { stopMotion(); return }
        let t = Float((CACurrentMediaTime() - start) / action.duration)
        if action == .focus {
            if looking { focusWeight = min(1, t * 2.4) }
            let strength = looking ? focusWeight : focusWeight * max(0, 1 - t)
            rig?.pose(.focus, strength, drag: pointer.x, pitch: pointer.y)
            if !looking && t >= 1 { stopMotion(); scheduleIdle() }
            return
        }
        if action == .lift {
            let weight: Float
            if holding {
                let dx = displacement.x - transform.tx
                let dy = displacement.y - transform.ty
                let dt = min(0.08, (link?.targetTimestamp ?? 0) - (link?.timestamp ?? 0))
                let ease = CGFloat(1 - exp(-23 * dt))
                transform = CGAffineTransform(translationX: transform.tx + ease * dx, y: transform.ty + ease * dy)
                let inertia = Float(tanh(-dx / max(1, bounds.width * 0.09)))
                sway += Float(ease) * (inertia + 0.16 * sin(t * 4.7) - sway)
                weight = min(1, t * 2.4)
            } else {
                guard t < 1 else { stopMotion(); scheduleIdle(); return }
                let fall = cos(t * 5.2) * (1 - t) * (1 - t)
                transform = CGAffineTransform(translationX: displacement.x * CGFloat(fall),
                                              y: displacement.y * CGFloat(fall))
                sway = releaseSway * fall
                weight = releaseWeight * fall
            }
            rig?.pose(.lift, weight, drag: sway, pitch: sin(t * 5.6))
            return
        }
        if action == .stroll {
            // Approach the controls, investigate, and pad back to the resting spot.
            let step = CGFloat(min(1, max(0, min(t, 1-t) / 0.345)))
            let travel = step * step * (3 - 2 * step)
            transform = CGAffineTransform(translationX: -bounds.width * 0.185 * travel, y: 0)
            if !didReach && t >= 0.49 { didReach = true; onPawTap?() }
        }
        if t >= 1 {
            stopMotion()
            scheduleIdle()
        } else {
            rig?.pose(action, t, drag: (action == .twitch || action == .tease) ? ear : drag)
        }
    }

    @objc private func stopMotion() {
        idle?.invalidate()
        link?.invalidate()
        link = nil
        stage.isPlaying = false
        if drivenByCeremony { return }
        drag = 0
        holding = false
        displacement = .zero
        sway = 0
        looking = false
        transform = .identity
        rig?.pose(.breathe, 0, drag: 0)
        stage.setNeedsDisplay()
        holdFrame()
    }
}

@MainActor
private final class CompanionRig {
    private(set) var index: Int
    private let skeleton = SCNNode()
    private var layers: [Int: [SCNNode]] = [:]
    var loadedItems: Set<Int> { Set(layers.keys) }

    func dress(index: Int, slots: Set<Int>) {
        guard hasFace else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        for id in loadedItems.subtracting(slots) {
            layers.removeValue(forKey: id)?.forEach { $0.removeFromParentNode() }
        }
        for id in slots.subtracting(loadedItems).sorted() {
            guard let data = NSDataAsset(name: "marco_companion_\(id)")?.data,
                  data.starts(with: "MCA2".utf8) else {
                assertionFailure("Missing wardrobe component")
                continue
            }
            let start = root.childNodes.count
            load(data, from: 4, joints: [], skeleton: skeleton)
            layers[id] = Array(root.childNodes.dropFirst(start))
        }
        self.index = index
    }
    let root = SCNNode()
    private let head = SCNNode(), left = SCNNode(), right = SCNNode()
    private let lids = SCNNode(), sparks = SCNNode()
    private var articulations: [SCNNode] = []
    private var tipBones: [SCNNode] = []
    private var dynamics: BuddyDynamics
    private var motionData: [SIMD4<Float>] = []
    private var ranges: [Range<Int>] = []
    private var firstFrame = 2
    private(set) var floorDepth: CGFloat = 156
    private var restCenter: Float = 0
    private var chinMaterial: SCNMaterial?
    private var eyelidSurface: SCNNode?
    private let eyelidShapes = SCNMorpher()

    init(index: Int) {
        self.index = index
        dynamics = BuddyDynamics(index: 6)
        guard let data = NSDataAsset(name: "marco_companion_\(index == 0 ? 0 : 1)")?.data else {
            assertionFailure("Missing bundled companion mesh")
            return
        }
        root.addChildNode(skeleton)
        if index == 0 {
            guard data.starts(with: "MCM3".utf8) else { return }
            let joints = [root, head, left, right, SCNNode(), SCNNode(), SCNNode(), lids, SCNNode(), sparks]
            let controls: [(SCNNode, Float, Float)] = [
                (head, 0, 33), (left, -41, -46), (right, 41, -46), (lids, 0, -34), (sparks, 0, 37)
            ]
            for (node, x, y) in controls {
                node.pivot = SCNMatrix4MakeTranslation(x, y, 0)
                node.position = SCNVector3(x, y, 0)
                root.addChildNode(node)
            }
            load(data, from: 4, joints: joints, skeleton: skeleton)
        } else {
            let articulated = data.starts(with: "MCM8".utf8)
            guard data.count >= 40, articulated || data.starts(with: "MCM6".utf8) else { return }
            let size = data[4..<8].reversed().reduce(0) { $0 * 256 + Int($1) }
            guard size >= 32, size % 16 == 0, size + 8 < data.count else { return }
            motionData = Array(repeating: SIMD4<Float>.zero, count: size / 16)
            _ = motionData.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 8..<(8 + size)) }
            let boneCount = articulated ? 30 : 18
            firstFrame = articulated ? 21 : 2
            guard motionData.count >= firstFrame, motionData[0].x == Float(boneCount) else { return }
            if articulated {
                restCenter = motionData[2].z
                floorDepth = CGFloat(restCenter - motionData[2].w)
                let pivots = motionData[3..<firstFrame].map { SIMD3<Float>($0.x, $0.y, $0.z) }
                dynamics = BuddyDynamics(index: 6, bindPivots: pivots)
            }
            for _ in 0..<boneCount {
                // Bone matrices already include the complete parent chain,
                // including the two-link leg solve for a planted foot.
                let bone = SCNNode()
                skeleton.addChildNode(bone)
                articulations.append(bone)
                let tip = SCNNode()
                skeleton.addChildNode(tip)
                tipBones.append(tip)
            }
            var start = 0
            for n in 1...(articulated ? 9 : 7) {
                let frames = motionData[n / 4][n % 4]
                guard (2...240).contains(frames) else { return }
                let end = start + Int(frames)
                ranges.append(start..<end)
                start = end
            }
            guard firstFrame + start * (1 + 3 * articulations.count) == motionData.count else {
                ranges.removeAll()
                return
            }
            load(data, from: size + 8, joints: [], skeleton: skeleton)
        }
        pose(.breathe, 0, drag: 0)
    }

    private func load(_ data: Data, from start: Int, joints: [SCNNode], skeleton: SCNNode) {
        let bones = articulations
        let atlas = index == 1 ? 0 : (index <= 4 ? 1 : 2)
        let coat = bones.count != 18 ? nil : UIImage(named: "marco_coat_\(atlas)")
        let rest = bones.map { _ in NSValue(scnMatrix4: SCNMatrix4Identity) }
        var offset = start
        var lidTargets: [SCNGeometry] = []
        while offset + 8 <= data.count {
            let joint = Int(data[offset]), kind = Int(data[offset + 1])
            let count = Int(data[offset + 2]) + Int(data[offset + 3]) * 256
            let length = data[(offset + 4)..<(offset + 8)].reversed().reduce(0) { $0 * 256 + Int($1) }
            offset += 8
            let skinned = joint == 10
            let stride = 48
            let geometryEnd = offset + count * stride
            let weightsEnd = geometryEnd + (skinned ? count * 16 : 0)
            let end = weightsEnd + (skinned ? count * 8 : 0)
            let next = end + 2 * length
            let isLid = (11...13).contains(joint) && bones.count == 18
            guard skinned || isLid || joints.indices.contains(joint), count > 0, length % 3 == 0, next <= data.count else { return }
            let vertices = data.subdata(in: offset..<geometryEnd)
            func channel(_ semantic: SCNGeometrySource.Semantic, _ size: Int, _ at: Int) -> SCNGeometrySource {
                return SCNGeometrySource(data: vertices, semantic: semantic, vectorCount: count,
                    usesFloatComponents: true, componentsPerVector: size, bytesPerComponent: 4,
                    dataOffset: at, dataStride: stride)
            }
            let element = SCNGeometryElement(data: data.subdata(in: end..<next), primitiveType: .triangles,
                                             primitiveCount: length / 3, bytesPerIndex: 2)
            let shape = SCNGeometry(sources: [channel(.vertex, 3, 0), channel(.normal, 3, 12),
                                              channel(.texcoord, 2, 24), channel(.color, 4, 32)], elements: [element])
            let material = SCNMaterial()
            material.isDoubleSided = true
            material.readsFromDepthBuffer = true
            material.writesToDepthBuffer = true
            if bones.count == 30 {
                // Baked contact colour is linear. Use the same studio key and
                // edge light all around, including the back of the costume.
                material.lightingModel = .constant
                material.diffuse.contents = UIColor.white
                if kind == 5 {
                    // The rose visor sits in front of independently animated eyes.
                    material.transparency = 0.36
                    material.writesToDepthBuffer = false
                    material.isDoubleSided = false
                }
                let shine = kind == 2 ? "0.058" : (kind == 4 ? "0.006" : "0.014")
                let edge = kind == 4 ? "0.012" : "0.043"
                let satin = kind == 0 ? "0.098" : "0.0"
                let isFace = kind == 0 && start > 4
                if isFace { chinMaterial = material }
                let uniform = isFace ? "#pragma arguments\nfloat buddyRetract;" : ""
                let contact = isFace ? "_surface.diffuse.rgb *= 1.0 + buddyRetract * _surface.diffuseTexcoord.x;" : ""
                material.shaderModifiers = [.surface: """
                    \(uniform)
                    #pragma body
                    \(contact)
                    float3 N = normalize(_surface.normal);
                    float key = clamp(dot(N,normalize(float3(-0.52,0.76,1.0))) * 0.64 + 0.41, 0.0, 1.0);
                    float glint = pow(max(0.0,dot(N,normalize(float3(-0.46,0.56,1.65)))),24.0);
                    float rim = pow(clamp(1.0 - abs(N.z), 0.0, 1.0),2.4) * (0.47 + 0.53*N.y);
                    float3 light = float3(0.31,0.347,0.403) + float3(0.575,0.558,0.546) * key;
                    // Long soft reflection across fabric folds. The camera-space
                    // surface normal changes continuously during orbit and skinning.
                    float band = pow(max(0.0,dot(N,normalize(float3(-0.18,0.12,1.0)))),16.0);
                    float sheen = band * exp(-23.0*(N.x+0.18)*(N.x+0.18));
                    light += float3(0.93,0.97,1.0) * (sheen * \(satin));
                    _surface.diffuse.rgb = _surface.diffuse.rgb * light
                        + float3(0.83,0.76,1.0) * (rim * \(edge)) + glint * \(shine);
                    """]
                if isFace { material.setValue(NSNumber(value: Float(0)), forKey: "buddyRetract") }
            } else if kind == 1, let coat {
                // Keep the face's painted highlights, while letting grazing
                // surfaces roll into shadow as their actual normals turn.
                material.lightingModel = .constant
                if skinned {
                    material.shaderModifiers = [.surface: """
                        #pragma body
                        float3 N = normalize(_surface.normal);
                        float key = max(dot(N, normalize(float3(-0.45, 0.6, 1.0))), 0.0);
                        float rim = pow(1.0 - clamp(abs(N.z), 0.0, 1.0), 2.0);
                        _surface.diffuse.rgb *= (0.78 + 0.25 * key + 0.07 * rim);
                        """]
                }
                material.diffuse.contents = coat
                material.diffuse.mipFilter = .linear
                material.diffuse.minificationFilter = .linear
                material.diffuse.magnificationFilter = .linear
            } else {
                material.lightingModel = .blinn
                material.locksAmbientWithDiffuse = true
                material.diffuse.contents = UIColor.white
            }
            material.specular.contents = UIColor(white: kind == 2 || kind == 5 ? 0.42 : 0.06, alpha: 1)
            material.shininess = kind == 5 ? 0.5 : 0.32
            shape.materials = [material]
            let part = SCNNode(geometry: shape)
            if bones.count == 30 && kind == 5 { part.renderingOrder = 10 }
            if isLid {
                if joint == 11 {
                    eyelidSurface = part
                    part.isHidden = true
                    bones[2].addChildNode(part)
                } else {
                    lidTargets.append(shape)
                    if joint == 13 {
                        eyelidShapes.calculationMode = .normalized
                        eyelidShapes.targets = lidTargets
                        eyelidSurface?.morpher = eyelidShapes
                    }
                }
            } else if skinned {
                // Skin data is always tightly packed, with no leading bytes.
                // An interleaved vertex source is valid for positions but can
                // be interpreted as unequal vector counts by SCNSkinner.
                let weights = SCNGeometrySource(data: data.subdata(in: geometryEnd..<weightsEnd),
                    semantic: .boneWeights, vectorCount: count, usesFloatComponents: true,
                    componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
                var ids = data.subdata(in: weightsEnd..<end)
                let groom = kind == 3
                if groom {
                    // Fur triangles are root-left, root-right, tip. Only the
                    // third vertex uses the spring palette. Never detach a root.
                    ids.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                        let words = buffer.bindMemory(to: UInt16.self)
                        for tip in Swift.stride(from: 2, to: count, by: 3) {
                            for k in 0..<4 { words[4*tip+k] += UInt16(bones.count) }
                        }
                    }
                }
                let indices = SCNGeometrySource(data: ids,
                    semantic: .boneIndices, vectorCount: count, usesFloatComponents: false,
                    componentsPerVector: 4, bytesPerComponent: 2, dataOffset: 0, dataStride: 8)
                let skin = SCNSkinner(baseGeometry: shape, bones: groom ? bones + tipBones : bones,
                                      boneInverseBindTransforms: groom ? rest + rest : rest,
                                      boneWeights: weights, boneIndices: indices)
                skin.skeleton = skeleton
                part.skinner = skin
                root.addChildNode(part)
            } else {
                joints[joint].addChildNode(part)
            }
            offset = next
        }
    }

    var hasFace: Bool { articulations.count == 30 }

    var visibleMouth: SCNVector3? {
        guard hasFace else { return nil }
        let mouth = articulations[29]
        guard mouth.convertVector(SCNVector3(0, 0, 1), to: nil).z > 0.2 else { return nil }
        return mouth.convertPosition(SCNVector3(0, 16, 51), to: nil)
    }

    func pose(_ motion: MarcoMascotView.Motion, _ t: Float, drag: Float, pitch: Float = 0) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        if index == 0 {
            poseGift(motion, t, drag)
            return
        }
        guard ranges.count == 7 || ranges.count == 9 else { return }
        let articulated = ranges.count == 9
        let clip: Int
        var progress = t
        switch motion {
        case .breathe: clip = 0
        case .wake, .walk:
            clip = articulated ? (motion == .wake ? 7 : 8) : 0
            if !articulated { progress = 0 }
        case .greet: clip = 1
        case .hop: clip = 2
        case .signature: clip = 3
        case .settle:
            clip = 4
            progress = 0.5 + 0.5 * drag * pow(1 - t, 3) * cos(t * .pi * 2)
        case .blink: clip = 5
        case .arrive: clip = 6
        case .stroll:
            if t < 0.345 || t > 0.655 {
                clip = 8
                progress = t < 0.345 ? t / 0.345 : (t - 0.655) / 0.345
            } else {
                clip = 0
                progress = (t - 0.345) / 0.31
            }
        case .tease:
            clip = 5
            progress = max(0, min(1, (t - 0.10) / 0.38))
        case .nuzzle:
            clip = 5
            progress = min(1, t * 0.88 + 0.12 * pow(t, 3))
        case .twitch, .peek, .focus:
            clip = 0
            progress = motion == .focus ? 0 : t
        case .lift:
            clip = 0
            progress = 0
        case .open: return
        }
        let span = ranges[clip]
        let sample = max(0, min(1, progress)) * Float(span.count - 1)
        let base = span.lowerBound + Int(sample)
        let stride = 1 + 3 * articulations.count
        let a = firstFrame + base * stride
        let b = firstFrame + min(span.upperBound - 1, base + 1) * stride
        let mix = sample - Float(Int(sample))
        func row(_ i: Int) -> SIMD4<Float> {
            let first = motionData[a + i]
            return first + (motionData[b + i] - first) * mix
        }
        var basePose = [simd_float4x4]()
        for i in articulations.indices {
            let j = 1 + 3*i
            basePose.append(simd_float4x4(
                row(j), row(j + 1), row(j + 2), SIMD4<Float>(0, 0, 0, 1)
            ).transpose)
        }
        if articulated {
            interact(&basePose, motion: motion, t: t, drag: drag, pitch: pitch)
            animateMouth(&basePose, motion: motion, time: t, side: drag)
        }
        let carriers = articulated ? Array(basePose.prefix(18)) :
            dynamics.performance(basePose, wake: motion == .wake ? t : nil, walk: motion == .walk ? t : nil)
        let solved = dynamics.step(carriers, at: CACurrentMediaTime())
        for i in carriers.indices {
            articulations[i].simdTransform = solved.skin[i]
            tipBones[i].simdTransform = solved.tips[i]
        }
        if articulated {
            // Facial transforms already contain all parent motion including
            // the head. Apply secondary displacement only to tip transforms.
            let drift = solved.tips[2].columns.3 - solved.skin[2].columns.3
            for i in 18..<articulations.count {
                articulations[i].simdTransform = basePose[i]
                var tip = basePose[i]
                tip.columns.3 += drift
                tipBones[i].simdTransform = tip
            }
        }
        var closure = CGFloat(row(0).x)
        if motion == .wake {
            let sleepy: Float = min(1, max(0, 1 - (t - 0.18) * 3.1))
            let slowBlink: Float = 1 - abs(t - 0.54) * 9
            let quickBlink: Float = 1 - abs(t - 0.78) * 16
            closure = CGFloat(max(sleepy, max(slowBlink, quickBlink)))
        }
        if let eyelidSurface, eyelidShapes.targets.count == 2 {
            eyelidSurface.isHidden = closure <= 0.002
            eyelidShapes.setWeight(1 - abs(2 * closure - 1), forTargetAt: 0)
            eyelidShapes.setWeight(max(0, 2 * closure - 1), forTargetAt: 1)
        }
        let appear: Float = motion == .arrive ? 1 - pow(1 - t, 4) * 0.55 : 1
        root.position.y = -restCenter * appear
        root.scale = SCNVector3(appear, appear, appear)
    }

    // The jaw, middle and tip share the head's local frame. Gather the
    // tongue up to the lips before drawing it back into the mouth. Release
    // in reverse, with a delayed curl and a small overshoot at the tip.
    private func animateMouth(_ pose: inout [simd_float4x4], motion: MarcoMascotView.Motion,
                              time: Float, side: Float) {
        typealias V = SIMD3<Float>
        let t = min(1, max(0, time))
        func ease(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let v = min(1, max(0, (x - a) / (b - a)))
            return v * v * (3 - 2 * v)
        }
        func pulse(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
            ease(a, b, t) * (1 - ease(c, d, t))
        }
        var tuck: Float = 0, curl: Float = 0, swing: Float = 0, stretch: Float = 0
        let wave = sin(2 * Float.pi * t) * sin(Float.pi * t)
        switch motion {
        case .tease:
            tuck = pulse(0.03, 0.28, 0.42, 0.65)
            stretch = pulse(0.55, 0.67, 0.70, 0.85)
            curl = pulse(0.50, 0.63, 0.68, 0.81) - 0.32 * pulse(0.74, 0.84, 0.85, 1)
            swing = side * (pulse(0.54, 0.66, 0.68, 0.81) - 0.5 * pulse(0.76, 0.87, 0.88, 1))
        case .wake:
            tuck = 1 - ease(0.28, 0.53, t)
            stretch = pulse(0.44, 0.55, 0.62, 0.86)
            curl = 0.65 * pulse(0.46, 0.58, 0.61, 0.76)
        case .nuzzle:
            tuck = pulse(0.04, 0.30, 0.62, 0.91)
            swing = -0.48 * pulse(0.78, 0.90, 0.92, 1)
        case .peek:
            tuck = pulse(0.09, 0.34, 0.63, 0.90)
        case .lift:
            tuck = ease(0, 1, t)
        case .greet, .signature:
            swing = 0.72 * wave
            stretch = 0.75 * pulse(0.25, 0.46, 0.56, 0.80)
            curl = 0.54 * pulse(0.5, 0.66, 0.71, 0.93)
        case .hop, .arrive:
            tuck = 0.53 * pulse(0, 0.13, 0.17, 0.36)
            curl = -0.55 * wave
            stretch = pulse(0.27, 0.49, 0.54, 0.74)
        case .breathe:
            tuck = 0.23 * pulse(0.28, 0.52, 0.58, 0.87)
            curl = 0.22 * wave
        case .walk, .stroll:
            swing = 0.40 * sin(t * 4 * .pi) * sin(t * .pi)
        case .twitch:
            swing = 0.55 * side * wave
        case .settle:
            swing = side * pow(1 - t, 3) * cos(t * .pi * 2)
        case .focus:
            swing = side * t * 0.32
        case .blink, .open:
            break
        }

        let rise = ease(0, 0.68, tuck)
        let slide = ease(0.46, 1, tuck)
        let lip = V(0, 21, 49)
        let offset = BuddyDynamics.offset
        let size = SIMD4<Float>(1 - 0.22 * rise, 1 - 0.66 * rise + 0.16 * stretch,
                                1 - 0.60 * rise, 1)
        let anchor = pose[2] * offset(lip + V(0, rise, -10 * slide))
        let tongue = anchor * simd_float4x4(diagonal: size) * offset(-lip)
        let hinge = V(0, 14, 53)
        let coil = simd_quatf(angle: -0.52 * curl, axis: V(1, 0, 0))
        let swivel = simd_quatf(angle: 0.40 * swing, axis: V(0, 0, 1))
        let tip = hinge + V(2.5 * swing, 1.6 * rise, 2.4 * rise + 1.2 * stretch)
        pose[28] = tongue * offset(V(0, 0, -2 * rise))
        pose[22] = tongue * offset(V(1.1 * swing, 0, 1.7 * stretch + 0.8 * curl))
        pose[23] = tongue * offset(tip) * simd_float4x4(swivel * coil) * offset(-hinge)
        let smile = V(0, 24, 48)
        let close = SIMD4<Float>(1 - 0.08 * slide, 1 - 0.57 * slide, 1, 1)
        pose[29] = pose[29] * offset(smile) * simd_float4x4(diagonal: close) * offset(-smile)
        chinMaterial?.setValue(NSNumber(value: rise), forKey: "buddyRetract")
    }

    private func interact(_ pose: inout [simd_float4x4], motion: MarcoMascotView.Motion,
                          t: Float, drag: Float, pitch: Float) {
        typealias V = SIMD3<Float>
        let pitchAxis = V(1,0,0), vertical = V(0,1,0), roll = V(0,0,1)
        func around(_ p: V, _ axis: V, _ angle: Float) -> simd_float4x4 {
            BuddyDynamics.offset(p) * simd_float4x4(simd_quatf(angle: angle, axis: axis)) * BuddyDynamics.offset(-p)
        }
        func face(_ rotation: simd_float4x4) {
            pose[2] = rotation * pose[2]
            for i in 18..<30 { pose[i] = rotation * pose[i] }
        }
        func look(_ x: Float, _ y: Float) {
            for i in 20...21 {
                let sign: Float = i == 20 ? -1 : 1
                let p = V(sign * 25.6, 47, 37)
                pose[i] = pose[i] * around(p,vertical,0.12*x) * around(p,pitchAxis,-0.08*y)
            }
            face(around(.zero,vertical,0.30*x) * around(.zero,pitchAxis,-0.18*y))
        }
        let u = sin(Float.pi * t)
        switch motion {
        case .lift:
            // The grip stays near the crown. Elbows and ankles have different
            // pivots, so extremities trail the torso as the drag reverses.
            let swing = around(V(0,72,0),roll,0.23 * drag * t)
            let fold = around(V(0,0,0),pitchAxis,-0.11 * t)
            for i in pose.indices { pose[i] = fold * pose[i] }
            face(around(.zero,pitchAxis,-0.09 * t))
            for side in 0...1 {
                let s: Float = side == 0 ? -1 : 1
                let arm = around(V(s*47,-14,-1),roll,s * (0.31 + s * 0.15 * pitch) * t)
                let elbow = around(V(s*59,-39,6),pitchAxis,(-0.19 + s * 0.27 * pitch) * t)
                pose[3+side] = arm * pose[3+side]
                for i in [5+side,7+side] { pose[i] = arm * elbow * pose[i] }
                let leg = around(V(s*23,-72,-5),pitchAxis,(0.08 + s * 0.18 * pitch) * t)
                let knee = around(V(s*26,-92,2),pitchAxis,(-0.29 - s * 0.14 * pitch) * t)
                pose[12+side] = leg * pose[12+side]
                for i in [14+side,16+side] { pose[i] = leg * knee * pose[i] }
            }
            for i in pose.indices { pose[i] = swing * pose[i] }
        case .focus:
            look(drag * t, pitch * t)
        case .tease:
            let dip = sin(2 * Float.pi * t) * u
            face(around(.zero, pitchAxis, 0.13 * dip) * around(.zero, roll, 0.14 * u * drag))
        case .nuzzle:
            let lean = sin(2 * Float.pi * t) * u
            face(around(.zero,roll,0.17*lean) * around(.zero,pitchAxis,-0.15*u))
            for i in 18...19 {
                let sign: Float = i == 18 ? -1 : 1
                pose[i] = pose[i] * around(V(sign*34,86,0),roll,-sign*0.24*u)
            }
        case .twitch:
            let i = drag < 0 ? 18 : 19
            let bounce = sin(5 * Float.pi * t) * u * (1-t)
            pose[i] = pose[i] * around(V(drag*34,86,0),roll,drag*0.62*bounce)
            look(drag*u,0.7*u)
            face(around(.zero,roll,-drag*0.08*u))
        case .peek:
            look(-u,0.5*u)
            face(around(.zero,roll,0.21*u))
        case .stroll:
            if t < 0.345 {
                let yaw = -1.55 * sin(.pi * t / 0.345)
                let turn = around(.zero,vertical,yaw)
                for i in pose.indices { pose[i] = turn * pose[i] }
            } else if t <= 0.655 {
                let reach = sin(Float.pi * (t-0.345) / 0.31)
                look(-reach,-reach)
                face(around(.zero,roll,0.15*reach))
                let arm = around(V(-47,-14,-1),roll,-0.29 * reach)
                for i in [3,5,7] { pose[i] = arm * pose[i] }
            }
        default: break
        }
    }

    private func poseGift(_ motion: MarcoMascotView.Motion, _ t: Float, _ drag: Float) {
        let p = t * .pi
        let envelope = sin(p)
        let wave = sin(5*p)*envelope
        let release = motion == .open ? min(1, max(0, (t - 0.45) * 2.1)) : 0
        let squash: Float = motion == .open ? 0.13 * sin(min(1, t * 2.1) * .pi) : 0
        let yaw: Float = motion == .settle ? drag * 0.32 * pow(1 - t, 3) * cos(p * 2) : 0
        let blink: Float = motion == .breathe ? max(0, 1 - abs(t - 0.66) * 15) : 0
        let lidLift: Float = motion == .breathe ? 5 * envelope : 55 * release
        let arm: Float = motion == .breathe ? 0.10 * envelope : 1.22 * release
        // Leave room for the raised bow even when the lid tilts toward the camera.
        let fit: Float = 1 - 0.095 * release
        root.scale = SCNVector3((1 + squash * 0.45) * fit, (1 - squash) * fit, fit)
        root.position.y = -143 * squash - 12 * release
        root.eulerAngles.y = yaw
        head.position.y = 33 + lidLift
        head.eulerAngles.z = motion == .open ? wave * 0.12 - release * 0.34 : -yaw * 0.16
        left.eulerAngles.z = -arm
        right.eulerAngles.z = arm
        lids.isHidden = blink < 0.18
        lids.scale.y = max(0.01, blink)
        sparks.isHidden = release == 0
        sparks.scale = SCNVector3(release, release, 1)
        sparks.position.y = 37 + 70 * release
    }
}

/// One live model. All six presets and the drag gesture rotate the same rig,
/// independently of its current pose. No profile or entitlement state is held.
final class BuddyOrbitViewController: UIViewController {
    private let model = MarcoMascotView(frame: .zero)
    private let directions = UISegmentedControl(items: MarcoMascotView.Viewpoint.allCases.map { $0.label })
    private let items: [String]

    init(items: [String]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = MarcoColors.canvasBackground
        navigationItem.titleView = MarcoBuddyWordmark.navigationTitle()
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        model.inspecting = true
        model.configure(items: items)
        model.accessibilityIdentifier = "marco.buddy.orbit.model"
        model.onManualOrbit = { [weak self] in self?.directions.selectedSegmentIndex = UISegmentedControl.noSegment }
        directions.accessibilityIdentifier = "marco.buddy.orbit.views"
        directions.selectedSegmentIndex = 0
        directions.addTarget(self, action: #selector(snap), for: .valueChanged)
        let name = UILabel()
        name.font = .preferredFont(forTextStyle: .title2)
        name.text = model.accessibilityLabel
        name.accessibilityTraits = .header
        let hint = UILabel()
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.text = "拖动旋转 · 捏合缩放 · 轻点互动"
        for label in [name,hint] {
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.65
        }
        let stack = UIStackView(arrangedSubviews: [name,model,hint,directions])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        let fill = stack.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -24)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 740),
            stack.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            fill,
            directions.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        model.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    @objc private func snap() {
        guard let point = MarcoMascotView.Viewpoint(rawValue: directions.selectedSegmentIndex) else { return }
        model.look(from: point)
    }

    @objc private func close() { dismiss(animated: true) }
}
