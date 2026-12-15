import Foundation
import Metal
import CoreGraphics

/// Internal holder for C API state (renderer + reusable offscreen target for mv_render_rgba).
private final class MVContext {
    let renderer: Renderer
    var offscreenTex: MTLTexture?
    var offscreenW: Int = 0
    var offscreenH: Int = 0

    init(renderer: Renderer) {
        self.renderer = renderer
    }

    func ensureOffscreen(width: Int, height: Int) -> MTLTexture? {
        if let tex = offscreenTex, offscreenW == width, offscreenH == height {
            return tex
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        guard let tex = renderer.device.makeTexture(descriptor: desc) else { return nil }
        offscreenTex = tex
        offscreenW = width
        offscreenH = height
        return tex
    }
}

private func makeBands(from ptr: UnsafePointer<Float>?, count: Int32) -> AudioEngine.Bands {
    var bands = AudioEngine.Bands.zero
    if let ptr, count > 0 {
        let n = min(256, Int(count))
        for i in 0..<n {
            bands.raw256[i] = ptr[i]
        }
    }
    return bands
}

@_cdecl("mv_create")
public func mv_create() -> UnsafeMutableRawPointer? {
    mv_create_with_assets(nil)
}

@_cdecl("mv_create_with_assets")
public func mv_create_with_assets(_ assetDir: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let dev = MTLCreateSystemDefaultDevice(),
          let renderer = Renderer(device: dev, assetDir: assetDir.map { String(cString: $0) }) else {
        return nil
    }
    let ctx = MVContext(renderer: renderer)
    return Unmanaged.passRetained(ctx).toOpaque()
}

@_cdecl("mv_destroy")
public func mv_destroy(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).release()
}

@_cdecl("mv_render_texture")
public func mv_render_texture(_ handle: UnsafeMutableRawPointer?,
                              _ mtlTexture: UnsafeMutableRawPointer?,
                              _ width: Int32,
                              _ height: Int32,
                              _ spectrum256: UnsafePointer<Float>?,
                              _ spectrumLen: Int32) {
    guard let handle, let mtlTexture, width > 0, height > 0 else { return }
    let ctx = Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue()
    let tex = Unmanaged<AnyObject>.fromOpaque(mtlTexture).takeUnretainedValue() as! MTLTexture
    let bands = makeBands(from: spectrum256, count: spectrumLen)
    ctx.renderer.draw(to: tex, size: CGSize(width: Int(width), height: Int(height)), bands: bands)
}

@_cdecl("mv_render_rgba")
public func mv_render_rgba(_ handle: UnsafeMutableRawPointer?,
                           _ outRGBA: UnsafeMutablePointer<UInt8>?,
                           _ width: Int32,
                           _ height: Int32,
                           _ spectrum256: UnsafePointer<Float>?,
                           _ spectrumLen: Int32) -> Int32 {
    guard let handle, let outRGBA, width > 0, height > 0 else { return 0 }
    let ctx = Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue()
    let w = Int(width), h = Int(height)
    guard let tex = ctx.ensureOffscreen(width: w, height: h) else { return 0 }
    let bands = makeBands(from: spectrum256, count: spectrumLen)
    ctx.renderer.draw(to: tex, size: CGSize(width: w, height: h), bands: bands)
    ctx.renderer.waitUntilDone()

    tex.getBytes(outRGBA, bytesPerRow: w * 4,
                 from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    // Convert BGRA -> RGBA in place
    let totalBytes = w * h * 4
    var i = 0
    while i < totalBytes {
        let b = outRGBA[i]
        outRGBA[i] = outRGBA[i + 2]
        outRGBA[i + 2] = b
        i += 4
    }
    return 1
}

@_cdecl("mv_cycle_palette")
public func mv_cycle_palette(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.cyclePalette()
}

@_cdecl("mv_cycle_mode")
public func mv_cycle_mode(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.cycleMode()
}

@_cdecl("mv_set_mode")
public func mv_set_mode(_ handle: UnsafeMutableRawPointer?, _ modeIndex: Int32) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.setMode(Int(modeIndex))
}

@_cdecl("mv_get_mode")
public func mv_get_mode(_ handle: UnsafeMutableRawPointer?) -> Int32 {
    guard let handle else { return -1 }
    return Int32(Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.model.modeIndex)
}

@_cdecl("mv_toggle_nebula")
public func mv_toggle_nebula(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.toggleNebula()
}

@_cdecl("mv_adjust_sensitivity")
public func mv_adjust_sensitivity(_ handle: UnsafeMutableRawPointer?, _ factor: Float) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.adjustSensitivity(multiply: factor)
}

@_cdecl("mv_burst_particles")
public func mv_burst_particles(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.burstSpawnParticles()
}

@_cdecl("mv_randomize_orbs")
public func mv_randomize_orbs(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<MVContext>.fromOpaque(handle).takeUnretainedValue().renderer.randomizeOrbCount()
}
