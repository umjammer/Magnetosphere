import AVFoundation

/// Audio source (file looping or microphone) + 60 Hz analysis.
/// Exposes smoothed bands and a beat envelope to the visualizer.
final class AudioEngine {

    struct Bands {
        var bass: Float = 0     // 20–160 Hz
        var lowMid: Float = 0   // 160–500 Hz      (Music's "500 hertz" crossover)
        var mid: Float = 0      // 500–2k Hz
        var high: Float = 0     // 2k–6k Hz
        var treble: Float = 0   // 6k–16k Hz
        var level: Float = 0    // overall
        var spectrum: [Float]   // 64 log-spaced bands, 20 Hz .. 20 kHz
        var raw256: [Float]     // 256 linear FFT bins in [0..255] for Music.app Sounds::ingestSpectrum
        var beatEnv: Float = 0  // 1.0 at beat, decays
        static let zero = Bands(
            spectrum: [Float](repeating: 0, count: 64),
            raw256: [Float](repeating: 0, count: 256)
        )
    }

    private(set) var bands = Bands.zero
    private(set) var sampleRate: Float = 44_100

    // ring buffer of mono samples
    private let ringCapacity = 8192
    private var ring = [Float](repeating: 0, count: 8192)
    private var writeIndex = 0
    private var ringsFilled = false

    // analysis state
    private let fftSize = 1024
    private var hann: [Float]
    private var prevBands = [Float](repeating: 0, count: 64)
    private var avgEnergy: Float = 1e-6
    private var avgFlux: Float = 1e-6
    private var lastBeatTime: TimeInterval = 0
    private var lastUpdate = Date()

    // playback graph (file mode)
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var currentFile: AVAudioFile?
    private var isMic = false
    var volume: Float = 0.8 { didSet { player?.volume = volume } }

    enum Source { case mic, file(URL) }

    init(source: Source) {
        // Hann window
        hann = [Float](repeating: 0, count: fftSize)
        for i in 0..<fftSize {
            hann[i] = 0.5 - 0.5 * cos(2 * Float.pi * Float(i) / Float(fftSize - 1))
        }
        bands.spectrum = [Float](repeating: 0, count: 64)
        bands.raw256 = [Float](repeating: 0, count: 256)
        start(source)
    }

    func start(_ source: Source) {
        stop()
        let eng = AVAudioEngine()
        engine = eng
        switch source {
        case .mic:
            isMic = true
            let input = eng.inputNode
            let fmt = input.inputFormat(forBus: 0)
            guard fmt.channelCount > 0 else {
                NSLog("AudioEngine: no audio input device; falling back to silence")
                engine = nil
                return
            }
            sampleRate = Float(max(fmt.sampleRate, 1))
            input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
                self?.ingest(buf)
            }
            try? eng.start()
        case .file(let url):
            isMic = false
            do {
                let file = try AVAudioFile(forReading: url)
                currentFile = file
                sampleRate = Float(file.processingFormat.sampleRate)
                let node = AVAudioPlayerNode()
                player = node
                eng.attach(node)
                eng.connect(node, to: eng.mainMixerNode, format: file.processingFormat)
                eng.mainMixerNode.outputVolume = volume
                eng.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
                    self?.ingest(buf)
                }
                try eng.start()
                node.play()
                scheduleFileLooping()
            } catch {
                NSLog("AudioEngine: cannot play \(url.lastPathComponent): \(error)")
            }
        }
    }

    private func scheduleFileLooping() {
        // re-schedule on the completion callback: fires when the queued
        // audio is consumed, giving a seamless loop
        guard let p = player, let f = currentFile else { return }
        p.scheduleFile(f, at: nil) { [weak self] in
            DispatchQueue.main.async { self?.scheduleFileLooping() }
        }
    }

    func stop() {
        if isMic, let eng = engine { eng.inputNode.removeTap(onBus: 0) }
        engine?.mainMixerNode.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        engine = nil; player = nil; currentFile = nil
    }

    func togglePause() {
        guard !isMic, let p = player, let eng = engine else { return }
        if p.isPlaying {
            p.pause()
            eng.pause()
        } else {
            try? eng.start()
            p.play()
        }
    }

    /// Append a channel buffer downmixed to mono.
    private func ingest(_ buf: AVAudioPCMBuffer) {
        guard let data = buf.floatChannelData else { return }
        let ch = Int(buf.format.channelCount)
        let n = Int(buf.frameLength)
        guard n > 0, ch > 0 else { return }
        var w = writeIndex
        for i in 0..<n {
            var s: Float = 0
            for c in 0..<ch { s += data[c][i] }
            ring[w] = s / Float(ch)
            w += 1
            if w >= ringCapacity { w = 0; ringsFilled = true }
        }
        writeIndex = w
    }

    /// Feed synthetic energy for headless snapshot rendering.
    func injectDemoFrame(frame: Int) {
        let rate = 44_100.0
        let sr = Int(rate / 60)
        let beatLen = Int(rate * 0.5)
        var w = writeIndex
        for i in 0..<sr {
            let t = Double(i) / rate
            let phaseInBar = Double((frame * sr + i) % beatLen) / rate
            var s = 0.0
            // three-note chord that changes each beat
            let roots = [110.0, 146.83, 98.0, 130.81]
            let root = roots[frame % 4]
            s += 0.25 * sin(2 * Double.pi * root * t) * exp(-3.0 * phaseInBar)
            s += 0.12 * sin(2 * Double.pi * root * 2.01 * t)
            s += 0.06 * sin(2 * Double.pi * root * 4.03 * t)
            // kick transient at each beat
            if phaseInBar < 0.05 { s += 0.9 * sin(2 * Double.pi * 62 * t) * exp(-40 * phaseInBar) }
            // hi-hat noise burst off-beat
            if phaseInBar > 0.24 && phaseInBar < 0.27 {
                s += Double(Float.random(in: -0.08...0.08)) * exp(-20 * (phaseInBar - 0.24))
            }
            ring[w] = Float(s)
            w += 1
            if w >= ringCapacity { w = 0; ringsFilled = true }
        }
        writeIndex = w
    }

    /// Called each display frame: FFT the freshest window, update smoothed bands.
    func update() {
        let now = Date()
        let dt = Float(now.timeIntervalSince(lastUpdate))
        lastUpdate = now

        guard ringsFilled else { decay(dt); return }
        // latest fftSize samples
        var win = [Float](repeating: 0, count: fftSize)
        let end = writeIndex == 0 ? ringCapacity : writeIndex
        for i in 0..<fftSize {
            let idx = (end - fftSize + i + ringCapacity) % ringCapacity
            win[i] = ring[idx] * hann[i]
        }
        let mag = fftMagnitudes(win)  // fftSize/2 bins, linear power

        let nyq = sampleRate * 0.5
        let nBands = 64
        let fMin = 20.0, fMax = min(20_000.0, Double(nyq))
        var cur = [Float](repeating: 0, count: nBands)
        var total: Float = 0
        for b in 0..<nBands {
            let lo = fMin * pow(fMax / fMin, Double(b) / Double(nBands))
            let hi = fMin * pow(fMax / fMin, Double(b + 1) / Double(nBands))
            var s: Float = 0
            let kLo = max(1, Int((Double(mag.count - 1) * lo / Double(nyq)).rounded()))
            let kHi = min(mag.count - 1, Int((Double(mag.count - 1) * hi / Double(nyq)).rounded()))
            if kHi >= kLo { for k in kLo...kHi { s += mag[k] } }
            s /= Float(max(1, kHi - kLo + 1))
            cur[b] = s
            total += s
        }

        avgEnergy = avgEnergy * 0.995 + total * 0.005
        let norm = 1.0 / (avgEnergy * 0.65 + 1e-7)   // more headroom, less clipping

        // spectral flux → beat
        var flux: Float = 0
        for b in 0..<nBands { flux += max(0, cur[b] - prevBands[b]) * norm }
        prevBands = cur
        avgFlux = avgFlux * 0.98 + flux * 0.02
        let beatNow = now.timeIntervalSinceReferenceDate
        var newBeat = false
        if flux > avgFlux * 1.8 && flux > 1.0 && beatNow - lastBeatTime > 0.16 {
            lastBeatTime = beatNow
            newBeat = true
        }
        let decayRate: Float = newBeat ? 1 : 0
        let env = max(bands.beatEnv * (1 - 3.2 * dt), decayRate == 1 ? 1 : 0)

        func band(_ loHz: Double, _ hiHz: Double) -> Float {
            var s: Float = 0
            for b in 0..<nBands {
                let f = fMin * pow(fMax / fMin, (Double(b) + 0.5) / Double(nBands))
                if f >= loHz && f < hiHz { s += cur[b] }
            }
            return min(1, s * norm * 0.7)
        }
        bands.bass   = bands.bass   * 0.7 + band(20, 160)   * 0.3
        bands.lowMid = bands.lowMid * 0.7 + band(160, 500)  * 0.3
        bands.mid    = bands.mid    * 0.7 + band(500, 2000) * 0.3
        bands.high   = bands.high   * 0.7 + band(2000, 6000) * 0.3
        bands.treble = bands.treble * 0.7 + band(6000, min(16000, fMax)) * 0.3
        bands.level  = bands.level  * 0.7 + min(1, total * norm * 0.35) * 0.3
        bands.beatEnv = env
        bands.spectrum = (0..<nBands).map { b in
            let v = cur[b] * norm
            return Float(min(1, log1p(Double(v) * 4) / log(5)))  // log compress
        }
        // Populate 256-bin linear spectrum in [0..255] for Sounds::ingestSpectrum (0x10189c77c)
        var raw256 = [Float](repeating: 0, count: 256)
        for k in 0..<256 {
            let k0 = min(mag.count - 1, k * 2)
            let k1 = min(mag.count - 1, k * 2 + 1)
            let pwr = sqrtf(max(0.0, (mag[k0] + mag[k1]) * 0.5))
            raw256[k] = min(255.0, log1pf(pwr * 4.0) * 48.0)
        }
        bands.raw256 = raw256
        if newBeat { bands.beatEnv = 1 }
    }

    private func decay(_ dt: Float) {
        let k = max(0, 1 - 2.5 * dt)
        bands.bass *= k; bands.lowMid *= k; bands.mid *= k
        bands.high *= k; bands.treble *= k; bands.level *= k
        bands.beatEnv = max(0, bands.beatEnv - 2.0 * dt)
        for i in 0..<bands.spectrum.count { bands.spectrum[i] *= k }
        for i in 0..<bands.raw256.count { bands.raw256[i] *= k }
    }

    // MARK: - radix-2 FFT (iterative, real input)

    private func fftMagnitudes(_ x: [Float]) -> [Float] {
        let n = x.count
        var re = x, im = [Float](repeating: 0, count: n)
        // bit reversal
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Float.pi / Float(len)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cwr: Float = 1, cwi: Float = 0
                for k in 0..<(len / 2) {
                    let ur = re[i + k], ui = im[i + k]
                    let vr = re[i + k + len / 2] * cwr - im[i + k + len / 2] * cwi
                    let vi = re[i + k + len / 2] * cwi + im[i + k + len / 2] * cwr
                    re[i + k] = ur + vr; im[i + k] = ui + vi
                    re[i + k + len / 2] = ur - vr; im[i + k + len / 2] = ui - vi
                    let nwr = cwr * wr - cwi * wi
                    cwi = cwr * wi + cwi * wr
                    cwr = nwr
                }
                i += len
            }
            len <<= 1
        }
        var mag = [Float](repeating: 0, count: n / 2)
        for k in 0..<(n / 2) {
            mag[k] = re[k] * re[k] + im[k] * im[k]
        }
        return mag
    }
}
