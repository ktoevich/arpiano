import Foundation
import AVFoundation
import AudioToolbox

public enum InstrumentTimbre: String, CaseIterable, Identifiable {
    case grandPiano = "Grand Piano"
    case electricPiano = "Electric Piano"
    case warmSynth = "Warm Synth"
    
    public var id: String { rawValue }
}

/// Ultra-low latency polyphonic audio engine built on AVAudioEngine and AVAudioSourceNode.
public final class AudioEngine: ObservableObject {
    @Published public var currentTimbre: InstrumentTimbre = .grandPiano
    @Published public var masterVolume: Float = 0.85
    
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    
    // Polyphonic active voice state
    private struct ActiveVoice {
        let midiNote: Int
        let frequency: Float
        var velocity: Float
        var phase: Float
        var fmPhase: Float
        var sampleCount: UInt64
        var isReleasing: Bool
        var releaseProgress: Float
    }
    
    private let sampleRate: Double = 44100.0
    private var voices: [Int: ActiveVoice] = [:]
    private let voiceLock = NSLock()
    
    public init() {
        configureAudioSession()
        setupEngine()
    }
    
    private func configureAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .measurement, options: [.mixWithOthers])
            // Set hardware buffer duration to ~5.8ms for low latency
            try session.setPreferredIOBufferDuration(0.0058)
            try session.setPreferredSampleRate(sampleRate)
            try session.setActive(true)
        } catch {
            print("AudioEngine: Session setup error: \(error.localizedDescription)")
        }
        #endif
    }
    
    private func setupEngine() {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        
        sourceNode = AVAudioSourceNode { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let leftPtr = ablPointer[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightPtr = ablPointer[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            
            // Clear buffer
            for i in 0..<Int(frameCount) {
                leftPtr[i] = 0.0
                rightPtr[i] = 0.0
            }
            
            self.renderAudio(left: leftPtr, right: rightPtr, frameCount: Int(frameCount))
            return noErr
        }
        
        guard let sourceNode = sourceNode else { return }
        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)
        
        do {
            try engine.start()
        } catch {
            print("AudioEngine: Failed to start AVAudioEngine: \(error.localizedDescription)")
        }
    }
    
    private func renderAudio(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        
        if voices.isEmpty { return }
        
        let dt = Float(1.0 / sampleRate)
        let twoPi = Float.pi * 2.0
        let timbre = self.currentTimbre
        let vol = self.masterVolume
        
        var finishedVoices: [Int] = []
        
        for (midi, var voice) in voices {
            let freq = voice.frequency
            let pan = max(-0.8, min(0.8, (Float(midi - 60) / 24.0))) // Stereo spread
            let leftGain = sqrt(0.5 * (1.0 - pan)) * voice.velocity * vol
            let rightGain = sqrt(0.5 * (1.0 + pan)) * voice.velocity * vol
            
            for frame in 0..<frameCount {
                let t = Float(voice.sampleCount) * dt
                var sample: Float = 0.0
                
                switch timbre {
                case .electricPiano:
                    // FM Electric Piano: Carrier + Modulator + Tremolo
                    let env = exp(-t * 2.5)
                    let modEnv = exp(-t * 12.0)
                    let mod = 1.3 * modEnv * sin(voice.fmPhase)
                    sample = 0.75 * env * sin(voice.phase + 0.3 * mod)
                    sample += 0.2 * exp(-t * 3.5) * sin(voice.phase * 2.0)
                    voice.fmPhase += freq * 7.0 * twoPi * dt
                    if voice.fmPhase > twoPi { voice.fmPhase -= twoPi }
                    
                case .warmSynth:
                    // Detuned Dual Oscillator + Sub
                    let env = exp(-t * 1.5)
                    let osc1 = sin(voice.phase * 0.997)
                    let osc2 = sin(voice.phase * 1.003)
                    let sub = 0.25 * sin(voice.phase * 0.5)
                    sample = (0.45 * (osc1 + osc2) + sub) * env
                    
                case .grandPiano:
                    // Grand Piano: Harmonics with inharmonicity + hammer strike
                    let decayRate = 1.8 + max(0.0, (freq - 261.63) / 440.0) * 1.5
                    let env1 = exp(-t * decayRate)
                    let env2 = exp(-t * decayRate * 1.6)
                    let env3 = exp(-t * decayRate * 2.4)
                    let env4 = exp(-t * decayRate * 3.5)
                    
                    sample = 0.55 * env1 * sin(voice.phase)
                    sample += 0.28 * env2 * sin(voice.phase * 2.001)
                    sample += 0.14 * env3 * sin(voice.phase * 3.003)
                    sample += 0.06 * env4 * sin(voice.phase * 4.006)
                    
                    // Hammer strike transient (< 15ms)
                    if t < 0.015 {
                        let hammer = (1.0 - t / 0.015) * 0.25 * sin(voice.phase * 6.0)
                        sample += hammer
                    }
                }
                
                // Release fade-out
                if voice.isReleasing {
                    let releaseGain = max(0.0, 1.0 - voice.releaseProgress)
                    sample *= releaseGain
                    voice.releaseProgress += dt / 0.18 // ~180ms smooth release
                    if voice.releaseProgress >= 1.0 {
                        finishedVoices.append(midi)
                        break
                    }
                }
                
                left[frame] += sample * leftGain
                right[frame] += sample * rightGain
                
                voice.phase += freq * twoPi * dt
                if voice.phase > twoPi { voice.phase -= twoPi }
                voice.sampleCount += 1
            }
            
            voices[midi] = voice
        }
        
        for midi in finishedVoices {
            voices.removeValue(forKey: midi)
        }
    }
    
    public func noteOn(midiNote: Int, frequency: Float, velocity: Float = 0.8) {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        
        let clampedVel = max(0.2, min(1.0, velocity))
        voices[midiNote] = ActiveVoice(
            midiNote: midiNote,
            frequency: frequency,
            velocity: clampedVel,
            phase: 0.0,
            fmPhase: 0.0,
            sampleCount: 0,
            isReleasing: false,
            releaseProgress: 0.0
        )
    }
    
    public func noteOff(midiNote: Int) {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        
        if var voice = voices[midiNote] {
            voice.isReleasing = true
            voices[midiNote] = voice
        }
    }
    
    public func stopAllNotes() {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        voices.removeAll()
    }
}
