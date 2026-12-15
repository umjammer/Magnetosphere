import Foundation
import simd

/// 1:1 port of Music.app's `Gravity` (stride 0xa0, vtable @ 0x10212ffc0)
/// and `GravityControl` (vtable @ 0x102130040).
/// Every offset, constant, and formula is transcribed verbatim from:
///   - Gravity ctor / add / remove: 0x10189e258 .. 0x10189e860
///   - GravityControl::Update:      0x10189d0e4 .. 0x10189d6e8
///   - Gravity::CalcPull:           0x10189f7e0 .. 0x10189f86c
///   - GravityControl::GetWorldRadius: 0x10189f954 (100.0f)
final class GravityControl {

    struct GravityOrb {
        var pos: SIMD3<Float>                // +0x10
        var vel: SIMD3<Float> = .zero        // +0x20
        var massScale: Float = 10.0          // +0x38 (0x101b00c20[0])
        var invMassScale: Float = 0.1        // +0x3c (0x101b00c20[1])
        var repelStrength: Float = 0.02      // +0x40 (0x101b00c20[2])
        var alpha: Float = 0.0               // +0x44 (0x101b00c20[3])
        var currentRadius: Float             // +0x48 (init: targetRadius * 0.1 @ 0x10189e5ec)
        var haloRadius: Float = 0.1          // +0x4c (0x10189e52c)
        var audioLevel: Float = 0.1          // +0x50 (0x10189e52c)
        var targetRadius: Float              // +0x54 (init: rand(25.0, 100.0) @ 0x10189e5e8)
        var initialTargetRadius: Float       // +0x58 (saved on death @ 0x10189e850)
        var deathDuration: Int32 = 0         // +0x5c
        var deathFrames: Int32 = 0           // +0x60
        var dead: Bool = false               // +0x64
        var dying: Bool = false              // +0x65
        var mass: Float = 0.2                // +0x70 (0x10189e578)
        var bandIndex: Int = 1               // +0x74 (1..4 @ 0x10189e580..0x10189e588)
        var force: SIMD3<Float> = .zero      // +0x80
        var isBlack: Bool = false            // +0x94
    }

    // [gravityCtrl + 0x08] desired orb count (initialized to 3 @ 0x10189b870)
    var desiredCount: Int = 3 // 0x10189b870
    // [gravityCtrl + 0x10] std::vector<Gravity>
    var orbs = [GravityOrb]()

    // Callback for emitting particles from luminous orbs in black-orb mode (0x10189d508..0x10189d528)
    var onEmitParticle: ((SIMD3<Float>, SIMD3<Float>, Float) -> Bool)?

    init(model: MagnetosphereModel) {
        for _ in 0..<desiredCount {
            adjustOrbCount(model: model)
        }
    }

    /// Exact `0x10189e258`: spawns 1 orb if living < desiredCount, or starts dying 1 orb if living > desiredCount.
    func adjustOrbCount(model: MagnetosphereModel) {
        // 0x10189e294..0x10189e2b4: clamp desiredCount to [0 .. 5000]
        if desiredCount < 0 { desiredCount = 0 }
        if desiredCount > 5000 { desiredCount = 5000 }

        // 0x10189e2c4..0x10189e324: count non-dying orbs and non-dying black orbs
        var livingCount = 0
        var blackCount = 0
        for orb in orbs where !orb.dying {
            livingCount += 1
            if orb.isBlack { blackCount += 1 }
        }
        let hasMultipleBlack = blackCount > 1

        if desiredCount > livingCount {
            // 0x10189e330..0x10189e44c: spawn near a random existing orb (or origin) + randVec3(-1, 1)
            var basePos = SIMD3<Float>(0, 0, 0)
            if !orbs.isEmpty {
                let idx = (orbs.count == 1) ? 0 : model.randInt(0, orbs.count - 1)
                basePos = orbs[idx].pos
            }
            let pos = basePos + model.randVec3()

            // 0x10189e450..0x10189e4e8: decide black-orb state
            let blackMode: Int
            if orbs.isEmpty {
                blackMode = 1 // 0x10189e4dc
            } else if orbs.contains(where: { !$0.isBlack }) {
                blackMode = 0 // 0x10189e4e4
            } else {
                blackMode = 2 // 0x10189e470
            }

            let randId = model.randInt(0, 1_000_000) // 0x10189e560..0x10189e564 (0xf4240)
            let bandIndex = (randId & 3) + 1         // 0x10189e580..0x10189e588 (1..4)

            // 0x10189e5b4..0x10189e5ec: targetRadius = rand(worldRadius * 0.25, worldRadius) = rand(25.0, 100.0)
            let targetRadius = model.randRange(model.worldRadius * 0.25, model.worldRadius) // 0x10189e5bc
            let currentRadius = targetRadius * 0.1 // 0x101a5ac8c (0.1)

            // 0x10189e5f0..0x10189e65c: isBlack
            let isBlack: Bool
            if blackMode == 2 {
                isBlack = false
            } else if blackMode == 1 {
                isBlack = true
            } else if model.currentMode.useBlackOrbs {
                isBlack = (randId & 1) != 0
            } else {
                isBlack = model.randInt(0, 1) != 0
            }

            let orb = GravityOrb(
                pos: pos,
                currentRadius: currentRadius,
                targetRadius: targetRadius,
                initialTargetRadius: targetRadius,
                bandIndex: bandIndex,
                isBlack: isBlack
            )
            orbs.append(orb)
        } else if desiredCount < livingCount {
            // 0x10189e47c..0x10189e4d8 & 0x10189e7d0..0x10189e860: fade out last eligible orb
            for i in stride(from: orbs.count - 1, through: 0, by: -1) {
                if orbs[i].dying { continue }
                if !orbs[i].isBlack || hasMultipleBlack {
                    let dur = Int32(61 + model.randInt(0, 28)) // 0x10189e840..0x10189e848 (0x3d + r % 29)
                    orbs[i].deathDuration = dur
                    orbs[i].deathFrames = dur
                    orbs[i].initialTargetRadius = orbs[i].targetRadius // 0x10189e850
                    orbs[i].dying = true // 0x10189e85c
                    break
                }
            }
        }
    }

    /// Exact `0x10189f1c4..0x10189f244`: when entering black-orb mode, clear `isBlack` on first non-dying orb.
    func ensureLuminousOrbForBlackMode() {
        for i in 0..<orbs.count {
            if !orbs[i].dying {
                orbs[i].isBlack = false // 0x10189f244
                break
            }
        }
    }

    /// Exact `0x10189d0e4 .. 0x10189d6e8`: GravityControl::Update(dt, model, frozen).
    func update(dt: Float, model: MagnetosphereModel, frozen: Bool = false) {
        guard !frozen else { return }

        // 0x10189d0e4: spawn/fade orbs toward desiredCount
        adjustOrbCount(model: model)

        // 0x10189d0ec..0x10189d220: erase dead orbs ([orb + 0x64] != 0)
        orbs.removeAll { $0.dead }
        if orbs.isEmpty { return }

        let negDt = -dt // 0x10189d230

        // 0x10189d260..0x10189d56c: per-orb audio, mass, radius, alpha, and black-mode emission
        for i in 0..<orbs.count {
            let bIdx = orbs[i].bandIndex
            let bandVal: Float = (bIdx >= 0 && bIdx <= 5) ? model.sounds.bands[bIdx].currentValue : 0.0 // 0x10189d268..0x10189d278

            // 0x10189d27c..0x10189d29c: audioLevel attack / decay
            let targetAudio = bandVal * 3.0 + 0.1 // 0x101a5ac8c (0.1)
            let decayedAudio = orbs[i].audioLevel + (orbs[i].audioLevel - 0.1) * negDt * 10.0 // 0x101a9f0fc (-0.1)
            orbs[i].audioLevel = (targetAudio > orbs[i].audioLevel) ? targetAudio : decayedAudio

            // 0x10189d2a0..0x10189d2d0: mass, massScale, invMassScale, repelStrength
            let ratio = orbs[i].targetRadius > 0.0001 ? (orbs[i].currentRadius / orbs[i].targetRadius) : 1.0
            let mass = ratio * (orbs[i].audioLevel * 0.25 + 10.0) // 0x10189d2a0..0x10189d2b8
            orbs[i].mass = mass
            let massScale = mass * 0.1 // 0x10189d2bc (0x101a5ac8c)
            let invMassScale = 1.0 / max(0.0001, massScale) // 0x10189d2c4
            orbs[i].massScale = massScale
            orbs[i].invMassScale = invMassScale
            orbs[i].repelStrength = mass * invMassScale // 0x10189d2cc

            // 0x10189d2d4..0x10189d344: alpha + dying + currentRadius lerp
            if orbs[i].dying {
                let prevFrames = orbs[i].deathFrames
                let nextFrames = prevFrames - 1
                orbs[i].deathFrames = nextFrames
                let a = orbs[i].deathDuration > 0 ? (Float(nextFrames) / Float(orbs[i].deathDuration)) : 0.0
                orbs[i].alpha = a
                if prevFrames < 2 { orbs[i].dead = true } // 0x10189d300..0x10189d310
                orbs[i].targetRadius = a * orbs[i].initialTargetRadius // 0x10189d314
            } else {
                orbs[i].alpha = orbs[i].alpha - (orbs[i].alpha - 1.0) * dt // 0x10189d320..0x10189d334
            }
            orbs[i].currentRadius = orbs[i].currentRadius + (orbs[i].currentRadius - orbs[i].targetRadius) * negDt * 10.0 // 0x10189d338..0x10189d344

            // 0x10189d348..0x10189d53c: emit particles from non-black orbs when mode.useBlackOrbs is active
            if model.currentMode.useBlackOrbs && !orbs[i].isBlack, let emit = onEmitParticle {
                for _ in 0..<10 { // [model + 0xf8] = 10 @ 0x101a8b2e0
                    let bin = model.randInt(0, 64) // 0x10189d398 (0x40)
                    let val = model.sounds.getSpectrumValue(bin) // 0x10189d3a8..0x10189d3bc
                    if val > 16.0 { // 0x10189d258 (fmov s15, #16.0)
                        let pPos = orbs[i].pos + model.randVec3() // 0x10189d3c8..0x10189d500
                        let half = val * 0.5 // 0x10189d434
                        let pVel = SIMD3<Float>(
                            model.randRange(-half, half),
                            model.randRange(-half, half),
                            model.randRange(-half, half)
                        )
                        let life = Float(model.randInt(0, 10)) // 0x10189d4c0 (0xa)
                        if !emit(pPos, pVel, life) { break }
                    }
                }
            }

            // 0x10189d550..0x10189d560: haloRadius = currentRadius + audioLevel * 0.1; force = 0
            orbs[i].haloRadius = orbs[i].currentRadius + orbs[i].audioLevel * 0.1 // 0x10189d558
            orbs[i].force = .zero
        }

        // 0x10189d578..0x10189d650: pairwise inverse-square repulsion (0x10189d5fc calls 0x1007977a8 = length_squared)
        let n = orbs.count
        for i in 0..<n {
            let coeff = orbs[i].repelStrength * 0.25 // 0x10189d5c0 (fmov s8, #0.25)
            for j in (i + 1)..<n {
                let diff = orbs[i].pos - orbs[j].pos // 0x10189d5f4
                let distSq = simd_length_squared(diff) // 0x10189d5fc (0x1007977a8 = length_squared)
                let f: SIMD3<Float>
                if distSq > 1.0 { // 0x10189d600 (fmov s9, #1.0)
                    f = diff * ((coeff * orbs[j].mass) / distSq) // 0x10189d608..0x10189d618
                } else {
                    f = diff // 0x10189d620
                }
                orbs[i].force += f // 0x10189d624
                orbs[j].force -= f // 0x10189d62c
            }
        }

        // 0x10189d65c..0x10189d6e8: origin spring (-0.5 * dt), accel * (10 * dt), clamp(50 * dt), pos += vel * (50 * dt)
        let springCoeff = dt * -0.5 // 0x10189d668
        let maxSpeed    = dt * 50.0 // 0x10189d678 (0x42480000)
        let accelScale  = dt * 10.0 // 0x10189d684

        for i in 0..<n {
            let spring = orbs[i].pos * springCoeff
            var v = orbs[i].vel + (spring + orbs[i].force) * accelScale // 0x10189d6ac..0x10189d6bc
            let len = simd_length(v)
            if len > maxSpeed && len > 0.0 {
                v *= (maxSpeed / len) // 0x10189d6c4 (0x100797920)
            }
            orbs[i].vel = v
            orbs[i].pos += v * maxSpeed // 0x10189d6cc..0x10189d6d8
        }
    }

    /// Exact `0x10189f7e0`: Gravity::CalcPull(charge, particlePos).
    /// `charge` is `-(audioVal * 0.066600002 + 0.5)` from `0x1018ab12c` (negative => attracts outside `currentRadius`,
    /// sign-flips to positive => repels inside `currentRadius`).
    static func calcPull(orb: GravityOrb, charge: Float, particlePos: SIMD3<Float>) -> SIMD3<Float> {
        let diff = particlePos - orb.pos // 0x10189f804
        let dist = simd_length(diff)     // 0x10189f80c (0x1007977c4)
        if dist == 0.0 { return diff }   // 0x10189f810
        var pull = (charge * orb.mass) / (dist * dist) / (orb.massScale + 9.9999997e-05) // 0x101a9cb40
        if orb.currentRadius > dist {    // 0x10189f844..0x10189f848
            pull = -pull
        }
        return diff * pull // 0x10189f850
    }

    /// Key 'r' / band 0 & 1 beat: randomize desired orb count in [1..7] (0x10189ce14..0x10189ce24).
    func randomizeCount(model: MagnetosphereModel) {
        desiredCount = model.randInt(1, 7) // 0x10189ce14..0x10189ce18
        adjustOrbCount(model: model)
    }
}
