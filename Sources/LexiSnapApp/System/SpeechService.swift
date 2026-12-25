import AVFoundation
import Foundation

@MainActor
public final class SpeechService {
    private let synthesizer = AVSpeechSynthesizer()

    public init() {}

    public func speak(_ text: String, voiceLanguage: String? = nil, defaultEnglishVoice: String = "en-US", rate: Float = 0.48) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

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

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}
