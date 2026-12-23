import Foundation
import AVFoundation

/// 听书源：链接模板型。模板占位符：
/// - `{{speakText}}` 正文（自动 URL 编码）
/// - `{{speakSpeed}}` 语速数值（百度 spd 档位 3~9，由倍速映射）
/// - `{{per}}` 百度发音人编号
struct TTSSource: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var template: String
    var builtin: Bool = false

    /// 预置百度听书源（用户提供的 tts.baidu.com 接口）
    static let baidu = TTSSource(
        id: "builtin.baidu",
        name: "百度听书",
        template: "https://tts.baidu.com/text2audio?per={{per}}&cuid=baidu_speech_demo&idx=1&cod=2&lan=zh&ctp=1&vol=9&aue=6&pdt=505&spd={{speakSpeed}}&_res_tag_=audio&tex={{speakText}}",
        builtin: true
    )
    /// 系统语音（无链接模板，走 AVSpeechSynthesizer）
    static let system = TTSSource(id: "builtin.system", name: "系统语音", template: "", builtin: true)
}

struct TTSVoice: Identifiable, Hashable {
    let name: String
    let per: Int
    var id: Int { per }
    static let baiduVoices: [TTSVoice] = [
        .init(name: "度小美", per: 0),
        .init(name: "度小宇", per: 1),
        .init(name: "度逍遥", per: 3),
        .init(name: "度丫丫", per: 4),
        .init(name: "度小雯", per: 100),
        .init(name: "度博文", per: 106)
    ]
}

/// 听书引擎：百度/自定义链接模板（AVPlayer 分段流式播放）+ 系统 TTS。
/// 可选发音人（百度 per）与倍速；退出阅读由 ReaderView 调 stop()。
@MainActor
final class BanyeTTS: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = BanyeTTS()

    @Published var isSpeaking = false
    @Published var isPaused = false
    @Published private(set) var customSources: [TTSSource] = []
    @Published var selectedSourceId: String {
        didSet { UserDefaults.standard.set(selectedSourceId, forKey: "tts.sourceId") }
    }
    @Published var voicePer: Int {
        didSet { UserDefaults.standard.set(voicePer, forKey: "tts.voicePer") }
    }
    /// 倍速：0.8 / 1.0 / 1.25 / 1.5 / 2.0
    @Published var speed: Double {
        didSet { UserDefaults.standard.set(speed, forKey: "tts.speed") }
    }
    static let speedOptions: [Double] = [0.8, 1.0, 1.25, 1.5, 2.0]

    private let synth = AVSpeechSynthesizer()
    private var player: AVPlayer?
    private var chunks: [String] = []
    private var chunkIndex = 0
    private var endObserver: NSObjectProtocol?
    private var generation = 0

    var allSources: [TTSSource] { [TTSSource.baidu, TTSSource.system] + customSources }
    var selectedSource: TTSSource {
        allSources.first { $0.id == selectedSourceId } ?? TTSSource.baidu
    }
    var selectedVoice: TTSVoice {
        TTSVoice.baiduVoices.first { $0.per == voicePer } ?? TTSVoice.baiduVoices[0]
    }

    override init() {
        let defaults = UserDefaults.standard
        selectedSourceId = defaults.string(forKey: "tts.sourceId") ?? TTSSource.baidu.id
        voicePer = defaults.object(forKey: "tts.voicePer") as? Int ?? 0
        let savedSpeed = defaults.object(forKey: "tts.speed") as? Double ?? 1.0
        speed = Self.speedOptions.contains(savedSpeed) ? savedSpeed : 1.0
        super.init()
        synth.delegate = self
        if let data = defaults.data(forKey: "tts.customSources"),
           let decoded = try? JSONDecoder().decode([TTSSource].self, from: data) {
            customSources = decoded
        }
    }

    // MARK: - 自定义听书源管理

    func addCustomSource(name: String, template: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTemplate.isEmpty else { return }
        let source = TTSSource(id: "custom.\(UUID().uuidString)",
                               name: trimmedName.isEmpty ? "自定义听书源" : trimmedName,
                               template: trimmedTemplate)
        customSources.append(source)
        persistCustomSources()
        selectedSourceId = source.id
    }

    func deleteCustomSource(_ source: TTSSource) {
        customSources.removeAll { $0.id == source.id }
        persistCustomSources()
        if selectedSourceId == source.id { selectedSourceId = TTSSource.baidu.id }
    }

    private func persistCustomSources() {
        if let data = try? JSONEncoder().encode(customSources) {
            UserDefaults.standard.set(data, forKey: "tts.customSources")
        }
    }

    // MARK: - 播放

    func speak(title: String, text: String) {
        stop()
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        generation += 1
        if selectedSource.id == TTSSource.system.id {
            speakWithSystem(title: title, body: body)
        } else {
            // 链接型按句分段（约 180 字一段），逐段请求播放，避免超长 URL
            chunks = Self.splitChunks("\(title)。\(body)", limit: 180)
            chunkIndex = 0
            isSpeaking = true
            isPaused = false
            playNextChunk(generation: generation)
        }
    }

    private func speakWithSystem(title: String, body: String) {
        let chunks = Self.splitChunks(body, limit: 800)
        for (i, chunk) in chunks.enumerated() {
            let u = AVSpeechUtterance(string: i == 0 ? "\(title)。\(chunk)" : chunk)
            u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            u.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                         max(AVSpeechUtteranceMinimumSpeechRate,
                             AVSpeechUtteranceDefaultSpeechRate * Float(speed)))
            synth.speak(u)
        }
        isSpeaking = true
        isPaused = false
    }

    /// 倍速 → 百度 spd 档位
    private var baiduSpd: Int {
        switch speed {
        case ..<0.9: return 4
        case ..<1.1: return 5
        case ..<1.4: return 6
        case ..<1.8: return 7
        default: return 9
        }
    }

    private func chunkURL(_ chunk: String) -> URL? {
        let encoded = chunk.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? chunk
        let urlString = selectedSource.template
            .replacingOccurrences(of: "{{speakText}}", with: encoded)
            .replacingOccurrences(of: "{{speakSpeed}}", with: "\(baiduSpd)")
            .replacingOccurrences(of: "{{per}}", with: "\(voicePer)")
        return URL(string: urlString)
    }

    private func playNextChunk(generation gen: Int) {
        guard gen == generation else { return }
        guard chunkIndex < chunks.count else {
            isSpeaking = false
            isPaused = false
            return
        }
        guard let url = chunkURL(chunks[chunkIndex]) else {
            chunkIndex += 1
            playNextChunk(generation: gen)
            return
        }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        // 模板自带语速占位符时不再叠加播放倍速，避免双重加速
        player.rate = selectedSource.template.contains("{{speakSpeed}}") ? 1.0 : Float(speed)
        self.player = player
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.chunkIndex += 1
                self.playNextChunk(generation: gen)
            }
        }
        player.play()
        if player.rate == 0 { player.rate = selectedSource.template.contains("{{speakSpeed}}") ? 1.0 : Float(speed) }
    }

    func togglePause() {
        if let player {
            if isPaused {
                player.play()
                player.rate = selectedSource.template.contains("{{speakSpeed}}") ? 1.0 : Float(speed)
                isPaused = false
            } else {
                player.pause()
                isPaused = true
            }
        } else if synth.isPaused {
            synth.continueSpeaking(); isPaused = false
        } else if synth.isSpeaking {
            synth.pauseSpeaking(at: .word); isPaused = true
        }
    }

    func stop() {
        generation += 1
        synth.stopSpeaking(at: .immediate)
        player?.pause()
        player = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        chunks = []
        chunkIndex = 0
        isSpeaking = false
        isPaused = false
    }

    /// 按标点优先切分，避免把句子拦腰截断
    static func splitChunks(_ text: String, limit: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if current.count >= limit, "。！？；…\n".contains(ch) {
                result.append(current)
                current = ""
            } else if current.count >= limit * 2 {
                result.append(current)
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(current)
        }
        return result
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !synthesizer.isSpeaking { isSpeaking = false; isPaused = false }
        }
    }
}
