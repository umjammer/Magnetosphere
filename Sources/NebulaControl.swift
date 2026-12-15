import Foundation
import simd

/// 1:1 port of Music.app's `NebulaControl` / `FBONebulaControl` (vtable @ 0x102130330).
/// Every constant and formula is transcribed verbatim from `02_nebula.asm`:
///   - Pool alloc (90 slots, stride 0x80): 0x1018a93d8 .. 0x1018a9468
///   - Update & spawn prob:                0x1018a9a40 .. 0x1018a9b24
///   - NebulaPositionAndLifeSpanFunctor:   0x1018aa548 .. 0x1018aaa10
///   - NebulaRenderLambda (Neb0/1/2):      0x1018aab84 .. 0x1018aad78
final class NebulaControl {

    static let slotCount = 90 // 0x1018a9418: malloc(0x2d00 = 90 * 128)

    struct NebulaCloud {
        var pos: SIMD3<Float> = .zero       // +0x00
        var color: SIMD3<Float> = .zero     // +0x10
        var lifeFrac: Float = 0.0           // +0x20 (1.0 - age / maxAge)
        var maxAlpha: Float = 0.0           // +0x24
        var sinAngle: Float = 0.0           // +0x30
        var cosAngle: Float = 1.0           // +0x40
        var dead: Bool = true               // +0x50
        var vel: SIMD3<Float> = .zero       // +0x60
        var growthRate: Float = 1.0         // +0x70
        var size: Float = 0.0               // +0x74
        var age: Int32 = 0                  // +0x78
        var maxAge: Int32 = 150             // +0x7c
    }

    struct NebulaQuad {
        var center: SIMD3<Float>
        var corner0: SIMD3<Float>
        var corner1: SIMD3<Float>
        var corner2: SIMD3<Float>
        var corner3: SIMD3<Float>
        var color: SIMD4<Float>
        var texIndex: Int // 0=Neb0, 1=Neb1, 2=Neb2
    }

    // [ctrl + 0x08] denseMode = true (0x1018a9410..0x1018a9414)
    var denseMode: Bool = true
    // [ctrl + 0x10] 90-slot pool
    var clouds: [NebulaCloud]
    // [ctrl + 0x20] aliveCount
    var aliveCount: Int = 0
    // [ctrl + 0x74] densityScale (initialized to 1.0 @ 0x1018aa4e0..0x1018aa4f8)
    var densityScale: Float = 1.0

    init() {
        clouds = [NebulaCloud](repeating: NebulaCloud(), count: Self.slotCount)
    }

    /// Exact `0x1018a9a40` + `0x1018aa548` + `0x1018aa6bc`: update all 90 slots and spawn from non-black orbs.
    func update(dt: Float, orbs: [GravityControl.GravityOrb], model: MagnetosphereModel, frozen: Bool = false) {
        guard !frozen else { return }

        // 0x1018a9a7c..0x1018a9ad8: spawnProb = (90.0 * densityScale) / (lifeFrames * orbCount)
        let lifeFrames: Float = denseMode ? 150.0 : 50.0 // 0x1018a9a94..0x1018a9aa4 (0x43160000 / 0x42480000)
        let orbCount = max(1, orbs.count)
        let spawnProb = Double((90.0 * densityScale) / (lifeFrames * Float(orbCount))) // 0x1018a9a80..0x1018a9ad8

        // 0x1018aa5b4..0x1018aa6a4: step all 90 slots and collect up to 8 free indices
        let step = dt * 10.0 * 1.5 // 0x1018aa5b4..0x1018aa5c4
        var freeStack = [Int]()
        freeStack.reserveCapacity(8)

        for i in 0..<Self.slotCount {
            if clouds[i].dead {
                if freeStack.count < 8 { // 0x1018aa5f0 (cmp x13, #0x7)
                    freeStack.append(i)
                }
            } else {
                // 0x1018aa5fc..0x1018aa614: size += growthRate * step (doubled if >= 50.0)
                let gStep = clouds[i].growthRate * step
                var newSize = clouds[i].size + gStep
                if newSize >= 50.0 { // 0x1018aa5cc (0x42480000)
                    newSize += gStep // 0x1018aa604..0x1018aa610
                }
                clouds[i].size = newSize

                // 0x1018aa618..0x1018aa628: pos += vel * step
                clouds[i].pos += clouds[i].vel * step

                // 0x1018aa62c..0x1018aa690: age += 1, lifeFrac = 1 - age / maxAge
                clouds[i].age += 1
                let frac = 1.0 - Float(clouds[i].age) / Float(max(1, clouds[i].maxAge))
                clouds[i].lifeFrac = frac
                if clouds[i].age >= clouds[i].maxAge {
                    clouds[i].dead = true
                    aliveCount = max(0, aliveCount - 1)
                    if freeStack.count < 8 {
                        freeStack.append(i)
                    }
                }
            }
        }

        // 0x1018aa6bc..0x1018aaa10: spawn per non-black orb
        for orb in orbs {
            if freeStack.isEmpty { break }
            if orb.isBlack { continue } // 0x1018aa714

            if Double(model.rand01()) >= spawnProb { continue } // 0x1018aa77c

            let idx = freeStack.removeLast()

            // 0x1018aa804..0x1018aa82c: maxAlpha = clamp(2.0 / aliveCount, 0.1, 1.0)
            let rawAlpha = aliveCount > 0 ? (2.0 / Float(aliveCount)) : 1.0
            let maxAlpha = max(0.1, min(1.0, rawAlpha)) // 0x101a5ac8c (0.1)

            // 0x1018aa838..0x1018aa8f4: growthRate and speed
            let audioNorm = orb.audioLevel / 200.0 // 0x1018aa838 (0x43480000)
            var growth: Float
            var speed: Float
            if model.randInt(0, 1) != 0 { // 0x1018aa874
                growth = model.randRange(1.25, audioNorm * 4.0 + 2.0) // 0x1018aa878..0x1018aa898
                speed = audioNorm + 0.001 // 0x101aeb054
            } else {
                growth = model.randRange(1.0, 1.5) // 0x1018aa8b4..0x1018aa8c4
                speed = audioNorm + 0.00050000002 // 0x101b378c0
            }
            if denseMode { // 0x1018aa8d4..0x1018aa8ec
                growth *= 3.0
                speed *= 2.0
            }

            // 0x1018aa8f8..0x1018aa984: vel = normalize(randVec3(-1, 1)) * speed
            let dir = model.randVec3()
            let len = simd_length(dir)
            let vel = (len > 1e-6 ? (dir / len) : SIMD3<Float>(1, 0, 0)) * speed

            // 0x1018aa9a4..0x1018aa9d4: random rotation angle in [0 .. 2*pi]
            let angle = model.randRange(0.0, 6.2831855) // 0x101aeb00c

            // 0x1018aa9d8..0x1018aaa0c: fill slot
            var c = NebulaCloud()
            c.pos = orb.pos
            c.color = model.getFullPaletteColor() // 0x1018aa9e0 (vtable +0x68 = 0x10189ec50)
            c.lifeFrac = 0.0
            c.maxAlpha = maxAlpha
            c.sinAngle = sinf(angle)
            c.cosAngle = cosf(angle)
            c.dead = false
            c.vel = vel
            c.growthRate = growth
            c.size = orb.currentRadius // 0x1018aa9a0
            c.age = 0
            c.maxAge = denseMode ? 150 : 50 // 0x1018aa988..0x1018aa99c
            clouds[idx] = c
            aliveCount += 1
        }
    }

    /// Exact `0x1018aab84..0x1018aad78` (`NebulaRenderLambda`): build camera-facing rotated quads
    /// grouped by texture index `i % 3` (`Neb0`, `Neb1`, `Neb2`).
    func buildQuads(cameraRight: SIMD3<Float>, cameraUp: SIMD3<Float>) -> [NebulaQuad] {
        var quads = [NebulaQuad]()
        quads.reserveCapacity(aliveCount)
        let alphaBoost: Float = denseMode ? 1.5 : 1.0 // 0x1018aabe4, 0x1018aac94..0x1018aac9c

        for i in 0..<Self.slotCount {
            let c = clouds[i]
            if c.dead { continue }

            // 0x1018aac68..0x1018aac84: rotate cameraRight & cameraUp by (sinAngle, cosAngle)
            let u = cameraRight * c.cosAngle - cameraUp * c.sinAngle
            let v = cameraUp * c.cosAngle + cameraRight * c.sinAngle

            // 0x1018aac88..0x1018aaca4: alpha = min(1.0, lifeFrac * maxAlpha * (denseMode ? 1.5 : 1.0))
            let alpha = min(1.0, c.lifeFrac * c.maxAlpha * alphaBoost)

            // 0x1018aacbc..0x1018aad38: 4 quad corners at pos ± (u ± v) * size
            let diagA = (u + v) * c.size
            let diagB = (v - u) * c.size
            let p0 = c.pos - diagA
            let p1 = c.pos + diagB
            let p2 = c.pos + diagA
            let p3 = c.pos - diagB

            quads.append(NebulaQuad(
                center: c.pos,
                corner0: p0,
                corner1: p1,
                corner2: p2,
                corner3: p3,
                color: SIMD4<Float>(c.color.x, c.color.y, c.color.z, alpha),
                texIndex: i % 3 // 0x1018aac40..0x1018aac4c
            ))
        }
        return quads
    }

    /// Exact `0x1018aa308`: toggle denseMode.
    func toggleDenseMode() {
        denseMode.toggle()
    }
}
