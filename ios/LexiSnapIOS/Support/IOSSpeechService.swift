import AVFoundation
import Foundation

@MainActor
public final class IOSSpeechService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var audioSessionActive = false

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func speak(
        _ text: String,
        voiceLanguage: String? = nil,
        defaultEnglishVoice: String = "en-US",
        rate: Float = 0.48
    ) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        activateAudioSession()

        let resolvedLanguage: String
        if let explicit = voiceLanguage, !explicit.isEmpty {
            resolvedLanguage = explicit
        } else if Self.isPredominantlyChinese(cleaned) {
            resolvedLanguage = "zh-CN"
        } else {
            resolvedLanguage = defaultEnglishVoice
        }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: resolvedLanguage)
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = min(max(rate, 0.25), 0.65)
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        deactivateAudioSessionIfIdle()
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: [])
            audioSessionActive = true
        } catch {
            // Non-fatal: continue using default audio session
        }
    }

    private func deactivateAudioSessionIfIdle() {
        guard audioSessionActive, !synthesizer.isSpeaking else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor [weak self] in
            self?.deactivateAudioSessionIfIdle()
        }
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor [weak self] in
            self?.deactivateAudioSessionIfIdle()
        }
    }

    private static func isPredominantlyChinese(_ text: String) -> Bool {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                cjk += 1
            } else if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                latin += 1
            }
        }
        return cjk > 0 && cjk >= latin
    }
}
