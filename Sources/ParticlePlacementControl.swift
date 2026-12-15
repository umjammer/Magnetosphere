import Foundation
import simd

/// 1:1 reverse-engineered port of Music.app's `ParticlePlacementControl`
/// (Music arm64e: 0x1018aadc8..0x1018b27a4).
///
/// Pool capacity: 512 particles (8 x 64-bit bitmasks @ 0x1018acf34),
/// each with a 36-point trail ring (0x24 = 36 points @ 0x1018acc90),
/// 3D Perlin noise curl field (0x1018aadc8 / 0x1018ab888),
/// gravity pull via PullOfGravitiesOnParticleFunctor (0x1018aaeec),
/// inter-particle repulsion (0x1018abb78),
/// tangential swirl (flag[11] @ 0x1018aba6c),
/// surface-splat clamp (flag[12] @ 0x1018aca68),
/// textured/untextured ribbons (0x1018af428 / 0x1018b0738),
/// Orb2 point sprites (0x1018b2158),
/// connective flares (0x1018b1d24),
/// and RingAndEllipse flat-shade pass (0x1018ab1f8).
final class ParticlePlacementControl {

    // 8 x 64-bit active bitmask = 512 slots (0x1018acf34)
    static let maxParticles: Int = 512
    // Trail history capacity: 36 positions (0x24 @ 0x1018acc90)
    static let maxTrailPoints: Int = 36
    // Max connective flares: 4 x 64 = 256 (0x1018b1d6c)
    static let maxFlares: Int = 256

    struct Particle {
        var alive: Bool = false
        var pos = SIMD3<Float>.zero                 // +0x970
        var vel = SIMD3<Float>.zero                 // +0x980
        var color = SIMD3<Float>(repeating: 1)      // +0x990
        var targetColor = SIMD3<Float>(repeating: 1)// +0x9a0 (separate target)
        var colorSpeed: Float = 0.02                // 0x1018ae844: rand(0.01, 0.05)
        var baseSpeed: Float = 7.0                  // 0x1018ae85c: rand(6.0, 8.0)
        var audioVal: Float = 0.0                   // +0x1c
        var ringSize: Float = 3.0                   // +0xa20 (0x1018ab104)
        var freqBin: Int = 0                        // idx & 63 (0x1018ae7ec)
        var charge: Float = -0.5                    // +0x9a0 (0x1018ab12c: -(audio * 0.0666 + 0.5))
        var pullScale: Float = 2.0                  // +0x9a8 (0x1018ab13c: 1.0 / abs(s3))
        var repelSign: Float = -1.0                 // +0x9ac (0x1018ab144: -(s3 * pullScale))
        var closestOrbIndex: Int = -1               // +0x9b0 (0x1018aafc0)
        var splatted: Bool = false                  // +0xa2c (0x1018acb50)
        var splatRadius: Float = 50.0               // +0xa24 (0x1018acb54)
        var life: Float = 0.0                       // +0x9a4
        var hasLifespan: Bool = false               // +0x9b8 (1 when black-orb emitted)
        var gravForce = SIMD3<Float>.zero           // +0x9c0
        var repelForce = SIMD3<Float>.zero          // +0x980
        var noiseForce = SIMD3<Float>.zero          // +0x9d0
        var swirlForce = SIMD3<Float>.zero          // +0x9e0
        var maxTrailLength: Int = 24                // 0x1018ae814: randInt(20, 35)
        var trailCount: Int = 0                     // +0x18
        var trailPos: [SIMD3<Float>] = [SIMD3<Float>](repeating: .zero, count: ParticlePlacementControl.maxTrailPoints)
        var trailWidth: [Float] = [Float](repeating: 0, count: ParticlePlacementControl.maxTrailPoints)
        var trailAudio: [Float] = [Float](repeating: 0, count: ParticlePlacementControl.maxTrailPoints)
    }

    struct Flare {
        var alive: Bool = false
        var indexA: Int = 0
        var indexB: Int = 0
        var ageFrac: Float = 0.0                    // +0x70 (0 -> 1)
    }

    // RingAndEllipse instance record (0x1018ab2cc, 48 bytes)
    struct RingInstance {
        var pos: SIMD3<Float>
        var color: SIMD3<Float>
        var ringScale: Float                        // ringSize * 0.015 (0x1018ab294)
        var audioVal: Float
    }

    var particles: [Particle]
    var flares: [Flare]
    private(set) var aliveCount: Int = 0
    var targetParticleCount: Int = 512              // [this+0x8118] (0x1018ad8ec)

    // Substep scale = 10 (0x1018acf58 / 0x1018ad920)
    private let substepScale: Float = 10.0

    // Mode-dependent multipliers (0x10189ca94..0x10189cb40):
    // normal: (1.0, 1.0, 1.0), black-orb mode (flag[15]): (1.5, 1.25, 3.3)
    var speedMult: Float = 1.0
    var gravMult: Float = 1.0
    var repelMult: Float = 1.0

    // Animated Perlin noise Z coordinate ([this + 0xac] @ 0x1018ab6bc)
    private var noiseTime: Float = 0.0

    // Perlin noise permutation & gradient tables (0x1018aadc8)
    private var perm = [Int](repeating: 0, count: 512)
    private var grad = [SIMD3<Float>](repeating: .zero, count: 512)

    // Precomputed ribbon taper profile (0x1018ae930: sinf(powf(t, 4.0) * 3.1415901) * 5.0)
    private var taperProfile = [Float](repeating: 0, count: ParticlePlacementControl.maxTrailPoints)

    init(model: MagnetosphereModel) {
        self.particles = [Particle](repeating: Particle(), count: Self.maxParticles)
        self.flares = [Flare](repeating: Flare(), count: Self.maxFlares)

        // Precompute taper curve (0x1018ae930..0x1018ae970)
        for k in 0..<Self.maxTrailPoints {
            let t = 1.0 - Float(k) / Float(Self.maxTrailPoints - 1)
            taperProfile[k] = sinf(powf(t, 4.0) * 3.1415901) * 5.0
        }

        // Initialize 3D Perlin noise table (0x1018aadc8)
        for i in 0..<256 {
            perm[i] = i
            var g = SIMD3<Float>(
                model.randRange(-1.0, 1.0),
                model.randRange(-1.0, 1.0),
                model.randRange(-1.0, 1.0)
            )
            let len = simd_length(g)
            if len > 0.0 { g /= len } // 0x1018aadc8
            grad[i] = g
        }
        for i in stride(from: 255, through: 1, by: -1) {
            let j = model.randInt(0, i)
            perm.swapAt(i, j)
        }
        for i in 0..<256 {
            perm[i + 256] = perm[i]
            grad[i + 256] = grad[i]
        }

        // Populate initial particles (0x1018ad8ec)
        for i in 0..<Self.maxParticles {
            spawnParticle(at: i, pos: SIMD3<Float>(
                model.randRange(-100.0, 100.0),
                model.randRange(-100.0, 100.0),
                model.randRange(-100.0, 100.0)
            ), vel: .zero, hasLifespan: false, model: model)
        }
    }

    // MARK: - Spawn & Palette Sync (0x1018ae794 / 0x1018ad054)

    /// Literal port of ParticlePlacementControl::SpawnParticle (0x1018ae794).
    private func spawnParticle(at idx: Int, pos: SIMD3<Float>, vel: SIMD3<Float>,
                               hasLifespan: Bool, model: MagnetosphereModel) {
        var p = Particle()
        p.alive = true
        p.pos = pos
        p.vel = vel
        // 0x1018ae7ec: bin = idx & 63
        p.freqBin = idx & 63
        // 0x1018ae814: maxTrailLength = randInt(20, 35)
        p.maxTrailLength = model.randInt(20, 35)
        // 0x1018ae844: colorSpeed = rand(0.01, 0.05)
        p.colorSpeed = model.randRange(0.01, 0.05)
        // 0x1018ae85c: baseSpeed = rand(6.0, 8.0)
        p.baseSpeed = model.randRange(6.0, 8.0)
        // 0x1018ae870: initial color from bright palette region
        let col = model.getBrightPaletteColor()
        p.color = col
        p.targetColor = col
        p.hasLifespan = hasLifespan
        if hasLifespan {
            // 0x10189d478: lifespan = rand(20.0, 40.0) when emitted from luminous orb
            p.life = model.randRange(20.0, 40.0)
        } else {
            p.life = 100.0
        }
        p.trailCount = 1
        p.trailPos[0] = pos
        p.trailWidth[0] = taperProfile[0]
        p.trailAudio[0] = 0.0
        if !particles[idx].alive {
            aliveCount += 1
        }
        particles[idx] = p
    }

    /// Literal port of luminous-orb particle emission in black-orb mode (0x10189d348..0x10189d53c).
    func emit(from orbPos: SIMD3<Float>, vel: SIMD3<Float>, model: MagnetosphereModel) {
        // Find first free slot, else overwrite a random slot
        var slot = -1
        for i in 0..<Self.maxParticles {
            if !particles[i].alive {
                slot = i
                break
            }
        }
        if slot < 0 {
            slot = model.randInt(0, Self.maxParticles - 1)
        }
        spawnParticle(at: slot, pos: orbPos, vel: vel, hasLifespan: true, model: model)
    }

    /// Literal port of ParticlePlacementControl::OnPaletteChanged (0x1018ad054).
    func onPaletteChanged(model: MagnetosphereModel) {
        for i in 0..<Self.maxParticles where particles[i].alive {
            particles[i].targetColor = model.getBrightPaletteColor()
        }
    }

    // MARK: - 3D Perlin Noise (0x1018aadc8 / 0x1018ab888)

    private func fade(_ t: Float) -> Float {
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    private func noise3D(_ p: SIMD3<Float>) -> Float {
        let xi = Int(floorf(p.x)) & 255
        let yi = Int(floorf(p.y)) & 255
        let zi = Int(floorf(p.z)) & 255
        let xf = p.x - floorf(p.x)
        let yf = p.y - floorf(p.y)
        let zf = p.z - floorf(p.z)
        let u = fade(xf), v = fade(yf), w = fade(zf)

        let a  = perm[xi] + yi
        let aa = perm[a] + zi
        let ab = perm[a + 1] + zi
        let b  = perm[xi + 1] + yi
        let ba = perm[b] + zi
        let bb = perm[b + 1] + zi

        func gdot(_ hash: Int, _ x: Float, _ y: Float, _ z: Float) -> Float {
            let g = grad[hash & 255]
            return g.x * x + g.y * y + g.z * z
        }

        let x00 = gdot(perm[aa], xf, yf, zf)
        let x10 = gdot(perm[ba], xf - 1.0, yf, zf)
        let x01 = gdot(perm[ab], xf, yf - 1.0, zf)
        let x11 = gdot(perm[bb], xf - 1.0, yf - 1.0, zf)
        let y0 = x00 + u * (x10 - x00)
        let y1 = x01 + u * (x11 - x01)
        let z0 = y0 + v * (y1 - y0)

        let x00b = gdot(perm[aa + 1], xf, yf, zf - 1.0)
        let x10b = gdot(perm[ba + 1], xf - 1.0, yf, zf - 1.0)
        let x01b = gdot(perm[ab + 1], xf, yf - 1.0, zf - 1.0)
        let x11b = gdot(perm[bb + 1], xf - 1.0, yf - 1.0, zf - 1.0)
        let y0b = x00b + u * (x10b - x00b)
        let y1b = x01b + u * (x11b - x01b)
        let z1 = y0b + v * (y1b - y0b)

        return z0 + w * (z1 - z0)
    }

    // MARK: - Per-Frame Update (0x1018ad890)

    /// Literal port of ParticlePlacementControl::UpdateAndRender simulation passes:
    ///   - Spawn up to targetParticleCount when not in black-orb mode (0x1018ad8ec)
    ///   - Per-particle audio/color/ringSize update (0x1018ab040)
    ///   - Gravity pull + Perlin noise + Swirl (0x1018ab558)
    ///   - Inter-particle repulsion (0x1018abb78)
    ///   - Velocity & position integration + trail recording + surface splat (0x1018ac9b0)
    func update(dt: Float, gravityControl: GravityControl, model: MagnetosphereModel) {
        let mode = model.currentMode

        // 0x10189ca94..0x10189cb40: mode-dependent particle multipliers
        if mode.useBlackOrbs {
            speedMult = 1.5
            gravMult = 1.25
            repelMult = 3.3
        } else {
            speedMult = 1.0
            gravMult = 1.0
            repelMult = 1.0
        }

        // 0x1018ad8ec: refill pool when not in black-orb emitter mode (worldRadius = 100.0 @ 0x10189f954)
        if !mode.useBlackOrbs && aliveCount < targetParticleCount {
            let wr = model.worldRadius
            for i in 0..<Self.maxParticles where !particles[i].alive {
                let spawnPos = SIMD3<Float>(
                    model.randRange(-wr, wr),
                    model.randRange(-wr, wr),
                    model.randRange(-wr, wr)
                )
                spawnParticle(at: i, pos: spawnPos, vel: .zero, hasLifespan: false, model: model)
                if aliveCount >= targetParticleCount { break }
            }
        }

        if aliveCount < 1 { return }

        // 0x1018ad920..0x1018ad934: dt_scaled = dt * substepScale (10.0) * 0.1 (0x101a5ac8c)
        let dtScaled = dt * substepScale * 0.1
        let step20 = dtScaled * 20.0  // 0x1018ac9d8
        noiseTime += dtScaled * 10.0  // 0x1018ab6bc

        let gravities = gravityControl.orbs
        let useSwirl = mode.flags[11] != 0        // 0x10189f52c
        let useSplat = mode.flags[12] != 0        // 0x10189f614
        let useRingSize = mode.flags[7] != 0      // 0x10189f5d4
        let useTrails = mode.flags[1] != 0        // 0x10189f5e8
        let useRadialPush = mode.flags[13] != 0 && mode.flags[14] == 0  // 0x10189f584 / 0x10189f570

        // Pass 1: Audio/Charge/Color/RingSize (0x1018ab040) + Gravity/Noise/Swirl forces (0x1018ab558)
        for i in 0..<Self.maxParticles {
            guard particles[i].alive else { continue }

            // Expire black-orb-emitted particles (0x1018adb70..0x1018adbb8)
            if particles[i].hasLifespan {
                particles[i].life -= dtScaled * 10.0
                if particles[i].life <= 0.0 {
                    particles[i].alive = false
                    aliveCount = max(0, aliveCount - 1)
                    continue
                }
            }

            // 0x1018ab068..0x1018ab084: smooth color lerp toward targetColor
            let cStep = min(1.0, particles[i].colorSpeed * dtScaled)
            particles[i].color -= (particles[i].color - particles[i].targetColor) * cStep

            // 0x1018ab088..0x1018ab0d0: audio bin lookup (bin 0..63 directly)
            let rawSpec = model.sounds.getSpectrumValue(particles[i].freqBin)
            particles[i].audioVal = rawSpec

            // 0x1018ab118..0x1018ab148: charge, pullScale, repelSign from audioVal
            // s3 = audioVal * 0.066600002 + 0.5 (0x101b37a3c)
            // charge = -s3 (fnmadd @ 0x1018ab12c) => negative attracts outside orb, repels inside orb
            let s3 = rawSpec * 0.066600002 + 0.5 // 0x101b37a3c
            particles[i].charge = -s3            // 0x1018ab12c
            let invAbsS3 = 1.0 / abs(s3)         // 0x1018ab13c
            particles[i].pullScale = invAbsS3    // 0x1018ab140
            particles[i].repelSign = -(s3 * invAbsS3) // 0x1018ab144

            // 0x1018ab16c..0x1018ab198: ringSize = audioVal * 4.0 + 3.0 when flag[7], else decay
            if useRingSize {
                particles[i].ringSize = rawSpec * 4.0 + 3.0
            } else {
                particles[i].ringSize += particles[i].ringSize * -0.1 * dtScaled // 0x101a9f0fc
            }

            // 0x1018aaeec..0x1018ab684: PullOfGravitiesOnParticleFunctor
            var pullSum = SIMD3<Float>.zero
            var bestScore = Float.greatestFiniteMagnitude // 0x1018ab600 (0x7f7fffff)
            var closestIdx = -1
            let pos = particles[i].pos
            let charge = particles[i].charge
            let pScale = particles[i].pullScale
            for gIdx in 0..<gravities.count {
                let g = gravities[gIdx]
                // 0x1018aaf10..0x1018aaf38: in black-orb mode, only black orbs pull particles
                if mode.useBlackOrbs && !g.isBlack { continue }
                let pull = GravityControl.calcPull(orb: g, charge: charge, particlePos: pos)
                pullSum += pull + pull * pScale // 0x1018aafd0..0x1018aafd8
                // 0x1018aaf84..0x1018aafc0: closest orb by (dist - 0.5 * currentRadius)
                let dist = simd_length(g.pos - pos)
                let score = dist - 0.5 * g.currentRadius // 0x1018aafac
                if score < bestScore {
                    bestScore = score
                    closestIdx = gIdx
                }
            }
            particles[i].closestOrbIndex = closestIdx
            let pullLen = simd_length(pullSum)
            if closestIdx >= 0 && pullLen > 0.0 {
                // 0x1018ab660..0x1018ab668: normalize(pullSum) * 2.0
                particles[i].gravForce = (pullSum / pullLen) * 2.0
            } else {
                particles[i].gravForce = .zero
            }

            // 0x1018ab69c..0x1018aba68: 3D Perlin noise curl force when model.slowMo (vtable +0x10)
            // scale = 0.0099999998 (0x101aeb104 / 0x3c23d70a), animated by noiseTime * 0.0099999998
            if model.slowMo {
                let sc: Float = 0.0099999998 // 0x101aeb104
                let nz = noiseTime * sc
                let a0 = noise3D(SIMD3<Float>(pos.x * sc, pos.y * sc, nz)) * 6.2831855 // 0x101aeb00c
                let a1 = noise3D(SIMD3<Float>(pos.x * sc, pos.z * sc, nz)) * 6.2831855 // 0x101aeb00c
                particles[i].noiseForce = SIMD3<Float>(cosf(a0), -sinf(a1), sinf(a0)) * 0.5 // 0x1018aba60
            } else {
                particles[i].noiseForce = .zero
            }

            // 0x1018aba6c..0x1018abb30: tangential swirl force around closestOrb when flag[11]
            if useSwirl && closestIdx >= 0 {
                let wr = model.worldRadius // 0x10189f954 (100.0)
                let s = sinf(((pos.y + wr) / (wr + wr)) * 15.3) // 0x101b37a40
                let swirlMag = -(s * s) // 0x1018abafc
                let rel = pos - gravities[closestIdx].pos
                let theta = atan2f(rel.z, rel.x) + 1.5707951 // 0x101b37a44
                particles[i].swirlForce = SIMD3<Float>(cosf(theta), 0.0, swirlMag * sinf(theta)) // 0x1018abb20..0x1018abb30
            } else {
                particles[i].swirlForce = .zero
            }
            particles[i].repelForce = .zero
        }

        // Pass 2: Inter-particle inverse-square repulsion (0x1018abb78..0x1018ac0e0)
        // baseCoeff = (useSplat ? 3.0 : 0.5) * model.timeScale (0x1018abc78..0x1018abc9c, vtable +0x120)
        let baseRepel: Float = (useSplat ? 3.0 : 0.5) * model.timeScale
        for i in 0..<Self.maxParticles {
            guard particles[i].alive else { continue }
            let pi = particles[i].pos
            let s5 = baseRepel * particles[i].repelSign // 0x1018abd38 (-baseRepel)
            let orbI = particles[i].closestOrbIndex
            var j = i + 1
            while j < Self.maxParticles {
                if particles[j].alive {
                    let diff = pi - particles[j].pos
                    let distSq = simd_length_squared(diff)
                    var f: SIMD3<Float>
                    if distSq > 1.0 { // 0x1018abfd8
                        // 0x1018abfdc..0x1018ac008: diff * (charge_j * s5 / distSq)
                        let mag = (particles[j].charge * s5) / distSq
                        f = diff * mag
                    } else {
                        f = diff // 0x1018abffc
                    }
                    // 0x1018ac018..0x1018ac058: double repulsion when sharing same closestOrb
                    if orbI >= 0 && orbI == particles[j].closestOrbIndex {
                        f *= 2.0 // 0x101b37a80
                    }
                    particles[i].repelForce += f
                    particles[j].repelForce -= f
                }
                j += 1
            }
        }

        // Pass 3: Integration, surface-splat, and trail recording (0x1018ac9b0)
        for i in 0..<Self.maxParticles {
            guard particles[i].alive else { continue }

            // 0x1018aca08..0x1018aca44:
            // vel += (swirl + noise) * step20 + gravForce * gravMult + repelForce * (step20 * repelMult)
            var vel = particles[i].vel
            vel += (particles[i].swirlForce + particles[i].noiseForce) * step20
            vel += particles[i].gravForce * gravMult
            vel += particles[i].repelForce * (step20 * repelMult)

            // 0x1018aca48..0x1018aca60: clampMagnitude(vel, speedMult * dtScaled * baseSpeed * 30.0)
            let maxSpeed = speedMult * dtScaled * particles[i].baseSpeed * 30.0
            let vLen = simd_length(vel)
            if vLen > maxSpeed && vLen > 0.0 {
                vel *= maxSpeed / vLen
            }

            // 0x1018aca68..0x1018aca84: extra gravForce push when useSplat && !splatted
            if useSplat && !particles[i].splatted {
                vel += particles[i].gravForce * step20
            }

            // 0x1018acac4..0x1018acacc: pos += vel * step20
            var pos = particles[i].pos + vel * step20

            // 0x1018acadc..0x1018acb90: surface-splat onto closestOrb sphere when flag[12]
            let cIdx = particles[i].closestOrbIndex
            if useSplat && cIdx >= 0 && cIdx < gravities.count {
                let orb = gravities[cIdx]
                let toP = pos - orb.pos
                let dist = simd_length(toP)
                if dist > orb.currentRadius * 1.25 { // 0x1018acb14
                    pos += toP * -0.050000001 // 0x1018acb28 (0xbd4ccccd)
                    particles[i].splatted = false
                } else {
                    particles[i].splatted = true
                    particles[i].splatRadius += (particles[i].splatRadius - orb.currentRadius) * -0.050000001 * dtScaled // 0x101aeb268
                    if dist >= 0.0099999998 { // 0x101aeb104
                        pos = orb.pos + toP * (particles[i].splatRadius / dist)
                    }
                }
            }

            // 0x10189f584: radial-outward trail push (8.0 / dist) when flag[13] && !flag[14]
            if useRadialPush {
                let d = simd_length(pos)
                if d > 0.0001 {
                    pos += (pos / d) * (8.0 / d) * dtScaled
                }
            }

            particles[i].vel = vel
            particles[i].pos = pos

            // 0x1018acc90: shift trail ring and insert newest position
            if useTrails || mode.flags[14] != 0 || mode.flags[2] != 0 {
                let cap = min(particles[i].maxTrailLength, Self.maxTrailPoints)
                let newCount = min(particles[i].trailCount + 1, cap)
                if newCount > 1 {
                    for k in stride(from: newCount - 1, through: 1, by: -1) {
                        particles[i].trailPos[k] = particles[i].trailPos[k - 1]
                        particles[i].trailAudio[k] = particles[i].trailAudio[k - 1]
                    }
                }
                particles[i].trailPos[0] = pos
                particles[i].trailAudio[0] = particles[i].audioVal
                particles[i].trailCount = newCount
            } else {
                particles[i].trailPos[0] = pos
                particles[i].trailCount = 1
            }
        }

        // Pass 4: Connective flares update (0x1018b1d24 / 0x1018acd74)
        if mode.flags[8] != 0 {
            for fIdx in 0..<Self.maxFlares {
                if flares[fIdx].alive {
                    flares[fIdx].ageFrac += dtScaled * 0.5
                    if flares[fIdx].ageFrac >= 1.0 ||
                       !particles[flares[fIdx].indexA].alive ||
                       !particles[flares[fIdx].indexB].alive {
                        flares[fIdx].alive = false
                    }
                }
            }
            // Spawn flares between nearby particles (threshold 20.0 @ 0x1018abcec)
            for _ in 0..<4 {
                guard let freeIdx = flares.firstIndex(where: { !$0.alive }) else { break }
                let a = model.randInt(0, Self.maxParticles - 1)
                let b = model.randInt(0, Self.maxParticles - 1)
                if a != b && particles[a].alive && particles[b].alive {
                    let d = simd_distance(particles[a].pos, particles[b].pos)
                    if d < 20.0 { // 0x1018abcec
                        flares[freeIdx] = Flare(alive: true, indexA: a, indexB: b, ageFrac: 0.0)
                    }
                }
            }
        }
    }

    // MARK: - GPU Geometry Builders

    /// Literal port of point sprite builder (0x1018b2158..0x1018b22e0):
    /// Output stride: 8 floats (pos.xyz, color.rgb, 1.0, pointSize).
    /// minSpriteSize = 40.0 (0x10189f5fc), maxSpriteSize = 500.0 (0x10189f608),
    /// spriteSizeScale = (500.0 - 40.0) * 0.00390625 (0x1018ada24).
    func buildSpriteVertices(into dst: inout [Float]) -> Int {
        dst.removeAll(keepingCapacity: true)
        let minSize: Float = 40.0                            // 0x10189f5fc
        let maxSize: Float = 500.0                           // 0x10189f608
        let sizeScale: Float = (maxSize - minSize) * 0.00390625  // 0x1018ada24
        var count = 0
        for i in 0..<Self.maxParticles where particles[i].alive {
            let p = particles[i]
            let ptSize = p.audioVal * sizeScale + minSize    // 0x1018b22d8
            dst.append(contentsOf: [
                p.pos.x, p.pos.y, p.pos.z,
                p.color.x, p.color.y, p.color.z, 1.0,        // 0x1018b22bc: alpha = 1.0
                ptSize
            ])
            count += 1
        }
        return count
    }

    /// Literal port of textured/untextured ribbon builder (0x1018af428 / 0x1018b0738):
    /// Output stride: 9 floats (pos.xyz, color.rgba, uv.xy) for standardVertexColTex.
    /// alphaScale = 0.05 (faded if life < 10), UV v = frac * 0.75 (0x1018af490).
    func buildRibbonVertices(camFwd: SIMD3<Float>, into dst: inout [Float]) -> Int {
        dst.removeAll(keepingCapacity: true)
        var vertCount = 0
        for i in 0..<Self.maxParticles where particles[i].alive {
            let p = particles[i]
            let n = p.trailCount
            if n < 2 { continue }

            // 0x1018af474: alphaScale = 0.05 (faded linearly if hasLifespan && life < 10.0)
            var alphaScale: Float = 0.05
            if p.hasLifespan && p.life < 10.0 {
                alphaScale *= max(0.0, p.life * 0.1)
            }

            let invN = 1.0 / Float(n - 1)
            for k in 0..<(n - 1) {
                let p0 = p.trailPos[k]
                let p1 = p.trailPos[k + 1]
                let seg = p1 - p0
                let segLen = simd_length(seg)
                if segLen <= 0.0 { continue }
                let dir = seg / segLen
                var side = simd_cross(dir, camFwd)
                let sideLen = simd_length(side)
                if sideLen <= 0.0 { continue }
                side /= sideLen

                let frac0 = Float(k) * invN
                let frac1 = Float(k + 1) * invN
                // 0x1018af490: UV v = frac * 0.75
                let v0 = frac0 * 0.75
                let v1 = frac1 * 0.75

                let w0 = taperProfile[min(k, Self.maxTrailPoints - 1)]
                let w1 = taperProfile[min(k + 1, Self.maxTrailPoints - 1)]

                // 0x1018af480: alpha = clamp(audio * alphaScale, 0.0, 1.0)
                let a0 = min(1.0, max(0.0, p.trailAudio[k] * alphaScale * (1.0 - frac0)))
                let a1 = min(1.0, max(0.0, p.trailAudio[k + 1] * alphaScale * (1.0 - frac1)))

                // 0x1018af5c0: shade = abs(normal.z) * 0.5 - 0.25
                let normal = simd_cross(dir, side)
                let shade = abs(normal.z) * 0.5 - 0.25
                let c0 = simd_clamp(p.color + SIMD3<Float>(repeating: shade * 0.25), .zero, SIMD3<Float>(repeating: 1.0))

                let q0 = p0 - side * w0
                let q1 = p0 + side * w0
                let q2 = p1 + side * w1
                let q3 = p1 - side * w1

                dst.append(contentsOf: [
                    q0.x, q0.y, q0.z, c0.x, c0.y, c0.z, a0, 0.0, v0,
                    q1.x, q1.y, q1.z, c0.x, c0.y, c0.z, a0, 1.0, v0,
                    q2.x, q2.y, q2.z, c0.x, c0.y, c0.z, a1, 1.0, v1,
                    q0.x, q0.y, q0.z, c0.x, c0.y, c0.z, a0, 0.0, v0,
                    q2.x, q2.y, q2.z, c0.x, c0.y, c0.z, a1, 1.0, v1,
                    q3.x, q3.y, q3.z, c0.x, c0.y, c0.z, a1, 0.0, v1,
                ])
                vertCount += 6
            }
        }
        return vertCount
    }

    /// Literal port of connective flare quads (0x1018b1d24..0x1018b1f98):
    /// alpha = (1.0 - ageFrac)^2 * 0.94999999 (0x101a5ac88).
    func buildFlareVertices(camFwd: SIMD3<Float>, into dst: inout [Float]) -> Int {
        dst.removeAll(keepingCapacity: true)
        var vertCount = 0
        for f in flares where f.alive {
            let pA = particles[f.indexA]
            let pB = particles[f.indexB]
            let diff = pB.pos - pA.pos
            let len = simd_length(diff)
            if len <= 0.0 { continue }
            var side = simd_cross(diff / len, camFwd)
            let sLen = simd_length(side)
            if sLen <= 0.0 { continue }
            side = (side / sLen) * 1.0 // 0x1018b1d84

            // 0x1018b1e74..0x1018b1e7c: (1.0 - ageFrac)^2 * 0.94999999
            let rem = 1.0 - f.ageFrac
            let alpha = rem * rem * 0.94999999

            let c0 = pA.pos - side
            let c1 = pB.pos - side
            let c2 = pB.pos + side
            let c3 = pA.pos + side

            dst.append(contentsOf: [
                c0.x, c0.y, c0.z, pA.color.x, pA.color.y, pA.color.z, alpha, 0.0, 0.0,
                c1.x, c1.y, c1.z, pB.color.x, pB.color.y, pB.color.z, alpha, 1.0, 0.0,
                c2.x, c2.y, c2.z, pB.color.x, pB.color.y, pB.color.z, alpha, 1.0, 1.0,
                c0.x, c0.y, c0.z, pA.color.x, pA.color.y, pA.color.z, alpha, 0.0, 0.0,
                c2.x, c2.y, c2.z, pB.color.x, pB.color.y, pB.color.z, alpha, 1.0, 1.0,
                c3.x, c3.y, c3.z, pA.color.x, pA.color.y, pA.color.z, alpha, 0.0, 1.0,
            ])
            vertCount += 6
        }
        return vertCount
    }

    /// Literal port of RenderRingAndEllipse instance builder (0x1018ab1f8..0x1018ab2d8):
    /// Only used when mode.fullBrightBg (flag[0]) is true.
    /// ringScale = ringSize * 0.015 (0x101aeb1b4).
    func buildRingInstances() -> [RingInstance] {
        var out = [RingInstance]()
        out.reserveCapacity(aliveCount)
        for i in 0..<Self.maxParticles where particles[i].alive {
            let p = particles[i]
            out.append(RingInstance(
                pos: p.pos,
                color: p.color,
                ringScale: p.ringSize * 0.015,               // 0x1018ab294
                audioVal: p.audioVal
            ))
        }
        return out
    }
}
