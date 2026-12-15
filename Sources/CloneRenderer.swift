import Cocoa
import Metal
import MetalKit
import simd

/// Standalone Magnetosphere renderer orchestrating the 1:1 reverse-engineered Music.app classes:
///   - Sounds                   (0x10189bcac..0x10189d038)
///   - POV                      (0x1018b27a8..0x1018b3090)
///   - MagnetosphereModel       (0x10189b8c8..0x10189f6f0)
///   - GravityControl           (0x10189d0e4..0x10189f86c)
///   - NebulaControl            (0x1018a93d8..0x1018aad78)
///   - ParticlePlacementControl (0x1018aadc8..0x1018b27a4)
/// All Metal shaders come directly from Music.app's compiled `default.metallib`.
final class Renderer {
    let device: MTLDevice
    let queue: MTLCommandQueue

    // Apple default.metallib pipelines
    var pTexAdd: MTLRenderPipelineState!          // standardVertexColTex + positionColTexFragment (additive)
    var pCol: MTLRenderPipelineState!             // standardVertexCol + positionColFragmentNoUniforms (flat-shade rings/ellipses)
    var pBlit: MTLRenderPipelineState!            // standardVertexTex + positionTexFragment (opaque FBO blit)
    var pBlackShape: MTLRenderPipelineState!      // blackShapeVertex + blackShapeFragment
    var pSprites: MTLRenderPipelineState!         // spriteVertex + spriteFragment (additive)

    // Extracted Apple Magnetosphere textures (128x128 RGBA)
    var nebTex = [MTLTexture]()                   // Neb0, Neb1, Neb2
    var orb0Tex: MTLTexture!
    var orb1Tex: MTLTexture!
    var orb2Tex: MTLTexture!
    var flareTex: MTLTexture!
    var ribbon0Tex: MTLTexture!
    var ribbon1Tex: MTLTexture!

    // 1:1 Ported Music.app Magnetosphere engine modules
    var model: MagnetosphereModel!
    var pov: POV!
    var gravityControl: GravityControl!
    var nebulaControl: NebulaControl!
    var particleControl: ParticlePlacementControl!

    // Offscreen nebula FBO (FBONebulaControl @ 0x1018a93d8)
    var nebulaFBO: MTLTexture!
    var texW = 0, texH = 0

    // Metal buffers
    var quadTexVB: MTLBuffer!
    var circleVB: MTLBuffer!
    var circleCount = 0
    var identityMatBuf: MTLBuffer!
    var viewProjBuf: MTLBuffer!
    var fragWhiteBuf: MTLBuffer!
    var blackShapeBuf: MTLBuffer!
    var nebulaVB: MTLBuffer!
    var orbVB: MTLBuffer!
    var flareVB: MTLBuffer!
    var ribbonVB: MTLBuffer!
    var spriteVB: MTLBuffer!
    var ringVB: MTLBuffer!

    // Simulation clock (seconds)
    var timeSec: Double = 0.0

    // Staging arrays
    var nebulaVerts = [Float]()
    var orbVerts = [Float]()
    var flareVerts = [Float]()
    var ribbonVerts = [Float]()
    var spriteVerts = [Float]()
    var ringVerts = [Float]()

    init?(device: MTLDevice, assetDir: String? = nil) {
        self.device = device
        guard let q = device.makeCommandQueue() else { return nil }
        self.queue = q

        let libCandidates = [
            Bundle.main.url(forResource: "default", withExtension: "metallib")?.path ?? "",
            "/System/Applications/Music.app/Contents/Resources/default.metallib",
            "re/Music.app/Contents/Resources/default.metallib",
        ]
        var lib: MTLLibrary?
        for p in libCandidates where !p.isEmpty {
            if let l = try? device.makeLibrary(URL: URL(fileURLWithPath: p)) {
                lib = l
                NSLog("Loaded Apple metallib: \(p)")
                break
            }
        }
        guard let library = lib else {
            NSLog("Renderer: default.metallib not found")
            return nil
        }

        func makePipe(_ vn: String, _ fn: String, additive: Bool = false) -> MTLRenderPipelineState? {
            guard let vf = library.makeFunction(name: vn),
                  let ff = library.makeFunction(name: fn) else {
                NSLog("Renderer: missing shader \(vn) / \(fn)")
                return nil
            }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vf
            d.fragmentFunction = ff
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            if additive {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].rgbBlendOperation = .add
                d.colorAttachments[0].alphaBlendOperation = .add
                d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                d.colorAttachments[0].destinationRGBBlendFactor = .one
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }

        pTexAdd = makePipe("standardVertexColTex", "positionColTexFragment", additive: true)
        pCol = makePipe("standardVertexCol", "positionColFragmentNoUniforms", additive: false)
        pBlit = makePipe("standardVertexTex", "positionTexFragment", additive: false)
        pBlackShape = makePipe("blackShapeVertex", "blackShapeFragment", additive: false)
        pSprites = makePipe("spriteVertex", "spriteFragment", additive: true)
        guard pTexAdd != nil, pCol != nil, pBlit != nil, pBlackShape != nil, pSprites != nil else {
            NSLog("Renderer: failed to create Apple Metal pipelines")
            return nil
        }

        let assetDir = Renderer.resolveAssetDir(assetDir)
        guard let n0 = loadPNGTexture(assetDir + "/Neb0.png"),
              let n1 = loadPNGTexture(assetDir + "/Neb1.png"),
              let n2 = loadPNGTexture(assetDir + "/Neb2.png"),
              let o0 = loadPNGTexture(assetDir + "/Orb0.png"),
              let o1 = loadPNGTexture(assetDir + "/Orb1.png"),
              let o2 = loadPNGTexture(assetDir + "/Orb2.png"),
              let fl = loadPNGTexture(assetDir + "/Flare.png"),
              let r0 = loadPNGTexture(assetDir + "/Ribbon0.png"),
              let r1 = loadPNGTexture(assetDir + "/Ribbon1.png") else {
            NSLog("Renderer: failed to load Magnetosphere textures from \(assetDir)")
            return nil
        }
        nebTex = [n0, n1, n2]
        orb0Tex = o0; orb1Tex = o1; orb2Tex = o2
        flareTex = fl; ribbon0Tex = r0; ribbon1Tex = r1

        // Initialize 1:1 ported Music.app modules (0x10189b798..0x10189bd54)
        model = MagnetosphereModel(colorMapPath: assetDir + "/ColorMap.rgb")
        pov = POV()
        gravityControl = GravityControl(model: model)
        nebulaControl = NebulaControl()
        particleControl = ParticlePlacementControl(model: model)

        // Wire luminous-orb particle emission in black-orb mode (0x10189d508..0x10189d528)
        gravityControl.onEmitParticle = { [weak self] pos, vel, _ in
            guard let self else { return false }
            self.particleControl.emit(from: pos, vel: vel, model: self.model)
            return true
        }

        // Initial mode & camera range setup (0x10189f098)
        model.setTargetBackgroundColor()
        pov.randomizeDistance(model: model, orbCount: gravityControl.orbs.count)

        // Fullscreen quad for FBO blit
        let quadTex: [Float] = [
            -1,  1, 0,  0, 0,
             1,  1, 0,  1, 0,
            -1, -1, 0,  0, 1,
             1, -1, 0,  1, 1,
        ]
        quadTexVB = device.makeBuffer(bytes: quadTex, length: MemoryLayout<Float>.stride * quadTex.count, options: [])

        // 64-triangle disc (192 vertices — exact 0xc0 vertexCount @ 0x10189d870)
        var circ = [Float]()
        let seg = 64
        for i in 0..<seg {
            let a = Float(i) / Float(seg) * 2.0 * Float.pi
            let b = Float(i + 1) / Float(seg) * 2.0 * Float.pi
            circ.append(contentsOf: [0, 0, 0, cos(a), sin(a), 0, cos(b), sin(b), 0])
        }
        circleVB = device.makeBuffer(bytes: circ, length: MemoryLayout<Float>.stride * circ.count, options: [])
        circleCount = seg * 3

        var idm = matrix_identity_float4x4
        identityMatBuf = device.makeBuffer(bytes: &idm, length: 64, options: [])
        viewProjBuf = device.makeBuffer(length: 64, options: .storageModeShared)
        let white: [Float] = [1, 1, 1, 1]
        fragWhiteBuf = device.makeBuffer(bytes: white, length: 16, options: [])
        blackShapeBuf = device.makeBuffer(length: 80 * 512, options: .storageModeShared)

        nebulaVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 9 * 6 * NebulaControl.slotCount, options: .storageModeShared)
        orbVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 9 * 6 * 128, options: .storageModeShared)
        flareVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 9 * 6 * ParticlePlacementControl.maxFlares, options: .storageModeShared)
        ribbonVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 9 * 6 * ParticlePlacementControl.maxParticles * ParticlePlacementControl.maxTrailPoints, options: .storageModeShared)
        spriteVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 8 * ParticlePlacementControl.maxParticles, options: .storageModeShared)
        // 16-segment filled discs (48 verts * 7 floats) for up to 512 RingAndEllipse instances
        ringVB = device.makeBuffer(length: MemoryLayout<Float>.stride * 7 * 48 * ParticlePlacementControl.maxParticles, options: .storageModeShared)
    }

    // MARK: - Interactive Controls (matching 0x10189dc70)

    func cyclePalette() {
        model.nextPalette()
        particleControl.onPaletteChanged(model: model)
    }
    func cycleMode() {
        model.nextMode(pov: pov, orbCount: gravityControl.orbs.count)
        if model.currentMode.useBlackOrbs {
            gravityControl.ensureLuminousOrbForBlackMode() // 0x10189f1c4..0x10189f244
        }
        particleControl.onPaletteChanged(model: model)
    }
    func setMode(_ idx: Int) {
        model.modeIndex = idx % model.modes.count
        model.modeInitialized = true
        model.setTargetBackgroundColor()
        if model.currentMode.useBlackOrbs {
            gravityControl.ensureLuminousOrbForBlackMode() // 0x10189f1c4..0x10189f244
            pov.setDistanceRange(lo: 400.0, hi: 500.0, model: model, orbCount: gravityControl.orbs.count)
        } else {
            pov.resetRanges()
        }
        particleControl.onPaletteChanged(model: model)
    }
    func toggleNebula() { model.nebulaEnabled.toggle() }
    func adjustSensitivity(multiply factor: Float) {
        model.sensitivity = max(0.25, min(4.0, model.sensitivity * factor))
    }
    func burstSpawnParticles() {
        guard !gravityControl.orbs.isEmpty else { return }
        for _ in 0..<80 {
            let g = gravityControl.orbs[model.randInt(0, gravityControl.orbs.count - 1)]
            let dir = model.randVec3()
            particleControl.emit(from: g.pos, vel: dir * 4.0, model: model)
        }
    }
    func randomizeOrbCount() {
        gravityControl.randomizeCount(model: model)
        pov.randomizeDistance(model: model, orbCount: gravityControl.orbs.count)
    }

    func waitUntilDone() {
        let cb = queue.makeCommandBuffer()
        cb?.commit()
        cb?.waitUntilCompleted()
    }

    // MARK: - Asset Loading

    /// Where the Magnetosphere PNGs are: the caller's choice, then `$MV_ASSET_DIR`, then the app
    /// bundle, then next to the image this code was loaded from (the dylib in `build/` finds
    /// `../Assets/Magnetosphere`, a deployed one a `Magnetosphere/` beside it), then the cwd.
    static func resolveAssetDir(_ explicit: String? = nil) -> String {
        var candidates: [String] = []
        if let explicit, !explicit.isEmpty { candidates.append(explicit) }
        if let env = ProcessInfo.processInfo.environment["MV_ASSET_DIR"], !env.isEmpty { candidates.append(env) }
        if let res = Bundle.main.resourcePath { candidates.append(res + "/Magnetosphere") }
        if let image = loadedImageDir() {
            candidates.append(image + "/Magnetosphere")
            candidates.append(image + "/../Assets/Magnetosphere")
            candidates.append(image + "/../Resources/Magnetosphere")
        }
        candidates.append(FileManager.default.currentDirectoryPath + "/Assets/Magnetosphere")
        for p in candidates where FileManager.default.fileExists(atPath: p + "/Neb0.png") {
            return (p as NSString).standardizingPath
        }
        NSLog("Renderer: Magnetosphere assets not found in \(candidates)")
        return candidates.first ?? "Assets/Magnetosphere"
    }

    /// The directory of the executable or dylib that contains this code.
    private static func loadedImageDir() -> String? {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let fname = info.dli_fname else { return nil }
        return (String(cString: fname) as NSString).deletingLastPathComponent
    }

    private func loadPNGTexture(_ path: String) -> MTLTexture? {
        guard let img = NSImage(contentsOfFile: path),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            NSLog("Failed to load PNG: \(path)")
            return nil
        }
        let w = cg.width, h = cg.height
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo.rawValue) else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: raw, bytesPerRow: w * 4)
        return tex
    }

    private func ensureTextures(_ w: Int, _ h: Int) -> Bool {
        if w == texW && h == texH { return true }
        let fw = max(256, w / 3)
        let fh = max(256, h / 3)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: fw, height: fh, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        nebulaFBO = device.makeTexture(descriptor: d)
        texW = w; texH = h
        return nebulaFBO != nil
    }

    @inline(__always)
    private func appendBillboard(_ dst: inout [Float], center: SIMD3<Float>,
                                 right: SIMD3<Float>, up: SIMD3<Float>,
                                 halfSize: Float, color: SIMD4<Float>) {
        let rx = right * halfSize
        let uy = up * halfSize
        let p0 = center - rx - uy
        let p1 = center + rx - uy
        let p2 = center + rx + uy
        let p3 = center - rx + uy
        dst.append(contentsOf: [
            p0.x, p0.y, p0.z, color.x, color.y, color.z, color.w, 0, 1,
            p1.x, p1.y, p1.z, color.x, color.y, color.z, color.w, 1, 1,
            p2.x, p2.y, p2.z, color.x, color.y, color.z, color.w, 1, 0,
            p0.x, p0.y, p0.z, color.x, color.y, color.z, color.w, 0, 1,
            p2.x, p2.y, p2.z, color.x, color.y, color.z, color.w, 1, 0,
            p3.x, p3.y, p3.z, color.x, color.y, color.z, color.w, 0, 0,
        ])
    }

    // MARK: - Per-Frame Update & Draw (exact order from MagnetosphereVisualizer::Render 0x10189c6f8)

    func draw(to target: MTLTexture, size: CGSize, bands: AudioEngine.Bands, present drawable: MTLDrawable? = nil) {
        let rawDt: Float = 1.0 / 60.0
        timeSec += Double(rawDt)
        let w = target.width, h = target.height
        guard ensureTextures(w, h) else { return }

        // 1. Sounds::ingestSpectrum + Sounds::update (0x10189c77c..0x10189d038)
        model.sounds.ingestSpectrum(bands.raw256)
        let events = model.sounds.update(dt: rawDt, timeSec: timeSec, frozen: false)

        // 2. Exact beat-event handlers (0x10189ca0c..0x10189d038)
        if events.energySpike {
            // 0x10189ca10: energy spike -> randomize palette & kick camera
            model.randomizePalette()
            particleControl.onPaletteChanged(model: model)
            pov.kickPitch(timeSec: timeSec, model: model)
            pov.kickYaw(timeSec: timeSec, model: model)
        }
        if events.band0Beat {
            // 0x10189cf74: randomize orb count & POV distance
            gravityControl.randomizeCount(model: model)
            pov.randomizeDistance(model: model, orbCount: gravityControl.orbs.count)
        }
        if events.band1Beat {
            // 0x10189cd78: kick POV pitch
            pov.kickPitch(timeSec: timeSec, model: model)
        }
        if events.band2Beat {
            // 0x10189ce38: kick POV yaw
            pov.kickYaw(timeSec: timeSec, model: model)
        }
        if events.band3Beat {
            // 0x10189cf24: randomize palette
            model.randomizePalette()
            particleControl.onPaletteChanged(model: model)
        }
        if events.band4Beat {
            // 0x10189cd14..0x10189cd54: slowMo toggle (0.34 probability -> timeScale 0.2 vs 1.0)
            if model.randRange(0.0, 1.0) < 0.34 { // 0x101b00c3c
                model.slowMo = true
                model.timeScale = 0.2             // 0x101a48c88
            } else {
                model.slowMo = false
                model.timeScale = 1.0
            }
        }

        // 3. Background lerp (0x10189c86c..0x10189c8f4)
        // Note: Music.app passes rawDt ([sp, #0x30]) directly to POV (0x10189c948),
        // GravityControl (0x10189d22c), NebulaControl, and ParticlePlacementControl (0x10189da84).
        // [model + 0x80] (0.2 vs 1.0) is used inside ParticlePlacementControl repulsion (0x1018abc9c), NOT dt!
        model.updateBackground(dt: rawDt)
        let dt = rawDt

        // 4. Update POV camera (0x1018b2bc0)
        let aspect = Float(w) / Float(max(1, h))
        pov.update(aspect: aspect, model: model, orbCount: gravityControl.orbs.count,
                   dt: dt, timeSec: timeSec, idle: false, frozen: false)
        var viewProj = pov.viewProjMatrix
        memcpy(viewProjBuf.contents(), &viewProj, 64)

        let camRight = pov.cameraRight
        let camUp    = pov.cameraUp
        let camFwd   = simd_normalize(simd_cross(camUp, camRight))

        // 5. Update GravityControl, NebulaControl, ParticlePlacementControl
        gravityControl.update(dt: dt, model: model)
        let mode = model.currentMode
        let drawNebula = model.nebulaEnabled && mode.showNebula && !mode.fullBrightBg
        if drawNebula {
            nebulaControl.update(dt: dt, orbs: gravityControl.orbs, model: model)
        }
        particleControl.update(dt: dt, gravityControl: gravityControl, model: model)

        // 6. Build GPU vertex buffers
        var nebRanges = [(start: Int, count: Int)](repeating: (0, 0), count: 3)
        if drawNebula {
            let quads = nebulaControl.buildQuads(cameraRight: camRight, cameraUp: camUp)
            nebulaVerts.removeAll(keepingCapacity: true)
            for texIdx in 0..<3 {
                let startVert = nebulaVerts.count / 9
                for q in quads where q.texIndex == texIdx {
                    let c = q.color
                    nebulaVerts.append(contentsOf: [
                        q.corner0.x, q.corner0.y, q.corner0.z, c.x, c.y, c.z, c.w, 0, 1,
                        q.corner1.x, q.corner1.y, q.corner1.z, c.x, c.y, c.z, c.w, 1, 1,
                        q.corner2.x, q.corner2.y, q.corner2.z, c.x, c.y, c.z, c.w, 1, 0,
                        q.corner0.x, q.corner0.y, q.corner0.z, c.x, c.y, c.z, c.w, 0, 1,
                        q.corner2.x, q.corner2.y, q.corner2.z, c.x, c.y, c.z, c.w, 1, 0,
                        q.corner3.x, q.corner3.y, q.corner3.z, c.x, c.y, c.z, c.w, 0, 0,
                    ])
                }
                nebRanges[texIdx] = (startVert, (nebulaVerts.count / 9) - startVert)
            }
            if !nebulaVerts.isEmpty {
                memcpy(nebulaVB.contents(), nebulaVerts, min(nebulaVB.length, nebulaVerts.count * 4))
            }
        }

        // BlackShape instances (0x10189d78c..0x10189d8b8: black orbs with exact currentRadius)
        var blackShapeData = [Float]()
        var blackShapeCount = 0
        for g in gravityControl.orbs where g.isBlack {
            let r = g.currentRadius
            let m = matrix_float4x4(columns: (
                SIMD4(camRight * r, 0),
                SIMD4(camUp * r, 0),
                SIMD4(camFwd * r, 0),
                SIMD4(g.pos, 1)
            ))
            let mvp = viewProj * m
            var row = [Float](repeating: 0, count: 20)
            withUnsafeBytes(of: mvp) {
                for j in 0..<16 { row[j] = $0.load(fromByteOffset: j * 4, as: Float.self) }
            }
            row[16] = g.alpha
            blackShapeData.append(contentsOf: row)
            blackShapeCount += 1
        }
        if blackShapeCount > 0 {
            memcpy(blackShapeBuf.contents(), blackShapeData, min(blackShapeBuf.length, blackShapeData.count * 4))
        }

        // In fullBrightBg mode (flag[0]), RenderRingAndEllipse (0x1018ab1f8) draws colored discs/rings
        ringVerts.removeAll(keepingCapacity: true)
        if mode.fullBrightBg {
            let rings = particleControl.buildRingInstances()
            let segs = 16
            for inst in rings {
                // 0x1018ab2b0: ringScale = ringSize * 0.015 (world-space radius)
                let r = max(1.0, inst.ringScale)
                let col = inst.color
                for s in 0..<segs {
                    let a0 = Float(s) / Float(segs) * 2.0 * Float.pi
                    let a1 = Float(s + 1) / Float(segs) * 2.0 * Float.pi
                    let p1 = inst.pos + (camRight * cosf(a0) + camUp * sinf(a0)) * r
                    let p2 = inst.pos + (camRight * cosf(a1) + camUp * sinf(a1)) * r
                    ringVerts.append(contentsOf: [
                        inst.pos.x, inst.pos.y, inst.pos.z, col.x, col.y, col.z, 1.0,
                        p1.x, p1.y, p1.z, col.x, col.y, col.z, 1.0,
                        p2.x, p2.y, p2.z, col.x, col.y, col.z, 1.0,
                    ])
                }
            }
            if !ringVerts.isEmpty {
                memcpy(ringVB.contents(), ringVerts, min(ringVB.length, ringVerts.count * 4))
            }
        }

        // Luminous orbs (0x10189d8dc..0x10189da3c: untinted white Orb0 at currentRadius, Orb1 at haloRadius;
        // skipped when mode.fullBrightBg is true)
        orbVerts.removeAll(keepingCapacity: true)
        let orb0Start = 0
        if !mode.fullBrightBg {
            for g in gravityControl.orbs where !g.isBlack {
                appendBillboard(&orbVerts, center: g.pos, right: camRight, up: camUp,
                                halfSize: g.currentRadius, color: SIMD4(1, 1, 1, g.alpha))
            }
        }
        let orb0Count = (orbVerts.count / 9) - orb0Start
        let orb1Start = orbVerts.count / 9
        if !mode.fullBrightBg {
            for g in gravityControl.orbs where !g.isBlack {
                appendBillboard(&orbVerts, center: g.pos, right: camRight, up: camUp,
                                halfSize: g.haloRadius, color: SIMD4(1, 1, 1, g.alpha))
            }
        }
        let orb1Count = (orbVerts.count / 9) - orb1Start
        if !orbVerts.isEmpty {
            memcpy(orbVB.contents(), orbVerts, min(orbVB.length, orbVerts.count * 4))
        }

        // Ribbons (0x1018ade00..0x1018ae128: flag[1] or flag[14])
        let showRibbons = !mode.fullBrightBg && (mode.flags[1] != 0 || mode.flags[14] != 0)
        if showRibbons {
            _ = particleControl.buildRibbonVertices(camFwd: camFwd, into: &ribbonVerts)
            if !ribbonVerts.isEmpty {
                memcpy(ribbonVB.contents(), ribbonVerts, min(ribbonVB.length, ribbonVerts.count * 4))
            }
        } else {
            ribbonVerts.removeAll(keepingCapacity: true)
        }

        // Connective flares (0x1018ae12c..0x1018ae2e8: flag[8])
        if !mode.fullBrightBg && mode.flags[8] != 0 {
            _ = particleControl.buildFlareVertices(camFwd: camFwd, into: &flareVerts)
            if !flareVerts.isEmpty {
                memcpy(flareVB.contents(), flareVerts, min(flareVB.length, flareVerts.count * 4))
            }
        } else {
            flareVerts.removeAll(keepingCapacity: true)
        }

        // Point sprites (0x1018ad9d4..0x1018adb44: Orb2 via spriteVertex/spriteFragment when !fullBrightBg)
        if !mode.fullBrightBg {
            _ = particleControl.buildSpriteVertices(into: &spriteVerts)
            if !spriteVerts.isEmpty {
                memcpy(spriteVB.contents(), spriteVerts, min(spriteVB.length, spriteVerts.count * 4))
            }
        } else {
            spriteVerts.removeAll(keepingCapacity: true)
        }

        // 7. Metal Command Encoding (exact pass order from 0x10189c6f8..0x10189da90)
        guard let cmd = queue.makeCommandBuffer() else { return }
        let bg = model.currentBgColor
        let clearCol = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1.0)

        // Pass 1: FBONebulaControl (additive Neb0/Neb1/Neb2 onto background-cleared FBO)
        if drawNebula {
            let fboRPD = MTLRenderPassDescriptor()
            fboRPD.colorAttachments[0].texture = nebulaFBO
            fboRPD.colorAttachments[0].loadAction = .clear
            fboRPD.colorAttachments[0].storeAction = .store
            fboRPD.colorAttachments[0].clearColor = clearCol
            if let efbo = cmd.makeRenderCommandEncoder(descriptor: fboRPD) {
                efbo.setCullMode(.none)
                efbo.setRenderPipelineState(pTexAdd)
                efbo.setVertexBuffer(nebulaVB, offset: 0, index: 0)
                efbo.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
                efbo.setFragmentBuffer(fragWhiteBuf, offset: 0, index: 2)
                for texIdx in 0..<3 {
                    let r = nebRanges[texIdx]
                    if r.count > 0 {
                        efbo.setFragmentTexture(nebTex[texIdx], index: 0)
                        efbo.drawPrimitives(type: .triangle, vertexStart: r.start, vertexCount: r.count)
                    }
                }
                efbo.endEncoding()
            }
        }

        // Pass 2: Main screen pass
        let mainRPD = MTLRenderPassDescriptor()
        mainRPD.colorAttachments[0].texture = target
        mainRPD.colorAttachments[0].loadAction = .clear
        mainRPD.colorAttachments[0].storeAction = .store
        mainRPD.colorAttachments[0].clearColor = clearCol
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: mainRPD) else {
            cmd.commit()
            return
        }
        enc.setCullMode(.none)

        if drawNebula {
            enc.setRenderPipelineState(pBlit)
            enc.setVertexBuffer(quadTexVB, offset: 0, index: 0)
            enc.setVertexBuffer(identityMatBuf, offset: 0, index: 1)
            enc.setFragmentBuffer(fragWhiteBuf, offset: 0, index: 2)
            enc.setFragmentTexture(nebulaFBO, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if blackShapeCount > 0 {
            enc.setRenderPipelineState(pBlackShape)
            enc.setVertexBuffer(circleVB, offset: 0, index: 0)
            enc.setVertexBuffer(blackShapeBuf, offset: 0, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: circleCount, instanceCount: blackShapeCount)
        }

        if orb0Count > 0 || orb1Count > 0 {
            enc.setRenderPipelineState(pTexAdd)
            enc.setVertexBuffer(orbVB, offset: 0, index: 0)
            enc.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
            enc.setFragmentBuffer(fragWhiteBuf, offset: 0, index: 2)
            if orb0Count > 0 {
                enc.setFragmentTexture(orb0Tex, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: orb0Start, vertexCount: orb0Count)
            }
            if orb1Count > 0 {
                enc.setFragmentTexture(orb1Tex, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: orb1Start, vertexCount: orb1Count)
            }
        }

        if !ribbonVerts.isEmpty {
            enc.setRenderPipelineState(pTexAdd)
            enc.setVertexBuffer(ribbonVB, offset: 0, index: 0)
            enc.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
            enc.setFragmentBuffer(fragWhiteBuf, offset: 0, index: 2)
            enc.setFragmentTexture(mode.flags[14] != 0 ? ribbon0Tex : ribbon1Tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ribbonVerts.count / 9)
        }

        if !flareVerts.isEmpty {
            enc.setRenderPipelineState(pTexAdd)
            enc.setVertexBuffer(flareVB, offset: 0, index: 0)
            enc.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
            enc.setFragmentBuffer(fragWhiteBuf, offset: 0, index: 2)
            enc.setFragmentTexture(flareTex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: flareVerts.count / 9)
        }

        if !ringVerts.isEmpty {
            enc.setRenderPipelineState(pCol)
            enc.setVertexBuffer(ringVB, offset: 0, index: 0)
            enc.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ringVerts.count / 7)
        }

        if !spriteVerts.isEmpty {
            enc.setRenderPipelineState(pSprites)
            enc.setVertexBuffer(spriteVB, offset: 0, index: 0)
            enc.setVertexBuffer(viewProjBuf, offset: 0, index: 1)
            enc.setFragmentTexture(orb2Tex, index: 0)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: spriteVerts.count / 8)
        }

        enc.endEncoding()
        if let drawable { cmd.present(drawable) }
        cmd.commit()
    }
}
