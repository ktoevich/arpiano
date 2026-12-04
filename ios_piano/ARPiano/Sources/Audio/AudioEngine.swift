import Foundation
import AVFoundation

public enum InstrumentTimbre: String, CaseIterable, Identifiable {
    case grandPiano
    case electricPiano
    case warmSynth

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .grandPiano: return "Рояль"
        case .electricPiano: return "Электропиано"
        case .warmSynth: return "Синтезатор"
        }
    }
}

/// Low-latency polyphonic synthesizer built on AVAudioEngine + AVAudioSourceNode.
///
/// All voice state lives in a fixed pool guarded by a lock that is only ever held
/// for a few microseconds, so the render thread never allocates.
public final class AudioEngine {
    private static let maxVoices = 24

    private struct Voice {
        var active = false
        var midi = 0
        var order: UInt64 = 0
        var timbre: InstrumentTimbre = .grandPiano
        var gainL: Float = 0.0
        var gainR: Float = 0.0
        var phase = SIMD4<Float>(repeating: 0.0)
        var increment = SIMD4<Float>(repeating: 0.0)
        var amplitude = SIMD4<Float>(repeating: 0.0)
        var envelope = SIMD4<Float>(repeating: 1.0)
        var decay = SIMD4<Float>(repeating: 1.0)
        var attack: Float = 0.0
        var releasing = false
        var releaseGain: Float = 1.0
    }

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []

    private let lock = NSLock()
    // Everything below is guarded by `lock`.
    private var voices = [Voice](repeating: Voice(), count: AudioEngine.maxVoices)
    private var sampleRate: Float = 48_000.0
    private var currentTimbre: InstrumentTimbre = .grandPiano
    private var masterVolume: Float = 0.85
    private var noteCounter: UInt64 = 0

    public var timbre: InstrumentTimbre {
        get { lock.lock(); defer { lock.unlock() }; return currentTimbre }
        set { lock.lock(); currentTimbre = newValue; lock.unlock() }
    }

    public var volume: Float {
        get { lock.lock(); defer { lock.unlock() }; return masterVolume }
        set { lock.lock(); masterVolume = max(0.0, min(1.0, newValue)); lock.unlock() }
    }

    public init() {
        configureSession()
        buildGraph()
        registerObservers()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Setup

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // .playback keeps sound on with the silent switch; mixWithOthers lets you play along with music.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            print("AudioEngine: session setup failed: \(error.localizedDescription)")
        }
    }

    private func buildGraph() {
        if let old = sourceNode {
            engine.disconnectNodeOutput(old)
            engine.detach(old)
            sourceNode = nil
        }

        let hardwareRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let rate = hardwareRate > 0 ? hardwareRate : 48_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }

        lock.lock()
        sampleRate = Float(rate)
        for index in voices.indices { voices[index].active = false }
        lock.unlock()

        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            guard buffers.count > 0,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let right: UnsafeMutablePointer<Float>? = buffers.count > 1
                ? buffers[1].mData?.assumingMemoryBound(to: Float.self)
                : nil

            for frame in 0..<frames {
                left[frame] = 0.0
            }
            if let right = right {
                for frame in 0..<frames {
                    right[frame] = 0.0
                }
            }

            self?.render(left: left, right: right, frames: frames)
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        sourceNode = node
        startEngine()
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            print("AudioEngine: failed to start: \(error.localizedDescription)")
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default

        // Route / sample-rate change (headphones plugged in, AirPods connected…).
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.buildGraph()
        })

        // Phone call, Siri, alarm…
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .ended {
                self?.resume()
            }
        })
    }

    /// Makes sure the engine is running (call when the app becomes active again).
    public func resume() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("AudioEngine: could not reactivate session: \(error.localizedDescription)")
        }
        startEngine()
    }

    // MARK: - Notes

    public func noteOn(midiNote: Int, frequency: Float, velocity: Float = 0.8) {
        if !engine.isRunning {
            startEngine()
        }

        lock.lock()
        defer { lock.unlock() }

        // Re-striking a sounding key: fade the old voice out instead of cutting it (no click).
        for index in voices.indices where voices[index].active && voices[index].midi == midiNote {
            voices[index].releasing = true
        }

        // First free voice, otherwise steal the oldest one.
        var slot = 0
        var oldest = UInt64.max
        for index in voices.indices {
            if !voices[index].active {
                slot = index
                break
            }
            if voices[index].order < oldest {
                oldest = voices[index].order
                slot = index
            }
        }

        noteCounter += 1
        let rate = sampleRate
        let omega = 2.0 * Float.pi * frequency / rate
        let nyquistLimit = rate * 0.45

        var voice = Voice()
        voice.active = true
        voice.midi = midiNote
        voice.order = noteCounter
        voice.timbre = currentTimbre

        let clamped = max(0.0, min(1.0, velocity))
        let gain = 0.25 + 0.75 * clamped * clamped
        let pan = max(-0.7, min(0.7, Float(midiNote - 66) / 30.0))
        voice.gainL = gain * (0.5 * (1.0 - pan)).squareRoot()
        voice.gainR = gain * (0.5 * (1.0 + pan)).squareRoot()

        // Higher notes ring shorter, like real strings.
        let pitchFactor = max(0.0, min(1.0, Float(midiNote - 36) / 60.0))

        let ratios: SIMD4<Float>
        let rates: SIMD4<Float> // decay per second for each partial

        switch currentTimbre {
        case .grandPiano:
            // Slightly inharmonic partials, upper ones dying faster.
            ratios = SIMD4<Float>(1.0, 2.002, 3.006, 4.012)
            voice.amplitude = SIMD4<Float>(0.60, 0.30, 0.14, 0.08)
            let base = 1.2 + 2.6 * pitchFactor
            rates = SIMD4<Float>(base, base * 1.7, base * 2.6, base * 3.8)

        case .electricPiano:
            // FM pair: partial 0 = carrier, partial 1 = modulator (amplitude = FM index),
            // partial 2 = soft octave.
            let modRatio: Float = frequency * 7.0 < nyquistLimit ? 7.0 : 1.0
            ratios = SIMD4<Float>(1.0, modRatio, 2.0, 0.0)
            voice.amplitude = SIMD4<Float>(0.75, 0.9, 0.18, 0.0)
            let base = 1.8 + 1.6 * pitchFactor
            rates = SIMD4<Float>(base, 9.0, base * 1.5, 1.0)

        case .warmSynth:
            // Two detuned oscillators + sub + a touch of octave.
            ratios = SIMD4<Float>(0.997, 1.003, 0.5, 2.0)
            voice.amplitude = SIMD4<Float>(0.42, 0.42, 0.25, 0.08)
            let base = 1.0 + 1.0 * pitchFactor
            rates = SIMD4<Float>(base, base, base, base * 2.0)
        }

        for i in 0..<4 {
            if frequency * ratios[i] > nyquistLimit {
                voice.amplitude[i] = 0.0 // would alias
            }
            voice.increment[i] = omega * ratios[i]
            voice.decay[i] = Float(exp(Double(-rates[i] / rate)))
        }

        voices[slot] = voice
    }

    public func noteOff(midiNote: Int) {
        lock.lock()
        defer { lock.unlock() }
        for index in voices.indices where voices[index].active && voices[index].midi == midiNote {
            voices[index].releasing = true
        }
    }

    public func stopAllNotes() {
        lock.lock()
        defer { lock.unlock() }
        for index in voices.indices where voices[index].active {
            voices[index].releasing = true
        }
    }

    // MARK: - Render (audio thread)

    private func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        lock.lock()
        defer { lock.unlock() }

        let rate = sampleRate
        let twoPi = 2.0 * Float.pi
        let attackStep = 1.0 / (0.004 * rate)                       // 4 ms fade-in
        let releaseStep = Float(exp(Double(-1.0 / (0.09 * rate))))   // ~90 ms release
        let master = masterVolume * 0.6
        var anyActive = false

        for index in voices.indices where voices[index].active {
            anyActive = true
            var voice = voices[index]

            for frame in 0..<frames {
                var sample: Float
                let env = voice.envelope
                let amp = voice.amplitude

                if voice.timbre == .electricPiano {
                    let modulation = amp[1] * env[1] * sin(voice.phase[1])
                    sample = amp[0] * env[0] * sin(voice.phase[0] + modulation)
                    sample += amp[2] * env[2] * sin(voice.phase[2])
                } else {
                    sample = amp[0] * env[0] * sin(voice.phase[0])
                    sample += amp[1] * env[1] * sin(voice.phase[1])
                    sample += amp[2] * env[2] * sin(voice.phase[2])
                    sample += amp[3] * env[3] * sin(voice.phase[3])
                }

                if voice.attack < 1.0 {
                    sample *= voice.attack
                    voice.attack = min(1.0, voice.attack + attackStep)
                }
                if voice.releasing {
                    sample *= voice.releaseGain
                    voice.releaseGain *= releaseStep
                }

                left[frame] += sample * voice.gainL
                if let right = right {
                    right[frame] += sample * voice.gainR
                }

                voice.phase += voice.increment
                for i in 0..<4 where voice.phase[i] > twoPi {
                    voice.phase[i] -= twoPi
                }
                voice.envelope *= voice.decay

                if voice.releaseGain < 0.0008 || voice.envelope[0] < 0.0004 {
                    voice.active = false
                    break
                }
            }

            voices[index] = voice
        }

        guard anyActive else { return }

        // Master gain + soft limiter so big chords never clip harshly.
        for frame in 0..<frames {
            left[frame] = tanh(left[frame] * master)
        }
        if let right = right {
            for frame in 0..<frames {
                right[frame] = tanh(right[frame] * master)
            }
        }
    }
}
