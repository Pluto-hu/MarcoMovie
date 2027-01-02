// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import Foundation
import simd

/// Reduced-order muscle and coat simulation in rig space. Only 18 carriers are integrated,
/// independent of strand count. Each strand root keeps the normal skin matrix.
public struct BuddyDynamics {
    public typealias V = SIMD3<Float>
    public typealias Matrix = simd_float4x4
    private struct Spring {
        var x = V.zero
        var v = V.zero
        mutating func integrate(_ target: V, frequency: Float, damping: Float, dt: Float) {
            let steps = max(1, Int(ceil(dt * 120)))
            let h = dt / Float(steps)
            for _ in 0..<steps {
                let acceleration = (target - x) * (frequency * frequency) - v * (2 * damping * frequency)
                v += acceleration * h
                x += v * h
            }
        }
    }
    // Rounded from sculpt_companions.py pivots(), in the same order as the bind palette.
    private static let arms: [[V]] = [
        [V(-37, -10, 0), V(25, -15, -4), V(-60, -37, 15), V(42, -53, 2), V(-49, -28, 32), V(42, -73, 10)],
        [V(-33, -18, 0), V(34, -23, 0), V(-69, -25, 8), V(57, -50, 10), V(-84, -7, 18), V(67, -72, 21)],
        [V(-44, -14, 3), V(37, -16, 3), V(-83, -9, 21), V(58, -41, 7), V(-98, 19, 32), V(71, -49, 15)],
        [V(-36, -16, 1), V(28, -17, 0), V(-64, -18, 17), V(53, -47, 4), V(-81, -10, 28), V(55, -60, 12)],
        [V(-37, -19, 0), V(34, -19, 2), V(-82, -37, 8), V(53, -55, 6), V(-69, -58, 21), V(58, -80, 11)],
        [V(-69, -33, 0), V(65, -38, -1), V(-82, -54, 10), V(81, -24, 5), V(-95, -62, 15), V(94, -9, 10)],
        [V(-34, -30, 0), V(40, -29, 0), V(-59, -48, 10), V(69, -49, 0), V(-47, -45, 24), V(65, -66, 5)],
        [V(-33, -22, -15), V(33, -22, -15), V(-71, 16, -24), V(71, 16, -24), V(-113, 2, -19), V(113, 2, -19)],
    ]
    private let index: Int
    private let anchors: [V]
    private var tension = Array(repeating: Spring(), count: 18)
    private var coat = Array(repeating: Spring(), count: 18)
    private var previous: [V]?
    private var lastTime: Double?
    public init(index: Int, bindPivots: [V]? = nil) {
        self.index = min(8, max(1, index))
        if let bindPivots, bindPivots.count == 18 {
            anchors = bindPivots
            return
        }
        let ankles: [Float] = [0,46,36,39,43,46,35,40,15]
        let ankle = ankles[self.index]
        let legs = [V(-ankle*0.77,-82,-5),V(ankle*0.77,-82,-5),
                    V(-ankle,-111,1),V(ankle,-111,1),V(-ankle,-136,2),V(ankle,-136,2)]
        anchors = [V(0,-85,-6), V(0,-51,-3), V(0,-4,0)] + Self.arms[self.index-1] +
            [V(24,-91,-25),V(73,-72,-30),V(0,87,3)] + legs
    }
    public static func offset(_ p: V) -> Matrix {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(p,1)
        return m
    }
    private func around(_ pivot: V, _ m: Matrix) -> Matrix {
        Self.offset(pivot) * m * Self.offset(-pivot)
    }
    // The celebration uses the same rig and eyelids, including chest compression,
    // elbow folds, stretching wrists and alternating support feet.
    public func performance(_ input: [Matrix], wake: Float?, walk: Float?) -> [Matrix] {
        var bones = input
        func rotation(_ radians: Float, _ axis: V) -> Matrix {
            Matrix(simd_quatf(angle: radians, axis: axis))
        }
        let yaw = V(0,1,0), pitch = V(1,0,0), roll = V(0,0,1)
        if let t = wake {
            let curl = 1 - smoothstep(0.12, 0.65, t)
            let stretch = sin(Float.pi * smoothstep(0.28, 0.94, t))
            let flying = index == 6 || index == 8
            let squat = Self.offset(V(0,-26*curl + (flying ? 14 : 4)*stretch,0))
            let chest = squat * around(anchors[1], rotation(0.38*curl-0.14*stretch, pitch))
            bones[0] = squat * bones[0]
            bones[1] = chest * bones[1]
            bones[2] = chest * around(anchors[2], rotation(0.32*curl-0.1*stretch,pitch) * rotation(-0.17*curl,roll)) * bones[2]
            bones[11] = bones[2]
            for side in 0...1 {
                let sign: Float = side == 0 ? -1 : 1
                let arm = chest * around(anchors[3+side], rotation(sign*(0.77*stretch-0.57*curl),roll) * rotation(-0.63*curl,pitch))
                let elbow = arm * around(anchors[5+side], rotation(-0.67*curl, pitch))
                bones[3+side] = arm * bones[3+side]
                bones[5+side] = elbow * bones[5+side]
                bones[7+side] = elbow * bones[7+side]
                bones[12+side] = squat * around(anchors[12+side], rotation(-0.84*curl,pitch)) * bones[12+side]
                bones[14+side] = Self.offset(V(0,-7*curl,14*curl)) * bones[14+side]
            }
            bones[9] = squat * bones[9]
            bones[10] = squat * bones[10]
        }
        if let t = walk {
            // The gaze leads the chest; the pelvis follows on the first
            // planted step. Keep the feet under the centre of weight on landing.
            let floating = index == 6 || index == 8
            let stride = t * (floating ? 4 : 6) * Float.pi
            let weight = smoothstep(0, 0.17, t) * (1 - smoothstep(0.81, 1, t))
            let wave = sin(stride) * weight
            let lift = (floating ? 7*sin(stride) : 4.6*abs(sin(stride))) * weight
            func turn(_ start: Float, _ peak: Float, _ end: Float) -> Float {
                smoothstep(start,peak,t) * (1 - smoothstep(end,1,t))
            }
            let hips = 0.79 * turn(0.09,0.46,0.79)
            let chest = 0.70 * turn(0.04,0.37,0.72)
            let gaze = 0.55 * turn(0,0.25,0.64)
            let shift = Self.offset(V(2.8 * wave, lift, 0))
            let body = shift * rotation(hips - 0.07*wave, yaw)
            let torso = shift * rotation(chest + 0.075*wave, yaw)
            let nod = around(anchors[2],rotation(0.035*wave,pitch))
            let head = shift * rotation(gaze, yaw) * nod
            for i in bones.indices {
                let sign: Float = i % 2 == 0 ? 1 : -1
                var parent = body
                switch i {
                case 1: parent = torso
                case 2,11: parent = head
                case 3...8:
                    let pivot = anchors[(i-3)%2+3]
                    let beat: Float = floating ? 0.40 : 0.26
                    let bend = rotation(beat*sign*wave,floating ? roll : pitch)
                    parent = torso * around(pivot,bend)
                case 9,10:
                    parent = body * around(anchors[9],rotation(-0.19*wave,yaw))
                case 12...17 where !floating:
                    let foot = max(0,sign*wave)
                    let rise = foot*(i < 14 ? 4 : 11) - lift*(i < 14 ? 0.35 : 1)
                    let advance = sign*11*wave
                    parent = body * Self.offset(V(0,rise,advance))
                default: break
                }
                bones[i] = parent * bones[i]
            }
        }
        return bones
    }

    public mutating func step(_ input: [Matrix], at now: Double) -> (skin: [Matrix], tips: [Matrix]) {
        precondition(input.count == 18)
        let delta = now - (lastTime ?? now)
        let dt = Float(min(0.05, max(0.001, delta)))
        lastTime = now
        var skin = input
        var tips = input
        if delta > 0.12 || delta <= 0 {
            previous = nil
            tension = Array(repeating: Spring(), count: 18)
            coat = Array(repeating: Spring(), count: 18)
        }
        var centers = [V]()
        for i in input.indices {
            let distal = (3...6).contains(i) || (12...15).contains(i) ? i+2 : nil
            let center = distal.map { (anchors[i] + anchors[$0]) * 0.5 } ?? anchors[i]
            let probe = center + (i == 2 ? V(0,55,38) : V(0,0,10))
            let pt = input[i] * SIMD4<Float>(probe,1)
            let pos = V(pt.x,pt.y,pt.z)
            centers.append(pos)
            let velocity = (pos - (previous?[i] ?? pos)) / dt
            if let j = distal {
                // Relative rotation of the hinge drives a damped, volume-preserving
                // contraction along the actual upper arm / thigh axis.
                let dot = simd_dot(input[i].columns.1, input[j].columns.1)
                let load = min(1, max(0,1-dot) * 2.8 + simd_length(velocity) * 0.0007)
                tension[i].integrate(V(load,0,0), frequency: 28, damping: 0.71, dt: dt)
                let length = 1 - min(0.105, max(0,tension[i].x.x) * 0.1)
                let radius = 1 / sqrt(length)
                let axis = simd_normalize(anchors[j]-anchors[i])
                var volume = Matrix(diagonal: SIMD4<Float>(radius,radius,radius,1))
                for k in 0..<3 { volume[k] += SIMD4<Float>(axis * (axis[k] * (length-radius)),0) }
                skin[i] = input[i] * around(center, volume)
            } else if i < 2 || (9...11).contains(i) {
                let inertia = -velocity * (i == 11 ? 0.023 : 0.012)
                let force = inertia / max(1,simd_length(inertia)/4.6)
                tension[i].integrate(force, frequency: i == 11 ? 21 : 32, damping: 0.65, dt: dt)
                skin[i] = Self.offset(tension[i].x) * input[i]
            }
            let reaches: [Float] = [0,3.3,0,1.3,2.9,3.1,0,1.9,1.1]
            let reach = max(1.1, reaches[index])
            let drift = -velocity * 0.017
            let desired = drift * min(1, reach/max(0.001,simd_length(drift)))
            coat[i].integrate(desired, frequency: 24 + Float(i%4)*3, damping: 0.57, dt: dt)
            tips[i] = Self.offset(coat[i].x) * skin[i]
        }
        previous = centers
        return (skin,tips)
    }
    private func smoothstep(_ lower: Float, _ upper: Float, _ value: Float) -> Float {
        let x = min(1,max(0,(value-lower)/(upper-lower)))
        return x*x*(3-2*x)
    }
}
