import Foundation
import simd

/// 1:1 port of Music.app's `POV` camera class (size 0xb0 = 176 bytes, vtable @ 0x102130ad0).
/// Initialized at 0x10189b798..0x10189b800; methods at 0x1018b27a8..0x1018b3090.
final class POV {

    // [pov + 0x10 .. 0x4f] cached camera basis vectors extracted from view matrix (0x1018b2f68..0x1018b3070)
    var cameraRight = SIMD3<Float>(1, 0, 0) // +0x10 / +0x40
    var cameraUp    = SIMD3<Float>(0, 1, 0) // +0x20 / +0x30

    // [pov + 0x50] panPhase (Float, incremented by dt * 0.25 @ 0x1018b2e2c)
    var panPhase: Float = 0.0

    // [pov + 0x54] current camera distance (initialized to 250.0 @ 0x10189b7c8: 0x437a0000)
    var distance: Float = 250.0 // 0x10189b7c8 (0x437a0000)

    // [pov + 0x58, +0x5c] rotation angles (x = pitch, y = yaw), divided by 565.48669 (180*pi) @ 0x1018b2f0c
    var angles = SIMD2<Float>(0, 0)

    // [pov + 0x60, +0x64] angular velocity (0x1018b2db0..0x1018b2dc0)
    var angVel = SIMD2<Float>(0, 0)

    // [pov + 0x68, +0x6c] angular acceleration (0x1018b29e8, 0x1018b2b14, 0x1018b2d94)
    var angAccel = SIMD2<Float>(0, 0)

    // [pov + 0x70, +0x74, +0x78] camera pan offset (0x1018b2e08..0x1018b2e28)
    var panOffset = SIMD3<Float>(0, 0, 0)

    // [pov + 0x7c] targetDistance (0x1018b2820)
    var targetDistance: Float = 350.0

    // [pov + 0x80] idlePhase (0x1018b2c3c, 0x1018b2d04)
    var idlePhase: Float = 0.0

    // [pov + 0x84] orbitRadius = 60.0 (0x101b00bc8[0])
    var orbitRadius: Float = 60.0 // 0x101b00bc8

    // [pov + 0x88] minDist = 300.0 (0x101b00bc8[1]), [pov + 0x8c] maxDist = 500.0 (0x10189b7ec: 0x43fa0000)
    var minDist: Float = 300.0 // 0x101b00bc8
    var maxDist: Float = 500.0 // 0x10189b7ec (0x43fa0000)

    // [pov + 0x90] lastOrbCount = -1 (0x10189b7e8)
    var lastOrbCount: Int = -1

    // [pov + 0x94] nextAutoKickTimeSec (0x1018b2a70, 0x1018b2b9c)
    var nextAutoKickTimeSec: UInt32 = 0

    // [pov + 0x98] lastPitchKickMs, [pov + 0xa0] lastYawKickMs (0x1018b2a7c, 0x1018b2ba8)
    var lastPitchKickMs: Double = 0.0
    var lastYawKickMs: Double = 0.0

    // [pov + 0xa8] idleInitialized (0x1018b2c04)
    var idleInitialized: Bool = false

    // Computed matrices for the current frame
    var viewMatrix: simd_float4x4 = matrix_identity_float4x4
    var projMatrix: simd_float4x4 = matrix_identity_float4x4
    var viewProjMatrix: simd_float4x4 = matrix_identity_float4x4

    /// Exact `0x1018b27b0` (vtable +0x10): RandomizeDistance(model).
    func randomizeDistance(model: MagnetosphereModel, orbCount: Int) {
        let base = model.randRange(minDist, maxDist) // 0x1018b27cc..0x1018b27ec
        targetDistance = base + Float(orbCount * 5)  // 0x1018b2814..0x1018b2820
    }

    /// Exact `0x1018b2858` (vtable +0x30): ResetRanges().
    func resetRanges() {
        orbitRadius = 60.0 // 0x101b00bc8
        minDist = 300.0    // 0x101b00bc8
        maxDist = 500.0    // 0x1018b2858 (0x43fa0000)
    }

    /// Exact `0x1018b2934` (vtable +0x40): SetDistanceRange(lo, hi, model).
    func setDistanceRange(lo: Float, hi: Float, model: MagnetosphereModel, orbCount: Int) {
        minDist = lo
        maxDist = hi
        if targetDistance > hi || targetDistance < lo { // 0x1018b293c..0x1018b2944
            randomizeDistance(model: model, orbCount: orbCount)
        }
    }

    /// Exact `0x1018b2968` (vtable +0x48): KickPitch(timeSec, model, force).
    func kickPitch(timeSec: Double, model: MagnetosphereModel, force: Bool = false) {
        let timeMs = timeSec * 1000.0 // 0x1018b2998 (0x101a307e0 = 1000.0)
        if !force && (timeMs - lastPitchKickMs) < 4000.0 { // 0x1018b29a4 (0x101a77848 = 4000.0)
            return
        }
        var a = model.randRange(0.001, 0.0020000001) // 0x101aeb054, 0x101aeb1e4
        if model.randRange(0.0, 1.0) > 0.5 { // 0x1018b2a14..0x1018b2a24
            a = -a
        }
        angAccel.x = a
        nextAutoKickTimeSec = UInt32(max(0.0, Float(timeSec) + model.randRange(5.0, 12.0))) // 0x1018b2a54..0x1018b2a70
        lastPitchKickMs = timeMs
    }

    /// Exact `0x1018b2a94` (vtable +0x50): KickYaw(timeSec, model, force).
    func kickYaw(timeSec: Double, model: MagnetosphereModel, force: Bool = false) {
        let timeMs = timeSec * 1000.0 // 0x1018b2ac4 (0x101a307e0 = 1000.0)
        if !force && (timeMs - lastYawKickMs) < 4000.0 { // 0x1018b2ad0 (0x101a77848 = 4000.0)
            return
        }
        var a = model.randRange(0.001, 0.0020000001) // 0x101aeb054, 0x101aeb1e4
        if model.randRange(0.0, 1.0) > 0.5 { // 0x1018b2b40..0x1018b2b50
            a = -a
        }
        angAccel.y = a
        nextAutoKickTimeSec = UInt32(max(0.0, Float(timeSec) + model.randRange(5.0, 12.0))) // 0x1018b2b80..0x1018b2b9c
        lastYawKickMs = timeMs
    }

    /// Exact `0x1018b2bc0` (vtable +0x58): Update(aspect, model, dt, idle, frozen).
    func update(aspect: Float, model: MagnetosphereModel, orbCount: Int, dt: Float, timeSec: Double, idle: Bool = false, frozen: Bool = false) {
        if !frozen {
            if idle {
                if !idleInitialized {
                    idleInitialized = true
                    let arg = max(-1.0, min(1.0, (distance / maxDist - 0.85000002) / 0.69999999)) // 0x101b384d0, 0x101ae0a60
                    idlePhase = asinf(arg) // 0x1018b2c38
                }
                if Float(timeSec) > Float(nextAutoKickTimeSec) { // 0x1018b2c70
                    kickPitch(timeSec: 1.0, model: model, force: false)
                    kickYaw(timeSec: 1.0, model: model, force: false)
                }
                distance = maxDist * (sinf(idlePhase) * 0.69999999 + 0.85000002) // 0x1018b2cd8..0x1018b2cf4
                idlePhase += dt * 0.0060000001 // 0x101aeb1e0
            } else {
                idleInitialized = false
            }

            if orbCount != lastOrbCount { // 0x1018b2d34
                randomizeDistance(model: model, orbCount: orbCount)
                lastOrbCount = orbCount
            }

            // 0x1018b2d7c..0x1018b2e34
            let step = dt * 0.25 // 0x1018b2d7c (fmov s0, #0.25)
            angAccel *= powf(0.89999998, step) // 0x101a2edf4
            angVel = angVel * powf(0.99000001, step) + angAccel * step // 0x101aeb164

            // 0x1018b2dc4..0x1018b2ddc: clampMagnitude(angVel, step * 0.015) via 0x100797920
            let maxAngStep = step * 0.015 // 0x101aeb1b4
            let velLenSq = angVel.x * angVel.x + angVel.y * angVel.y
            var clampedStep = angVel
            if velLenSq > maxAngStep * maxAngStep && velLenSq > 0 {
                clampedStep = angVel * (maxAngStep / sqrtf(velLenSq)) // 0x100797940..0x100797948
            }
            angles += clampedStep

            if !idle {
                distance = distance - (distance - targetDistance) * step // 0x1018b2de4..0x1018b2df8
            }

            // 0x1018b2dfc..0x1018b2e34: camera Lissajous pan
            panOffset.x = cosf(panPhase) * orbitRadius
            panOffset.y = sinf(panPhase * 0.64999998) * orbitRadius // 0x101aeb16c
            panPhase += step
        }

        // 0x1018b2eb8: Perspective(fovY = 1.0471976 rad = 60 deg, aspect, near = 10.0, far = 5000.0)
        projMatrix = makePerspective(fovY: 1.0471976, aspect: aspect, nearZ: 10.0, farZ: 5000.0) // 0x101b384d8, 0x101b384d4

        // 0x1018b2ecc..0x1018b2f68: View = Translate(panX, panY, panZ - distance) * RotateX(ax / 565.48669) * RotateY(ay / 565.48669)
        var v = makeTranslation(panOffset.x, panOffset.y, panOffset.z - distance)
        if angles.x != 0.0 {
            v = v * makeRotationX(angles.x / 565.48669) // 0x101b384dc (180 * pi)
        }
        if angles.y != 0.0 {
            v = v * makeRotationY(angles.y / 565.48669) // 0x101b384dc (180 * pi)
        }
        viewMatrix = v
        viewProjMatrix = projMatrix * viewMatrix

        // 0x1018b2f68..0x1018b3070: extract billboard Right (row 0) and Up (row 1) from view matrix
        cameraRight = SIMD3<Float>(viewMatrix.columns.0.x, viewMatrix.columns.1.x, viewMatrix.columns.2.x)
        cameraUp    = SIMD3<Float>(viewMatrix.columns.0.y, viewMatrix.columns.1.y, viewMatrix.columns.2.y)
    }

    private func makePerspective(fovY: Float, aspect: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let ys = 1.0 / tanf(fovY * 0.5)
        let xs = ys / max(1e-6, aspect) // 0x1018b2eb0
        let zs = farZ / (nearZ - farZ)
        return simd_float4x4(columns: (
            SIMD4(xs, 0,  0,  0),
            SIMD4(0,  ys, 0,  0),
            SIMD4(0,  0,  zs, -1),
            SIMD4(0,  0,  zs * nearZ, 0)
        ))
    }

    private func makeTranslation(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4(1, 0, 0, 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(0, 0, 1, 0),
            SIMD4(x, y, z, 1)
        ))
    }

    private func makeRotationX(_ rad: Float) -> simd_float4x4 {
        let c = cosf(rad), s = sinf(rad)
        return simd_float4x4(columns: (
            SIMD4(1, 0, 0, 0),
            SIMD4(0, c, s, 0),
            SIMD4(0, -s, c, 0),
            SIMD4(0, 0, 0, 1)
        ))
    }

    private func makeRotationY(_ rad: Float) -> simd_float4x4 {
        let c = cosf(rad), s = sinf(rad)
        return simd_float4x4(columns: (
            SIMD4(c, 0, -s, 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(s, 0, c, 0),
            SIMD4(0, 0, 0, 1)
        ))
    }
}
