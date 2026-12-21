import AVFAudio

/// A single pulse channel. A new cue cuts off the previous one, like a one-bit speaker.
actor DesktopDashSound {
    private let engine = AVAudioEngine()
    private let speaker = AVAudioPlayerNode()
    private let buffers: [DesktopDash.Sound: AVAudioPCMBuffer]
    private var stopped = false

    init?() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else { return nil }
        var clips = [DesktopDash.Sound: AVAudioPCMBuffer]()
        for cue in DesktopDash.Sound.allCases {
            let samples = Self.samples(for: cue, rate: format.sampleRate)
            let count = AVAudioFrameCount(samples.count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channel = buffer.floatChannelData?[0] else { return nil }
            buffer.frameLength = count
            channel.update(from: samples, count: samples.count)
            clips[cue] = buffer
        }
        buffers = clips
        engine.attach(speaker)
        engine.connect(speaker, to: engine.mainMixerNode, format: format)
    }

    // Starting the output device can block, particularly with wireless speakers.
    func prepare() {
        guard !stopped, !engine.isRunning, engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 else { return }
        try? engine.start()
    }

    func play(_ cue: DesktopDash.Sound) {
        prepare()
        guard !stopped, engine.isRunning, let buffer = buffers[cue] else { return }
        speaker.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !speaker.isPlaying { speaker.play() }
    }

    func stop() {
        stopped = true
        speaker.stop()
        engine.stop()
    }

    static func samples(for cue: DesktopDash.Sound, rate: Double) -> [Float] {
        let duration: Double = switch cue {
        case .jump: 0.16
        case .disk: 0.12
        case .crash: 0.36
        }
        let count = Int(duration * rate)
        var cycle = 0.0
        var noise: UInt16 = 1
        return (0..<count).map { frame in
            let t = Double(frame) / Double(count - 1)
            let frequency: Double = switch cue {
            case .jump: 240 + 48 * floor(t * 12)
            case .disk: t < 0.4 ? 988 : 1480
            case .crash: 65 + 325 * (1 - t) * (1 - t)
            }
            cycle += frequency / rate
            if cycle >= 1 {
                cycle -= 1
                let feedback = (noise ^ (noise >> 1)) & 1
                noise = (noise >> 1) | (feedback << 14)
            }
            let pulse = cycle < 0.35 ? 1.0 : -1.0
            let wave = cue == .crash ? 0.5 * pulse + (noise & 1 == 0 ? -0.5 : 0.5) : pulse
            let envelope = min(1, t * 40, (1 - t) * 12) * (1 - 0.6 * t)
            return Float((wave * envelope * 13).rounded() / 128)
        }
    }
}
