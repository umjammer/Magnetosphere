import Cocoa
import MetalKit
import Metal
import CoreImage

// MARK: - command line

let args = CommandLine.arguments

func printUsage() {
    print("""
    MusicVisualizer — standalone Music.app-style audio visualizer

    usage: MusicVisualizer [options] [audiofile]
      audiofile        loop-play this file and visualize it
      --mic            (default when no file) listen to the microphone
      --snapshot F.png [frames]   render headless frames from a demo track and exit
      -h               help
    keys: f fullscreen · space pause/resume · p palette · m mode · n nebula · a burst · r orbs · +/- sens · ↑/↓ vol · s PNG · q quit
    """)
}

if args.contains("-h") || args.contains("--help") {
    printUsage()
    exit(0)
}

// MARK: - headless snapshot mode

/// Encode a CIImage to PNG without the newer CIContext.representation API.
func pngData(_ ctx: CIContext, _ image: CIImage) -> Data? {
    guard let cg = ctx.createCGImage(image, from: image.extent) else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.representation(using: .png, properties: [:])
}

/// Raw bgra8Unorm copy — byte values are written to screen exactly as the
/// shaders emit them (CIImage/CIContext would gamma-shift them).
func pngFromTexture(_ tex: MTLTexture) -> Data? {
    let w = tex.width, h = tex.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    tex.getBytes(&bytes, bytesPerRow: w * 4,
                 from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    // texture bytes are BGRA; the bitmap rep wants RGBA
    for i in stride(from: 0, to: bytes.count, by: 4) {
        bytes.swapAt(i, i + 2)
    }
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: w * 4, bitsPerPixel: 32),
          let dst = rep.bitmapData else { return nil }
    memcpy(dst, bytes, bytes.count)
    return rep.representation(using: .png, properties: [:])
}

func runSnapshot() {
    guard let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count else {
        printUsage(); exit(1)
    }
    let outPath = args[idx + 1]
    let frames = idx + 2 < args.count ? (Int(args[idx + 2]) ?? 240) : 240
    guard let dev = MTLCreateSystemDefaultDevice() else {
        print("no Metal device"); exit(1)
    }
    guard let renderer = Renderer(device: dev) else {
        print("renderer init failed (see log above)"); exit(1)
    }
    if let mIdx = args.firstIndex(of: "--mode"), mIdx + 1 < args.count, let m = Int(args[mIdx + 1]) {
        renderer.setMode(m)
    }
    let audio = AudioEngine(source: .file(URL(fileURLWithPath: "/dev/null"))) // unused sink; we inject
    let w = 1280, h = 720
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    desc.usage = [.renderTarget, .shaderRead]
    guard let tex = dev.makeTexture(descriptor: desc) else { print("no texture"); exit(1) }

    for f in 0..<frames {
        audio.injectDemoFrame(frame: f)
        audio.update()
        renderer.draw(to: tex, size: CGSize(width: w, height: h), bands: audio.bands)
    }
    renderer.waitUntilDone()
    if let png = pngFromTexture(tex) {
        try! png.write(to: URL(fileURLWithPath: outPath))
        print("wrote \(outPath)")
    } else {
        print("snapshot encode failed")
    }
}

if args.contains("--snapshot") {
    runSnapshot()
    exit(0)
}

// MARK: - interactive app

final class VizView: MTKView {
    var onDrop: ((URL) -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "q": NSApp.terminate(nil)
        case "f": window?.toggleFullScreen(nil)
        case " ": appController?.togglePause()
        case "s": appController?.saveSnapshot()
        case "p": appController?.cyclePalette()
        case "m": appController?.cycleMode()
        case "n": appController?.toggleNebula()
        case "a": appController?.burstSpawnParticles()
        case "r": appController?.randomizeOrbCount()
        case "+", "=": appController?.adjustSensitivity(1.25)
        case "-": appController?.adjustSensitivity(0.8)
        case "\u{f701}": appController?.changeVolume(0.1)   // up arrow
        case "\u{f700}": appController?.changeVolume(-0.1)  // down arrow
        default: super.keyDown(with: event)
        }
    }

    // drag & drop an audio file onto the window
    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        registerForDraggedTypes([.fileURL])
    }
    required init(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              let url = urls.first else { return false }
        onDrop?(url)
        return true
    }
}

final class AppController: NSObject, MTKViewDelegate {
    let audio: AudioEngine
    var renderer: Renderer!
    weak var view: VizView?
    var snapshotCount = 0

    init(source: AudioEngine.Source) {
        audio = AudioEngine(source: source)
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let r = renderer else { return }
        audio.update()
        let tex = drawable.texture
        r.draw(to: tex, size: view.drawableSize, bands: audio.bands, present: drawable)
    }

    func togglePause() { audio.togglePause() }
    func cyclePalette() { renderer?.cyclePalette() }
    func cycleMode() { renderer?.cycleMode() }
    func toggleNebula() { renderer?.toggleNebula() }
    func burstSpawnParticles() { renderer?.burstSpawnParticles() }
    func randomizeOrbCount() { renderer?.randomizeOrbCount() }
    func adjustSensitivity(_ f: Float) { renderer?.adjustSensitivity(multiply: f) }
    func changeVolume(_ d: Float) { audio.volume = max(0, min(1.5, audio.volume + d)) }

    func saveSnapshot() {
        guard let view, let r = renderer, let tex = view.currentDrawable?.texture else { return }
        snapshotCount += 1
        let path = "snapshot-\(snapshotCount).png"
        r.waitUntilDone()
        if let png = pngFromTexture(tex) {
            try? png.write(to: URL(fileURLWithPath: path))
            NSLog("saved \(path)")
        }
    }
}

var appController: AppController?

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        guard let dev = MTLCreateSystemDefaultDevice() else {
            NSLog("no Metal device"); exit(1)
        }
        guard let renderer = Renderer(device: dev) else {
            NSLog("renderer init failed"); exit(1)
        }

        let rect = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let view = VizView(frame: rect, device: dev)
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false

        window = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Music Visualizer"
        window.center()
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)

        let ctrl = AppController(source: appSource)
        ctrl.renderer = renderer
        ctrl.view = view
        view.delegate = ctrl
        view.onDrop = { url in
            ctrl.audio.start(.file(url))
        }
        appController = ctrl

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

// resolve audio source
var appSource: AudioEngine.Source = .mic
if let fileArg = args.dropFirst().first(where: { !$0.hasPrefix("-") }) {
    appSource = .file(URL(fileURLWithPath: fileArg))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
