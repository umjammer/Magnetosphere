import Foundation
import simd

/// 1:1 port of Music.app's `Sounds` struct (size 0x860 = 2144 bytes, allocated at 0x10189bcac)
/// and its inlined per-frame spectrum/beat/auto-sensitivity update in
/// `MagnetosphereVisualizer::Render` (0x10189c77c .. 0x10189d038).
///
/// Scope boundary: raw 256-bin FFT spectrum input comes from standalone `AudioEngine.swift`
/// (converted to Music.app's 0..255 stereo spectrum scale), while all smoothing, sensitivity,
/// 6-band energy averaging, and beat-trigger logic below is a literal 1:1 port from arm64e.
final class Sounds {

    /// Exact 32-byte `SoundBand` struct allocated at 0x10189bd18..0x10189bd50:
    ///   +0x00: id (Int32, 0..5)
    ///   +0x04: loBin (UInt8)
    ///   +0x05: hiBin (UInt8)
    ///   +0x08: threshold (Float)
    ///   +0x0c: currentValue (Float)
    ///   +0x10: framesSinceBeat (Int32)
    ///   +0x18: lastBeatTimeMs (Double)
    final class Band {
        let id: Int
        let loBin: Int
        let hiBin: Int
        var threshold: Float = 0.0
        var currentValue: Float = 0.0
        var framesSinceBeat: Int32 = 0
        var lastBeatTimeMs: Double = 0.0

        init(id: Int, loBin: Int, hiBin: Int, initialTimeMs: Double) {
            self.id = id
            self.loBin = loBin
            self.hiBin = hiBin
            self.lastBeatTimeMs = initialTimeMs
        }
    }

    /// Events emitted by `Sounds::update` (exact branches at 0x10189ca0c..0x10189d030).
    struct BeatEvents {
        var energySpike: Bool = false       // avgEnergy > peakEnergy * 3.0 (0x10189c9f4..0x10189ca10)
        var band0Beat: Bool = false         // 0x10189cf74 (low bass 0..8)
        var band1Beat: Bool = false         // 0x10189cd78 (upper bass 8..16)
        var band2Beat: Bool = false         // 0x10189ce38 (low mid 16..32)
        var band3Beat: Bool = false         // 0x10189cf24 (mid 32..64)
        var band4Beat: Bool = false         // 0x10189cd14 (high mid 64..128)
        var band5Beat: Bool = false         // band 5 (128..255)
    }

    // [sounds + 0x00] baseSensitivity = 0.4, [sounds + 0x04] sensitivity = 0.4 (0x10189bcc0: 0x3ecccccd)
    var baseSensitivity: Float = 0.4 // 0x10189bcc0 (0x3ecccccd)
    var sensitivity: Float = 0.4     // 0x10189bcc0 (0x3ecccccd)

    // [sounds + 0x08] rolling average energy over up to 256 frames (0x10189cb24..0x10189cb38)
    var averageEnergy: Float = 0.0

    // [sounds + 0x0c .. 0x40b] 256 float spectrum bins in [0.0 .. 256.0] (0x10189c78c..0x10189c834)
    var spectrum = [Float](repeating: 0.0, count: 256)

    // [sounds + 0x40c .. 0x80b] 256-frame ring buffer of frame avgEnergy (0x10189cb08..0x10189cb44)
    private var energyHistory = [Float](repeating: 0.0, count: 256)

    // [sounds + 0x80c] peakEnergy (decays toward 10.0 at rate dt: 0x10189cadc..0x10189caec)
    var peakEnergy: Float = 0.0

    // [sounds + 0x810] running sum of energyHistory (0x10189caf0..0x10189cb20)
    private var energySum: Float = 0.0

    // [sounds + 0x814] lowThreshold = 20.0, [sounds + 0x818] highThreshold = 20.0 (0x10189bce0: 0x41a00000)
    let lowThreshold: Float = 20.0  // 0x10189bce0 (0x41a00000)
    let highThreshold: Float = 20.0 // 0x10189bce4 (0x41a00000)

    // [sounds + 0x820 .. 0x84f] 6 frequency bands with boundaries [0, 8, 16, 32, 64, 128, 255]
    // Exact bytes from 0x101b00c08 ([0, 8, 16, 32]) + 0x10189bcf8 (0x8040 -> 64, 128) + 0x10189bd00 (0xff -> 255)
    let bands: [Band]

    // [sounds + 0x858] total frame counter (0x10189cafc..0x10189cb4c)
    var frameCount: UInt64 = 0

    // Current frame average energy (s9 at 0x10189c9ec)
    var currentEnergy: Float = 0.0

    init(initialTimeMs: Double = 0.0) {
        let edges: [Int] = [0, 8, 16, 32, 64, 128, 255] // 0x10189bcec..0x10189bd04
        var list = [Band]()
        list.reserveCapacity(6)
        for i in 0..<6 {
            list.append(Band(id: i, loBin: edges[i], hiBin: edges[i + 1], initialTimeMs: initialTimeMs))
        }
        self.bands = list
    }

    /// Exact `0x10189c77c .. 0x10189c838`: ingest 256-bin spectrum (0..255), subtract min across
    /// all 256 bins (`uminv.16b`), and clamp each bin to `[0.0 .. 256.0]` (`0x43800000`).
    func ingestSpectrum(_ raw256: [Float]) {
        let n = min(256, raw256.count)
        var minVal: Float = 255.0 // 0x10189c798 (movi.2d v0, #0xff..)
        for i in 0..<n {
            let v = max(0.0, min(255.0, raw256[i]))
            spectrum[i] = v
            if v < minVal { minVal = v }
        }
        if n < 256 {
            for i in n..<256 { spectrum[i] = 0.0 }
            minVal = 0.0
        }
        // 0x10189c810..0x10189c834: subtract minVal, clamp [0.0, 256.0]
        for i in 0..<256 {
            spectrum[i] = min(256.0, max(0.0, spectrum[i] - minVal)) // 0x10189c810 (0x43800000)
        }
    }

    /// Exact `0x10189ec78`: GetSpectrumBin(index) -> min(256.0, spectrum[index] * sensitivity).
    func getSpectrumValue(_ bin: Int) -> Float {
        let idx = max(0, min(255, bin))
        let scaled = spectrum[idx] * sensitivity // 0x10189ec88
        return min(256.0, scaled)                // 0x10189ec8c..0x10189ec98 (0x43800000)
    }

    /// Exact `0x10189c978 .. 0x10189d038`: per-frame energy, peak decay, auto-sensitivity,
    /// and 6-band beat detection.
    func update(dt: Float, timeSec: Double, frozen: Bool) -> BeatEvents {
        var events = BeatEvents()
        guard !frozen else { return events }

        // 0x10189c9a8..0x10189c9ec: average of clamp(spectrum[i] * sensitivity, 0, 256) / 256
        var total: Float = 0.0
        for i in 0..<256 {
            let v = min(256.0, max(0.0, spectrum[i] * sensitivity)) // 0x10189c9ac..0x10189c9b4
            total += v
        }
        let avgEnergy = total * 0.00390625 // 0x10189c9e4 (0x3b800000 = 1/256)
        currentEnergy = avgEnergy

        // 0x10189c9f0..0x10189caec: energy spike check (avgEnergy > peakEnergy * 3.0)
        if avgEnergy > peakEnergy * 3.0 { // 0x10189c9f4 (fmov s1, #3.0)
            peakEnergy = avgEnergy // 0x10189ca10
            events.energySpike = true
        } else {
            // 0x10189cadc..0x10189caec: peakEnergy -= (peakEnergy - 10.0) * dt
            peakEnergy = peakEnergy - (peakEnergy - 10.0) * dt // 0x10189cadc (fmov s1, #-10.0)
        }

        // 0x10189caf0..0x10189cb4c: 256-frame rolling average
        energySum += avgEnergy
        let ringIdx = Int(frameCount & 0xff)
        if frameCount >= 256 { // 0x10189cb00 (cmp x8, #0x100)
            energySum -= energyHistory[ringIdx]
            averageEnergy = energySum * 0.00390625 // 0x10189cb14 (0x3b800000 = 1/256)
        } else {
            if frameCount > 0 {
                averageEnergy = energySum / Float(frameCount) // 0x10189cb30..0x10189cb34
            } else {
                averageEnergy = energySum
            }
        }
        energyHistory[ringIdx] = avgEnergy
        frameCount += 1

        // 0x10189cb50..0x10189cba8: auto-sensitivity adjustment
        if averageEnergy < lowThreshold {
            if sensitivity < 3.9949999 { // 0x101b00c38
                sensitivity += 0.0049999999 // 0x101aeb0e8
            }
        } else if averageEnergy > highThreshold {
            if sensitivity >= 0.245 { // 0x101b00c34
                sensitivity += -0.0049999999 // 0x101aeb228
            }
        }

        // 0x10189cbac..0x10189d038: 6-band beat detector
        let timeMs = timeSec * 1000.0 // 0x10189cbb4 (0x101a307e0 = 1000.0)
        for band in bands {
            let prevFrames = band.framesSinceBeat
            band.framesSinceBeat = prevFrames &+ 1 // 0x10189cbfc

            // 0x10189cc04..0x10189ccb4: compute band average over (hiBin - loBin) aligned to 4
            let span = band.hiBin - band.loBin
            let count = (span + 3) & ~3 // 0x10189cc10, 0x10189cca8
            var sum: Float = 0.0
            if sensitivity > 1.0 { // 0x10189cc24
                for i in 0..<count {
                    let idx = min(255, band.loBin + i)
                    sum += min(256.0, max(0.0, spectrum[idx] * sensitivity)) // 0x10189cc40..0x10189cc4c
                }
            } else {
                for i in 0..<count {
                    let idx = min(255, band.loBin + i)
                    sum += spectrum[idx] // 0x10189cc80
                }
                sum *= sensitivity // 0x10189cca4
            }
            let val = count > 0 ? (sum / Float(count)) : 0.0 // 0x10189ccb0
            band.currentValue = val

            // 0x10189ccb8..0x10189cce4: beat trigger check
            // val > band.threshold && val > float(16 - 2 * band.id) && (timeMs - lastBeatTimeMs) > 1000.0
            let minFloor = Float(16 - 2 * band.id) // 0x10189cbec (w25=16), 0x10189ccc8
            if val > band.threshold && val > minFloor && (timeMs - band.lastBeatTimeMs) > 1000.0 {
                band.threshold = val
                band.lastBeatTimeMs = timeMs
                band.framesSinceBeat = 0 // 0x10189d02c
                switch band.id {
                case 0: events.band0Beat = true
                case 1: events.band1Beat = true
                case 2: events.band2Beat = true
                case 3: events.band3Beat = true
                case 4: events.band4Beat = true
                default: events.band5Beat = true
                }
            } else {
                // 0x10189cd60..0x10189cd70: after 25 frames without beat, decay threshold *= 0.99
                if prevFrames >= 25 { // 0x10189cd60 (cmp w8, #0x19)
                    band.threshold *= 0.99000001 // 0x101aeb164
                }
            }
        }

        return events
    }

    /// Manual sensitivity adjustment (+/- keys @ 0x10189dd98, clamped [0.25 .. 4.0]).
    func adjustSensitivity(delta: Float) {
        sensitivity = max(0.25, min(4.0, sensitivity + delta)) // 0x10189dd98
    }
}
