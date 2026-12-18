import AVFoundation
import UIKit

/// Procedural zero-asset tactical SFX + CoreHaptics feedback engine (v2: cover ricochet, drone charge, plasma fire).
final class SoundHaptics {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var started = false

    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let notifFeedback = UINotificationFeedbackGenerator()

    init() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        self.format = fmt
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = 0.85
        configureAudioSession()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func ensureRunning() {
        guard !started else { return }
        do {
            try engine.start()
            player.play()
            started = true
        } catch {
            started = false
        }
    }

    func playShot(for weapon: WeaponType) {
        switch weapon {
        case .rifle:
            mediumImpact.impactOccurred(intensity: 0.85)
            playBuffer(makeGunshot(duration: 0.11, punchHz: 140, crackGain: 0.65))
        case .pistol:
            lightImpact.impactOccurred(intensity: 0.9)
            playBuffer(makeGunshot(duration: 0.09, punchHz: 210, crackGain: 0.55))
        case .shotgun:
            heavyImpact.impactOccurred(intensity: 1.0)
            playBuffer(makeGunshot(duration: 0.22, punchHz: 85, crackGain: 0.85))
        }
    }

    func playHit(headshot: Bool, killed: Bool) {
        if headshot || killed {
            notifFeedback.notificationOccurred(.success)
            playBuffer(makeTone(freqs: headshot ? [1280, 1920] : [880, 1180], duration: 0.11, gain: 0.45))
        } else {
            lightImpact.impactOccurred(intensity: 0.55)
            playBuffer(makeTone(freqs: [1050], duration: 0.045, gain: 0.35))
        }
    }

    func playCoverBlock() {
        lightImpact.impactOccurred(intensity: 0.75)
        playBuffer(makeRicochet(duration: 0.12))
    }

    func playDroneCharge() {
        playBuffer(makeSweep(startHz: 320, endHz: 940, duration: 0.28, gain: 0.24))
    }

    func playEnemyShot() {
        playBuffer(makeSweep(startHz: 1120, endHz: 240, duration: 0.14, gain: 0.34))
    }

    func playCoverTagged() {
        mediumImpact.impactOccurred(intensity: 0.7)
        playBuffer(makeTone(freqs: [640, 960], duration: 0.11, gain: 0.32))
    }

    func playReloadTick() {
        lightImpact.impactOccurred(intensity: 0.6)
        playBuffer(makeTone(freqs: [420, 620], duration: 0.07, gain: 0.28))
    }

    func playReloadDone() {
        mediumImpact.impactOccurred(intensity: 0.7)
        playBuffer(makeTone(freqs: [520, 820], duration: 0.09, gain: 0.32))
    }

    func playDamage() {
        heavyImpact.impactOccurred(intensity: 0.9)
        playBuffer(makeGunshot(duration: 0.16, punchHz: 68, crackGain: 0.35))
    }

    func playDeploy() {
        mediumImpact.impactOccurred(intensity: 0.6)
        playBuffer(makeTone(freqs: [440, 660, 880], duration: 0.18, gain: 0.3))
    }

    func playVictory() {
        notifFeedback.notificationOccurred(.success)
        playBuffer(makeTone(freqs: [523.25, 659.25, 783.99, 1046.5], duration: 0.36, gain: 0.35))
    }

    private func playBuffer(_ buffer: AVAudioPCMBuffer?) {
        guard let buffer else { return }
        ensureRunning()
        guard started else { return }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
    }

    private func makeGunshot(duration: Double, punchHz: Double, crackGain: Float) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let count = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buf.frameLength = count
        guard let data = buf.floatChannelData?[0] else { return nil }
        var state: UInt32 = 0x1234_5678
        for i in 0..<Int(count) {
            let t = Double(i) / sr
            let env = Float(exp(-t * (28.0 / max(0.08, duration * 2.5))))
            let body = Float(sin(2.0 * .pi * punchHz * exp(-t * 14.0) * t)) * Float(exp(-t * 22.0)) * 0.85
            state = state &* 0x0019_660D &+ 0x3C6E_F35F
            let noise = (Float(state & 0xFFFF) / 32768.0 - 1.0) * crackGain * env
            data[i] = max(-0.95, min(0.95, (body + noise) * 0.75))
        }
        return buf
    }

    private func makeRicochet(duration: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let count = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buf.frameLength = count
        guard let data = buf.floatChannelData?[0] else { return nil }
        for i in 0..<Int(count) {
            let t = Double(i) / sr
            let env = Float(exp(-t * 24.0))
            let freq = 1680.0 - 720.0 * (t / max(0.01, duration))
            let clang = Float(sin(2.0 * .pi * freq * t) + 0.45 * sin(2.0 * .pi * (freq * 1.47) * t))
            data[i] = max(-0.95, min(0.95, clang * env * 0.34))
        }
        return buf
    }

    private func makeSweep(startHz: Double, endHz: Double, duration: Double, gain: Float) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let count = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buf.frameLength = count
        guard let data = buf.floatChannelData?[0] else { return nil }
        var phase = 0.0
        for i in 0..<Int(count) {
            let frac = Double(i) / Double(max(1, Int(count) - 1))
            let hz = startHz + (endHz - startHz) * frac
            phase += 2.0 * .pi * hz / sr
            let env = Float(sin(frac * .pi))
            data[i] = max(-0.95, min(0.95, Float(sin(phase)) * env * gain))
        }
        return buf
    }

    private func makeTone(freqs: [Double], duration: Double, gain: Float) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let count = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buf.frameLength = count
        guard let data = buf.floatChannelData?[0] else { return nil }
        let seg = max(1, Int(count) / max(1, freqs.count))
        for i in 0..<Int(count) {
            let idx = min(freqs.count - 1, i / seg)
            let localT = Double(i % seg) / sr
            let localDur = Double(seg) / sr
            let env = Float(sin(min(1.0, localT / max(0.004, localDur)) * .pi))
            data[i] = Float(sin(2.0 * .pi * freqs[idx] * localT)) * env * gain
        }
        return buf
    }
}
