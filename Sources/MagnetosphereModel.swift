import Foundation
import simd

/// 1:1 port of Music.app's `MagnetosphereModel` (size 0x108, vtable @ 0x10212fe18)
/// and `ColorControl` (0x10189e998..0x10189ec54).
/// Contains all 20 exact 16-byte mode configs initialized in 0x10189b8c8..0x10189bbb0
/// and the exact 80x100 RGB ColorMap lookup from 0x10189ea94..0x10189ec54.
final class MagnetosphereModel {

    /// Exact 16-byte ModeConfig struct stored in `[model + 0x88]` (stride 16).
    /// All 16 getter offsets verified from vtable @ 0x10212fe18 (0x10189f52c..0x10189f6c4):
    ///   [0]  fullBrightBg      (0x10189f55c, vtable +0x30)
    ///   [1]  showSprites       (0x10189f5e8, vtable +0x80)
    ///   [2]  flag2             (0x10189f650, vtable +0xb8)
    ///   [3]  flag3             (0x10189f63c, vtable +0xb0)
    ///   [4]  flag4             (0x10189f628, vtable +0xa8)
    ///   [5]  flag5             (0x10189f68c, vtable +0xd0)
    ///   [6]  showNebula        (0x10189f664, vtable +0xc0)
    ///   [7]  showRibbons       (0x10189f5d4, vtable +0x78)
    ///   [8]  flag8             (0x10189f6b4, vtable +0xe0)
    ///   [9]  flag9             (0x10189f678, vtable +0xc8)
    ///   [10] flag10            (0x10189f6a0, vtable +0xd8)
    ///   [11] flatShade         (0x10189f52c, vtable +0x18 — randomized per mode/beat)
    ///   [12] flag12            (0x10189f614, vtable +0xa0)
    ///   [13] showFlares        (0x10189f584, vtable +0x40)
    ///   [14] paletteBg         (0x10189f570, vtable +0x38)
    ///   [15] useBlackOrbs      (0x10189f540, vtable +0x20)
    struct ModeConfig {
        var flags: [UInt8] // exact 16 bytes from 0x10189b8c8..0x10189bbb0

        var fullBrightBg: Bool { flags[0] != 0 }
        var showSprites: Bool  { flags[1] != 0 }
        var flag2: Bool        { flags[2] != 0 }
        var flag3: Bool        { flags[3] != 0 }
        var flag4: Bool        { flags[4] != 0 }
        var flag5: Bool        { flags[5] != 0 }
        var showNebula: Bool   { flags[6] != 0 }
        var showRibbons: Bool  { flags[7] != 0 }
        var flag8: Bool        { flags[8] != 0 }
        var flag9: Bool        { flags[9] != 0 }
        var flag10: Bool       { flags[10] != 0 }
        var flatShade: Bool    { flags[11] != 0 }
        var flag12: Bool       { flags[12] != 0 }
        var showFlares: Bool   { flags[13] != 0 }
        var paletteBg: Bool    { flags[14] != 0 }
        var useBlackOrbs: Bool { flags[15] != 0 }
    }

    // Exact worldRadius from GravityControl::GetWorldRadius() @ 0x10189f954 (0x42c80000)
    let worldRadius: Float = 100.0 // 0x10189f954

    // Exact Park-Miller LCG from 0x1018aa718 (16807 mod 2^31-1)
    private var rngState: UInt64 = 0x5A17_9C31

    // All 20 exact 16-byte modes decoded verbatim from 0x10189b8c8..0x10189bbb0
    var modes: [ModeConfig] = [
        // Mode 0: 0x10189b8c8..0x10189b8ec (0x101b00bd0 + [1,0,0,0,0,0,0,1])
        ModeConfig(flags: [0, 1, 1, 0, 0, 0, 1, 1,  1, 0, 0, 0, 0, 0, 0, 1]),
        // Mode 1: 0x10189b8f0..0x10189b900
        ModeConfig(flags: [0, 0, 0, 0, 0, 0, 1, 1,  0, 0, 0, 0, 0, 0, 0, 0]),
        // Mode 2: 0x10189b904..0x10189b92c
        ModeConfig(flags: [0, 0, 0, 0, 0, 1, 1, 1,  1, 0, 0, 0, 1, 0, 0, 0]),
        // Mode 3: 0x10189b930..0x10189b95c (0x101a791d0)
        ModeConfig(flags: [0, 1, 1, 0, 0, 1, 1, 1,  1, 0, 0, 0, 0, 0, 0, 1]),
        // Mode 4: 0x10189b960..0x10189b97c
        ModeConfig(flags: [0, 0, 0, 0, 0, 0, 1, 1,  1, 1, 0, 0, 0, 0, 0, 0]),
        // Mode 5: 0x10189b980..0x10189b99c
        ModeConfig(flags: [0, 0, 0, 0, 0, 0, 0, 0,  1, 1, 0, 0, 0, 0, 0, 0]),
        // Mode 6: 0x10189b9a0..0x10189b9c4
        ModeConfig(flags: [1, 0, 0, 0, 1, 0, 1, 1,  1, 1, 0, 0, 0, 0, 0, 0]),
        // Mode 7: 0x10189b9c8..0x10189b9ec
        ModeConfig(flags: [0, 1, 1, 0, 0, 0, 0, 1,  0, 0, 0, 0, 0, 0, 1, 0]),
        // Mode 8: 0x10189b9f0..0x10189ba20 (0x101a74488)
        ModeConfig(flags: [0, 1, 0, 0, 0, 0, 1, 1,  0, 0, 1, 0, 0, 0, 0, 0]),
        // Mode 9: 0x10189ba24..0x10189ba3c (0x101b00bd8)
        ModeConfig(flags: [0, 1, 0, 1, 0, 0, 1, 1,  0, 0, 0, 0, 0, 0, 0, 0]),
        // Mode 10: 0x10189ba40..0x10189ba5c (0x101b00be0)
        ModeConfig(flags: [1, 1, 0, 1, 0, 0, 0, 0,  0, 0, 0, 0, 0, 0, 0, 0]),
        // Mode 11: 0x10189ba60..0x10189ba78 (0x101b00be8)
        ModeConfig(flags: [0, 1, 0, 1, 1, 0, 1, 1,  0, 0, 0, 0, 0, 0, 0, 0]),
        // Mode 12: 0x10189ba7c..0x10189ba98 (0x101b00bf0)
        ModeConfig(flags: [0, 1, 1, 1, 0, 1, 1, 1,  0, 0, 0, 0, 0, 0, 1, 0]),
        // Mode 13: 0x10189ba9c..0x10189bac0 (0x101b00bf8)
        ModeConfig(flags: [0, 1, 0, 0, 0, 0, 1, 1,  1, 0, 1, 0, 1, 1, 0, 0]),
        // Mode 14: 0x10189bac4..0x10189baf4
        ModeConfig(flags: [0, 1, 0, 0, 1, 1, 1, 1,  1, 0, 1, 0, 1, 1, 0, 0]),
        // Mode 15: 0x10189baf8..0x10189bb14
        ModeConfig(flags: [1, 1, 0, 0, 0, 0, 1, 1,  0, 0, 0, 0, 0, 0, 0, 0]),
        // Mode 16: 0x10189bb18..0x10189bb2c (0x101b00c10)
        ModeConfig(flags: [0, 1, 0, 0, 1, 0, 0, 1,  1, 0, 0, 0, 1, 1, 0, 0]),
        // Mode 17: 0x10189bb30..0x10189bb58
        ModeConfig(flags: [0, 0, 0, 1, 0, 1, 1, 1,  1, 1, 0, 0, 0, 0, 0, 0]),
        // Mode 18: 0x10189bb5c..0x10189bb84 (0x101a74488)
        ModeConfig(flags: [0, 1, 0, 1, 0, 1, 0, 0,  0, 0, 0, 0, 1, 1, 0, 0]),
        // Mode 19: 0x10189bb88..0x10189bbb0 (0x101b00c00)
        ModeConfig(flags: [0, 1, 0, 0, 0, 1, 1, 1,  0, 0, 0, 0, 0, 1, 0, 0]),
    ]

    // [model + 0xa0] current mode index (0..19)
    var modeIndex: Int = 9 // 0x10189ba24 (nebula + ribbons + sprites, no black orbs)
    var modeInitialized: Bool = false // [model + 0xa8] (0x10189f0bc)
    var currentMode: ModeConfig { modes[modeIndex % modes.count] }

    // [model + 0x80] timeScale (1.0 or 0.2 in slowMo @ 0x10189cd54 / 0x10189f140)
    var timeScale: Float = 1.0 // 0x10189b8a8
    // [model + 0x84] slowMo flag (0x10189cd50 / 0x10189f138)
    var slowMo: Bool = false

    // Extracted 80x100 RGB ColorMap (0x101bf9a49)
    // [model + 0xbc] paletteRow in [0 .. 99] (0x10189bc2c..0x10189bc38); >= 80 returns black (0x10189ead0)
    var palettes = [[SIMD3<Float>]]()
    var paletteRow: Int = 2

    // Exact ColorControl struct ([model + 0x08], size 0x20: 0x10189bc80..0x10189bca0)
    // +0x00: currentBgColor, +0x10: targetBgColor
    var currentBgColor = SIMD3<Float>(0, 0, 0)
    var targetBgColor = SIMD3<Float>(0, 0, 0)

    // User toggles (0x10189dc70)
    var nebulaEnabled: Bool = true
    var sensitivity: Float {
        get { sounds.sensitivity }
        set { sounds.sensitivity = max(0.25, min(4.0, newValue)) }
    }

    // [model + 0xf0] Sounds engine (0x10189bd54)
    let sounds = Sounds()

    init(colorMapPath: String) {
        loadColorMap(colorMapPath)
        setTargetBackgroundColor()
        currentBgColor = targetBgColor // 0x10189bc98..0x10189bc9c
    }

    // MARK: - RNG (0x10189f598 / 0x1018aa718)

    func rand01() -> Float {
        rngState = (rngState &* 16807) % 2147483647
        return Float(rngState) / 2147483647.0
    }

    func randRange(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * rand01()
    }

    func randInt(_ lo: Int, _ hi: Int) -> Int {
        guard hi > lo else { return lo }
        return lo + Int(rand01() * Float(hi - lo + 1)) % (hi - lo + 1)
    }

    func randVec3() -> SIMD3<Float> {
        SIMD3(randRange(-1, 1), randRange(-1, 1), randRange(-1, 1))
    }

    // MARK: - ColorMap (0x10189ea94 .. 0x10189ec54)

    private func loadColorMap(_ path: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              data.count == 80 * 100 * 3 else {
            var fb = [SIMD3<Float>]()
            for i in 0..<100 {
                let t = Float(i) / Float(99) // 0x10189eabc (col 0..99)
                fb.append(SIMD3(t, t, t))
            }
            palettes = [fb]
            return
        }
        palettes.removeAll(keepingCapacity: true)
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            for r in 0..<80 {
                var row = [SIMD3<Float>]()
                row.reserveCapacity(100)
                for c in 0..<100 {
                    let o = (r * 100 + c) * 3
                    // Exact 0x10189eba4: multiply by 0.0039215689 (0x3b808081 = 1/255)
                    row.append(SIMD3(Float(ptr[o]) * 0.0039215689,
                                     Float(ptr[o + 1]) * 0.0039215689,
                                     Float(ptr[o + 2]) * 0.0039215689))
                }
                palettes.append(row)
            }
        }
    }

    /// Exact `0x10189ea9c`: sample ColorMap[paletteRow][randInt(minCol, 99)].
    /// Returns (0, 0, 0) if `paletteRow * 100 + col > 7999` (0x10189ead0: cmp w8, #0x1f3f).
    func sampleColorMap(minCol: Int) -> SIMD3<Float> {
        let col = randInt(minCol, 99) // 0x10189eab4..0x10189eabc
        let linear = paletteRow * 100 + col
        if linear < 0 || linear > 7999 || paletteRow >= palettes.count { // 0x10189ead0 (0x1f3f)
            return SIMD3<Float>(0, 0, 0)
        }
        return palettes[paletteRow][col]
    }

    /// Exact `0x10189ea94` (vtable +0x58): GetBrightPaletteColor() -> sampleColorMap(minCol: 20).
    func getBrightPaletteColor() -> SIMD3<Float> {
        sampleColorMap(minCol: 20) // 0x10189ea94 (mov w1, #0x14)
    }

    /// Exact `0x10189ec50` (vtable +0x68): GetFullPaletteColor() -> sampleColorMap(minCol: 0).
    func getFullPaletteColor() -> SIMD3<Float> {
        sampleColorMap(minCol: 0) // 0x10189ec50 (mov w1, #0x0)
    }

    /// Exact `0x10189ebc0` (vtable +0x60): GetRandomRGBColor() -> rand(0..255) / 255.0.
    func getRandomRGBColor() -> SIMD3<Float> {
        let r = Float(randInt(0, 255)) * 0.0039215689 // 0x10189ec30 (0x3b808081)
        let g = Float(randInt(0, 255)) * 0.0039215689
        let b = Float(randInt(0, 255)) * 0.0039215689
        return SIMD3<Float>(r, g, b)
    }

    /// Exact `0x10189ea9c` direct lookup by column (used by Nebula/Particles).
    func getColor(col: Int) -> SIMD3<Float> {
        let c = max(0, min(99, col))
        if paletteRow < 0 || paletteRow >= palettes.count {
            return SIMD3<Float>(0, 0, 0)
        }
        return palettes[paletteRow][c]
    }

    func getRandomPaletteColor(minCol: Int = 20) -> SIMD3<Float> {
        sampleColorMap(minCol: minCol)
    }

    /// Exact `0x10189e998` (`ColorControl::SetTargetBackgroundColor`):
    ///   if mode.fullBrightBg (flag[0]):
    ///       targetBg = getRandomRGBColor()
    ///   else:
    ///       c = mode.paletteBg (flag[14]) ? getFullPaletteColor() : getRandomRGBColor()
    ///       targetBg = c * 0.30000001 (0x3e99999a @ 0x10189ea74)
    func setTargetBackgroundColor() {
        if currentMode.fullBrightBg { // 0x10189e9f8
            targetBgColor = getRandomRGBColor() // 0x10189ea08
        } else {
            let c = currentMode.paletteBg ? getFullPaletteColor() : getRandomRGBColor() // 0x10189ea48..0x10189ea6c
            targetBgColor = c * 0.30000001 // 0x10189ea70..0x10189ea7c (0x3e99999a)
        }
    }

    /// Exact `0x10189e12c`: RandomizePalette() -> paletteRow = randInt(0, 99), update targetBg.
    func randomizePalette() {
        paletteRow = randInt(0, 99) // 0x10189e144..0x10189e150
        setTargetBackgroundColor()  // 0x10189e198
    }

    /// Exact `0x10189c86c .. 0x10189c8f4`: per-frame background color lerp.
    /// `curBg = clamp(curBg - (curBg - targetBg) * dt, 0.0, 1.0)`
    func updateBackground(dt: Float) {
        let next = currentBgColor - (currentBgColor - targetBgColor) * dt // 0x10189c87c..0x10189c888
        currentBgColor = simd_clamp(next, SIMD3<Float>(repeating: 0.0), SIMD3<Float>(repeating: 1.0)) // 0x10189c890..0x10189c898
    }

    /// Exact `0x10189f098`: NextMode(pov) — advances mode, randomizes palette/slowMo/flatShade.
    func nextMode(pov: POV? = nil, orbCount: Int = 3) {
        let inc = modeInitialized ? 1 : 0 // 0x10189f0bc..0x10189f0c4
        modeInitialized = true
        modeIndex = (modeIndex + inc) % modes.count // 0x10189f0dc..0x10189f0e4
        randomizePalette() // 0x10189f0ec

        // 0x10189f128..0x10189f148: slowMo with probability 0.34 (0x101b00c3c)
        if randRange(0.0, 1.0) < 0.34 { // 0x101b00c3c
            slowMo = true
            timeScale = 0.2 // 0x101a48c88
        } else {
            slowMo = false
            timeScale = 1.0
        }

        // 0x10189f174..0x10189f188: randomize mode.flatShade (flag[11]) with probability 0.34
        modes[modeIndex].flags[11] = (randRange(0.0, 1.0) < 0.34) ? 1 : 0 // 0x101b00c3c

        if let p = pov {
            if currentMode.useBlackOrbs { // 0x10189f18c..0x10189f194
                p.setDistanceRange(lo: 400.0, hi: 500.0, model: self, orbCount: orbCount) // 0x10189f25c..0x10189f278
            } else {
                p.resetRanges() // 0x10189f200
            }
        }
    }

    /// Manual palette advance (key 'p').
    func nextPalette() {
        paletteRow = (paletteRow + 1) % max(1, palettes.count)
        setTargetBackgroundColor()
    }

    /// Compatibility shim until CloneRenderer is updated in Phase 5.
    func update(dt: Float, beat: Float) {
        updateBackground(dt: dt)
    }
}
