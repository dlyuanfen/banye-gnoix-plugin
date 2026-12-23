import Foundation
import AVFoundation

/// 听书：系统 TTS 先行。朗读当前章正文，可暂停/继续/停止。
@MainActor
final class BanyeTTS: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = BanyeTTS()
    @Published var isSpeaking = false
    @Published var isPaused = false
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(title: String, text: String) {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        // 分段朗读，避免单条 utterance 过长
        let chunks = stride(from: 0, to: body.count, by: 800).map { start -> String in
            let s = body.index(body.startIndex, offsetBy: start)
            let e = body.index(s, offsetBy: 800, limitedBy: body.endIndex) ?? body.endIndex
            return String(body[s..<e])
        }
        for (i, chunk) in chunks.enumerated() {
            let u = AVSpeechUtterance(string: i == 0 ? "\(title)。\(chunk)" : chunk)
            u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            u.rate = AVSpeechUtteranceDefaultSpeechRate
            synth.speak(u)
        }
        isSpeaking = true
        isPaused = false
    }

    func togglePause() {
        if synth.isPaused {
            synth.continueSpeaking(); isPaused = false
        } else if synth.isSpeaking {
            synth.pauseSpeaking(at: .word); isPaused = true
        }
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        isSpeaking = false
        isPaused = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !synthesizer.isSpeaking { isSpeaking = false; isPaused = false }
        }
    }
}
