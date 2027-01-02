import Foundation
import Security

nonisolated enum RecordingSource: String, Codable, Equatable, Sendable {
  case live
  case systemAudio
  case `internal`

  func label(_ language: AppLanguage) -> String {
    switch self {
    case .live: language.text("实时麦克风", "Live Mic")
    case .systemAudio: language.text("电脑音频", "System Audio")
    case .internal: language.text("发射器内录", "Transmitter Internal")
    }
  }

  func shortTag(_ language: AppLanguage) -> String {
    switch self {
    case .live: language.text("实时", "Live")
    case .systemAudio: language.text("电脑", "Sys")
    case .internal: language.text("内录", "TX")
    }
  }
}

// MARK: - Reasoning Effort (Decoupled from Model Selection)

nonisolated enum ReasoningEffort: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case low
  case medium
  case high
  case xhigh

  var id: String { rawValue }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .low: language.text("低（Low · 快速）", "Low (Fast)")
    case .medium: language.text("中（Medium · 均衡）", "Medium (Balanced)")
    case .high: language.text("高（High · 深度）", "High (Deep)")
    case .xhigh: language.text("极高（XHigh · 极限）", "XHigh (Maximum)")
    }
  }

  /// Clamps a chosen effort to the highest supported tier of the currently active model.
  func clamped(to supported: [ReasoningEffort]) -> ReasoningEffort {
    if supported.contains(self) { return self }
    if self == .xhigh, supported.contains(.high) { return .high }
    return supported.contains(.medium) ? .medium : (supported.last ?? .medium)
  }
}

// MARK: - Transcription Enums (2026 Current Generation Only)

nonisolated enum TranscriptionProvider: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case appleOffline
  case doubao
  case gemini
  case openAI

  var id: String { rawValue }

  var requiresModelSelection: Bool { self != .appleOffline }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .appleOffline:
      language.text("Apple 本地 (SpeechAnalyzer)", "Apple On-Device (SpeechAnalyzer)")
    case .doubao: language.text("豆包语音（火山引擎）", "Doubao ASR (Volcengine)")
    case .gemini: "Google Gemini API"
    case .openAI: "OpenAI API"
    }
  }
}

nonisolated enum DoubaoTranscriptionModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case seedASR2Stream = "volc.seedasr.sauc.duration"
  case bigASR1Turbo = "volc.bigasr.auc_turbo"
  case bigASR1Stream = "volc.bigasr.sauc.duration"

  var id: String { rawValue }

  var isStreamingWebSocket: Bool {
    switch self {
    case .seedASR2Stream, .bigASR1Stream: true
    case .bigASR1Turbo: false
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .seedASR2Stream:
      language.text("Seed-ASR 2.0/2.5 流式高精度（默认）", "Seed-ASR 2.0/2.5 Streaming (Default)")
    case .bigASR1Turbo:
      language.text("豆包录音极速版 1.0（HTTP Flash）", "Doubao Flash ASR 1.0 (HTTP)")
    case .bigASR1Stream:
      language.text("豆包流式识别 1.0（小时版）", "Doubao Streaming ASR 1.0")
    }
  }
}

nonisolated enum GeminiTranscriptionModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case gemini35Transcribe = "gemini-3.5-transcribe"
  case gemini38Flash = "gemini-3.8-flash"
  case gemini4Hydrogen = "gemini-4-hydrogen"

  var id: String { rawValue }

  var isDedicatedASR: Bool { self == .gemini35Transcribe }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gemini35Transcribe:
      language.text("Gemini 3.5 Transcribe（专用 · 默认）", "Gemini 3.5 Transcribe (Default)")
    case .gemini38Flash: "Gemini 3.8 Flash"
    case .gemini4Hydrogen: "Gemini 4 Hydrogen"
    }
  }
}

nonisolated enum OpenAITranscriptionModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case gptTranscribe = "gpt-transcribe"
  case gpt4oTranscribeDiarize = "gpt-4o-transcribe-diarize"

  var id: String { rawValue }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gptTranscribe:
      language.text("GPT-Transcribe（默认）", "GPT-Transcribe (Default)")
    case .gpt4oTranscribeDiarize:
      language.text("GPT-4o Transcribe Diarize（说话人分离）", "GPT-4o Transcribe Diarize")
    }
  }
}

nonisolated enum TranscriptionLocale: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case zhCN = "zh-CN"
  case enUS = "en-US"
  case zhTW = "zh-TW"
  case jaJP = "ja-JP"
  case koKR = "ko-KR"

  var id: String { rawValue }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .zhCN: language.text("中文（简体 · zh-CN）", "Chinese (Simplified · zh-CN)")
    case .enUS: language.text("英语（美国 · en-US）", "English (US · en-US)")
    case .zhTW: language.text("中文（繁体 · zh-TW）", "Chinese (Traditional · zh-TW)")
    case .jaJP: language.text("日语（ja-JP）", "Japanese (ja-JP)")
    case .koKR: language.text("韩语（ko-KR）", "Korean (ko-KR)")
    }
  }
}

// MARK: - Summary Engines & Models (Model & Effort Strictly Separated)

nonisolated enum SummaryProvider: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case claudeCLI
  case codexCLI
  case agyCLI
  case openAI
  case anthropic
  case gemini
  case none

  var id: String { rawValue }

  var requiresModelSelection: Bool { self != .none }

  var requiredSecret: SecretAccount? {
    switch self {
    case .openAI: .openAI
    case .anthropic: .anthropic
    case .gemini: .gemini
    case .claudeCLI, .codexCLI, .agyCLI, .none: nil
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .claudeCLI: language.text("本机 Claude CLI", "Local Claude CLI")
    case .codexCLI: language.text("本机 Codex CLI", "Local Codex CLI")
    case .agyCLI: language.text("本机 agy CLI", "Local agy CLI")
    case .openAI: "OpenAI API"
    case .anthropic: "Anthropic Claude API"
    case .gemini: "Google Gemini API"
    case .none: language.text("仅转录不总结", "Transcript Only")
    }
  }
}

nonisolated enum ClaudeCLIModel: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case claudeSonnet56 = "claude-sonnet-5-6"
  case claudeOpus56 = "claude-opus-5-6"
  case claudeFable52 = "claude-fable-5-2"
  case claudeHaiku55 = "claude-haiku-5-5"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .claudeFable52, .claudeOpus56, .claudeSonnet56: [.low, .medium, .high, .xhigh]
    case .claudeHaiku55: [.low, .medium, .high]
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .claudeSonnet56: language.text("Claude Sonnet 5.6（默认）", "Claude Sonnet 5.6 (Default)")
    case .claudeOpus56: "Claude Opus 5.6"
    case .claudeFable52: "Claude Fable 5.2"
    case .claudeHaiku55: "Claude Haiku 5.5"
    }
  }
}

nonisolated enum CodexCLIModel: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case gpt62Sol = "gpt-6.2-sol"
  case gpt63Astra = "gpt-6.3-astra"
  case gpt61Terra = "gpt-6.1-terra"
  case gpt6Luna = "gpt-6-luna"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .gpt63Astra, .gpt62Sol: [.low, .medium, .high, .xhigh]
    case .gpt61Terra, .gpt6Luna: [.low, .medium, .high]
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gpt62Sol: language.text("GPT-6.2 Sol（默认）", "GPT-6.2 Sol (Default)")
    case .gpt63Astra: "GPT-6.3 Astra"
    case .gpt61Terra: "GPT-6.1 Terra"
    case .gpt6Luna: "GPT-6 Luna"
    }
  }
}

/// Base model families exposed by local `agy CLI`; effort is configured separately and combined cleanly.
nonisolated enum AgyCLIModel: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case gemini4Hydrogen = "gemini-4-hydrogen"
  case gemini4Neon = "gemini-4-neon"
  case gemini4Carbon = "gemini-4-carbon"
  case geminiHelium = "gemini-helium"
  case claudeSonnet55 = "claude-sonnet-5-5"
  case claudeOpus55 = "claude-opus-5-5"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .gemini4Hydrogen, .gemini4Neon, .geminiHelium:
      [.low, .medium, .high, .xhigh]
    case .gemini4Carbon, .claudeSonnet55, .claudeOpus55:
      [.low, .medium, .high]
    }
  }

  /// Resolves the concrete `agy models` identifier for a given effort tier.
  func resolvedModelID(effort: ReasoningEffort) -> String {
    let effective = effort.clamped(to: supportedEfforts)
    return "\(rawValue)-\(effective.rawValue)"
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gemini4Hydrogen: language.text("Gemini 4 Hydrogen（默认）", "Gemini 4 Hydrogen (Default)")
    case .gemini4Neon: "Gemini 4 Neon"
    case .gemini4Carbon: "Gemini 4 Carbon"
    case .geminiHelium: "Gemini Helium"
    case .claudeSonnet55: "Claude Sonnet 5.5"
    case .claudeOpus55: "Claude Opus 5.5"
    }
  }
}

nonisolated enum OpenAISummaryModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case gpt62Sol = "gpt-6.2-sol"
  case gpt63Astra = "gpt-6.3-astra"
  case gpt61Terra = "gpt-6.1-terra"
  case gpt6Luna = "gpt-6-luna"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .gpt63Astra, .gpt62Sol: [.low, .medium, .high, .xhigh]
    case .gpt61Terra, .gpt6Luna: [.low, .medium, .high]
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gpt62Sol: language.text("GPT-6.2 Sol（默认）", "GPT-6.2 Sol (Default)")
    case .gpt63Astra: "GPT-6.3 Astra"
    case .gpt61Terra: "GPT-6.1 Terra"
    case .gpt6Luna: "GPT-6 Luna"
    }
  }
}

nonisolated enum AnthropicSummaryModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case claudeSonnet56 = "claude-sonnet-5-6"
  case claudeOpus56 = "claude-opus-5-6"
  case claudeFable52 = "claude-fable-5-2"
  case claudeHaiku55 = "claude-haiku-5-5"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .claudeFable52, .claudeOpus56, .claudeSonnet56: [.low, .medium, .high, .xhigh]
    case .claudeHaiku55: [.low, .medium, .high]
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .claudeSonnet56: language.text("Claude Sonnet 5.6（默认）", "Claude Sonnet 5.6 (Default)")
    case .claudeOpus56: "Claude Opus 5.6"
    case .claudeFable52: "Claude Fable 5.2"
    case .claudeHaiku55: "Claude Haiku 5.5"
    }
  }
}

nonisolated enum GeminiSummaryModel: String, CaseIterable, Codable, Equatable, Sendable,
  Identifiable
{
  case gemini4Hydrogen = "gemini-4-hydrogen"
  case gemini4Argon = "gemini-4-argon"
  case gemini4Neon = "gemini-4-neon"
  case gemini4Carbon = "gemini-4-carbon"
  case gemini38Flash = "gemini-3.8-flash"

  var id: String { rawValue }

  var supportedEfforts: [ReasoningEffort] {
    switch self {
    case .gemini4Hydrogen, .gemini4Argon, .gemini4Neon: [.low, .medium, .high, .xhigh]
    case .gemini4Carbon, .gemini38Flash: [.low, .medium, .high]
    }
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .gemini4Hydrogen: language.text("Gemini 4 Hydrogen（默认）", "Gemini 4 Hydrogen (Default)")
    case .gemini4Argon: "Gemini 4 Argon"
    case .gemini4Neon: "Gemini 4 Neon"
    case .gemini4Carbon: "Gemini 4 Carbon"
    case .gemini38Flash: "Gemini 3.8 Flash"
    }
  }
}

// MARK: - Keychain Secret Storage

nonisolated enum SecretAccount: String, CaseIterable, Sendable, Identifiable {
  case openAI = "openai-api-key"
  case anthropic = "anthropic-api-key"
  case gemini = "gemini-api-key"
  case doubao = "doubao-asr-key"

  var id: String { rawValue }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .openAI: "OpenAI"
    case .anthropic: "Anthropic"
    case .gemini: "Gemini"
    case .doubao: language.text("豆包语音", "Doubao ASR")
    }
  }

  func placeholder(_ language: AppLanguage) -> String {
    switch self {
    case .openAI: "sk-…"
    case .anthropic: "sk-ant-…"
    case .gemini: "AIza…"
    case .doubao: language.text("X-Api-Key 或 AppID:AccessToken", "X-Api-Key or AppID:AccessToken")
    }
  }
}

nonisolated enum KeychainStore {
  private static let service = "io.github.dji-vibe-mic.mic3.daily"

  static func read(_ account: SecretAccount) -> String {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account.rawValue,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess, let data = result as? Data,
      let value = String(data: data, encoding: .utf8)
    else { return "" }
    return value
  }

  @discardableResult
  static func write(_ value: String, for account: SecretAccount) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account.rawValue,
    ]
    if trimmed.isEmpty {
      let status = SecItemDelete(query as CFDictionary)
      return status == errSecSuccess || status == errSecItemNotFound
    }
    let data = Data(trimmed.utf8)
    let attributes: [String: Any] = [kSecValueData as String: data]
    let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updated == errSecSuccess { return true }
    var item = query
    item[kSecValueData as String] = data
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }
}

// MARK: - Daily Config (Backward-Compatible Codable)

nonisolated struct DailyConfig: Codable, Equatable, Sendable {
  static let defaultsKey = "dailyJournalConfig.v1"

  var enabled: Bool = false
  var captureSystemAudio: Bool = false
  var excludeMusicApps: Bool = true
  var storagePath: String = Self.defaultStoragePath
  var autoImportInternal: Bool = true
  var autoSummarize: Bool = true

  var transcriptionProvider: TranscriptionProvider = .appleOffline
  var transcriptionLocale: TranscriptionLocale = .zhCN
  var enableSpeakerDiarization: Bool = true
  var transcriptionDoubaoModel: DoubaoTranscriptionModel = .seedASR2Stream
  var transcriptionGeminiModel: GeminiTranscriptionModel = .gemini35Transcribe
  var transcriptionOpenAIModel: OpenAITranscriptionModel = .gptTranscribe

  var summaryProvider: SummaryProvider = .claudeCLI
  var summaryEffort: ReasoningEffort = .medium
  var claudeCLIModel: ClaudeCLIModel = .claudeSonnet56
  var codexCLIModel: CodexCLIModel = .gpt62Sol
  var agyCLIModel: AgyCLIModel = .gemini4Hydrogen
  var summaryOpenAIModel: OpenAISummaryModel = .gpt62Sol
  var summaryAnthropicModel: AnthropicSummaryModel = .claudeSonnet56
  var summaryGeminiModel: GeminiSummaryModel = .gemini4Hydrogen

  init() {}

  /// Effort levels supported by the currently active summary provider + model.
  var supportedSummaryEfforts: [ReasoningEffort] {
    switch summaryProvider {
    case .claudeCLI: claudeCLIModel.supportedEfforts
    case .codexCLI: codexCLIModel.supportedEfforts
    case .agyCLI: agyCLIModel.supportedEfforts
    case .openAI: summaryOpenAIModel.supportedEfforts
    case .anthropic: summaryAnthropicModel.supportedEfforts
    case .gemini: summaryGeminiModel.supportedEfforts
    case .none: []
    }
  }

  /// Active effort safely clamped to what the selected model actually accepts.
  var effectiveSummaryEffort: ReasoningEffort {
    summaryEffort.clamped(to: supportedSummaryEfforts)
  }

  enum CodingKeys: String, CodingKey {
    case enabled, captureSystemAudio, excludeMusicApps, storagePath, autoImportInternal, autoSummarize
    case transcriptionProvider, transcriptionLocale, enableSpeakerDiarization
    case transcriptionDoubaoModel, transcriptionGeminiModel, transcriptionOpenAIModel
    case summaryProvider, summaryEffort
    case claudeCLIModel, codexCLIModel, agyCLIModel
    case summaryOpenAIModel, summaryAnthropicModel, summaryGeminiModel
  }

  /// Safely migrates legacy model identifiers (including effort-suffixed agy IDs & deprecated 2.5/whisper IDs).
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
    captureSystemAudio = (try? c.decode(Bool.self, forKey: .captureSystemAudio)) ?? false
    excludeMusicApps = (try? c.decode(Bool.self, forKey: .excludeMusicApps)) ?? true
    storagePath = (try? c.decode(String.self, forKey: .storagePath)) ?? Self.defaultStoragePath
    autoImportInternal = (try? c.decode(Bool.self, forKey: .autoImportInternal)) ?? true
    autoSummarize = (try? c.decode(Bool.self, forKey: .autoSummarize)) ?? true

    if let raw = try? c.decode(String.self, forKey: .transcriptionProvider),
      let parsed = TranscriptionProvider(rawValue: raw)
    {
      transcriptionProvider = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .transcriptionLocale),
      let parsed = TranscriptionLocale(rawValue: raw)
    {
      transcriptionLocale = parsed
    }
    enableSpeakerDiarization = (try? c.decode(Bool.self, forKey: .enableSpeakerDiarization)) ?? true
    if let raw = try? c.decode(String.self, forKey: .transcriptionDoubaoModel) {
      if let parsed = DoubaoTranscriptionModel(rawValue: raw) {
        transcriptionDoubaoModel = parsed
      } else {
        // Migrate old invalid "volc.seedasr.auc_turbo" to real Seed-ASR 2.0/2.5 SAUC streaming resource.
        transcriptionDoubaoModel = .seedASR2Stream
      }
    }
    if let raw = try? c.decode(String.self, forKey: .transcriptionGeminiModel),
      let parsed = GeminiTranscriptionModel(rawValue: raw)
    {
      transcriptionGeminiModel = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .transcriptionOpenAIModel),
      let parsed = OpenAITranscriptionModel(rawValue: raw)
    {
      transcriptionOpenAIModel = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .summaryProvider),
      let parsed = SummaryProvider(rawValue: raw)
    {
      summaryProvider = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .summaryEffort),
      let parsed = ReasoningEffort(rawValue: raw)
    {
      summaryEffort = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .claudeCLIModel) {
      if let parsed = ClaudeCLIModel(rawValue: raw) {
        claudeCLIModel = parsed
      } else {
        switch raw {
        case "opus": claudeCLIModel = .claudeOpus56
        case "fable": claudeCLIModel = .claudeFable52
        case "haiku": claudeCLIModel = .claudeHaiku55
        default: claudeCLIModel = .claudeSonnet56
        }
      }
    }
    if let raw = try? c.decode(String.self, forKey: .codexCLIModel),
      let parsed = CodexCLIModel(rawValue: raw)
    {
      codexCLIModel = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .agyCLIModel) {
      if let parsed = AgyCLIModel(rawValue: raw) {
        agyCLIModel = parsed
      } else {
        // Migrate legacy effort-suffixed agy model IDs (e.g. "gemini-4-neon-medium")
        for suffix in ["-low", "-medium", "-high", "-xhigh"] where raw.hasSuffix(suffix) {
          let base = String(raw.dropLast(suffix.count))
          if let parsed = AgyCLIModel(rawValue: base) {
            agyCLIModel = parsed
            if let eff = ReasoningEffort(rawValue: String(suffix.dropFirst())) {
              summaryEffort = eff
            }
          }
        }
      }
    }
    if let raw = try? c.decode(String.self, forKey: .summaryOpenAIModel),
      let parsed = OpenAISummaryModel(rawValue: raw)
    {
      summaryOpenAIModel = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .summaryAnthropicModel),
      let parsed = AnthropicSummaryModel(rawValue: raw)
    {
      summaryAnthropicModel = parsed
    }
    if let raw = try? c.decode(String.self, forKey: .summaryGeminiModel),
      let parsed = GeminiSummaryModel(rawValue: raw)
    {
      summaryGeminiModel = parsed
    }
  }

  static var defaultStoragePath: String {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents", isDirectory: true)
      .appendingPathComponent("VibeMic", isDirectory: true)
      .path
  }

  var storageURL: URL {
    let trimmed = storagePath.trimmingCharacters(in: .whitespacesAndNewlines)
    let raw = trimmed.isEmpty ? Self.defaultStoragePath : trimmed
    let expanded = (raw as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded, isDirectory: true)
  }

  var displayStoragePath: String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let path = storageURL.path
    if path == home { return "~" }
    if path.hasPrefix(home + "/") {
      return "~" + path.dropFirst(home.count)
    }
    return path
  }

  static func load(from defaults: UserDefaults) -> DailyConfig {
    guard let data = defaults.data(forKey: defaultsKey),
      let decoded = try? JSONDecoder().decode(DailyConfig.self, from: data)
    else { return DailyConfig() }
    return decoded
  }

  func save(to defaults: UserDefaults) {
    if let data = try? JSONEncoder().encode(self) {
      defaults.set(data, forKey: Self.defaultsKey)
    }
  }
}

// MARK: - Speaker Identity & Dialogue Turns

nonisolated enum SpeakerIdentity {
  /// Normalizes heterogeneous cloud ASR speaker IDs (`"speaker_0"`, `"spk_1"`, `"A"`, `"1"`, `"说话人 2"`)
  /// into a stable trimmed key. Custom human names (e.g. `"Dott"`, `"张三"`, `"我"`) pass through intact.
  static func normalize(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed
  }

  /// Returns the real speaker name when `raw` is a user-assigned or voiceprint-matched name,
  /// or `nil` when `raw` is a generic diarizer cluster ID (`spk_1`, `speaker_0`, `A`, `1`, ...).
  static func customName(for raw: String?) -> String? {
    guard let key = normalize(raw) else { return nil }
    let lower = key.lowercased()
    if lower.range(
      of: #"^(?:spk|speaker|remote|ch|channel|person|voice)[_\-\s]*\d+$"#,
      options: .regularExpression) != nil
    {
      return nil
    }
    if lower.range(of: #"^(?:说话人|对方)\s*\d+$"#, options: .regularExpression) != nil {
      return nil
    }
    if key.range(of: #"^\d+$"#, options: .regularExpression) != nil {
      return nil
    }
    if key.count == 1, let ch = key.first, ch.isASCII && ch.isUppercase {
      return nil
    }
    return key
  }

  /// Localized speaker label: uses the speaker's recognized/custom name when available,
  /// otherwise falls back to 1-based positional labels (`说话人 1` / `对方 1`).
  static func displayLabel(
    rawSpeaker: String? = nil,
    orderIndex: Int,
    source: RecordingSource = .live,
    language: AppLanguage
  ) -> String {
    if let named = customName(for: rawSpeaker) {
      return named
    }
    let number = max(1, orderIndex + 1)
    if source == .systemAudio {
      return language.text("对方 \(number)", "Remote \(number)")
    }
    return language.text("说话人 \(number)", "Speaker \(number)")
  }

  /// Compact single-character avatar token (`"张"` / `"D"` for named speakers, `"1"` / `"2"` otherwise).
  static func shortGlyph(rawSpeaker: String? = nil, orderIndex: Int) -> String {
    if let named = customName(for: rawSpeaker), let first = named.first {
      return String(first).uppercased()
    }
    return "\(max(1, orderIndex + 1))"
  }

  /// Stable palette color index: matches saved voiceprint profile color when available so a named
  /// person keeps the exact same pill color across segments and days.
  static func colorIndex(
    for rawSpeaker: String?,
    fallbackIndex: Int,
    profiles: [VoiceprintProfile] = []
  ) -> Int {
    if let named = customName(for: rawSpeaker) {
      if let profile = profiles.first(where: {
        $0.name.caseInsensitiveCompare(named) == .orderedSame
      }) {
        return profile.colorIndex
      }
      var hash = 5381
      for scalar in named.lowercased().unicodeScalars {
        hash = ((hash &<< 5) &+ hash) &+ Int(scalar.value)
      }
      return abs(hash) % 6
    }
    return fallbackIndex
  }
}

nonisolated struct SpeakerTurn: Equatable, Sendable, Identifiable {
  let id: String
  let rawSpeaker: String?
  let speakerOrderIndex: Int?
  let startDate: Date
  let text: String
}

// MARK: - Daily Manifest & Storage

nonisolated struct TranscriptLine: Codable, Equatable, Sendable {
  let startOffset: Double
  let endOffset: Double
  let wallClock: Date
  let text: String
  let speaker: String?

  init(
    startOffset: Double,
    endOffset: Double,
    wallClock: Date,
    text: String,
    speaker: String? = nil
  ) {
    self.startOffset = startOffset
    self.endOffset = endOffset
    self.wallClock = wallClock
    self.text = text
    self.speaker = SpeakerIdentity.normalize(speaker)
  }
}

nonisolated struct DailySegment: Codable, Equatable, Sendable, Identifiable {
  let id: String
  let source: RecordingSource
  let sourceDetail: String?
  let startDate: Date
  let endDate: Date
  let rawDuration: Double
  let voicedDuration: Double
  var mergedOffset: Double
  var mergedDuration: Double
  var transcript: [TranscriptLine]?
  var transcriptError: String?
  /// Optional 256-dim WeSpeaker voiceprint centroid per speaker key in this segment (legacy v0.3.7/v0.3.8;
  /// superseded by compact `<dayKey>/.voiceprints.json` v2 sidecar cache).
  var speakerEmbeddings: [String: [Float]]?
  /// Speaker names explicitly confirmed or edited by the user in this segment (locked against auto-recalibration).
  var manualSpeakers: [String]?

  enum CodingKeys: String, CodingKey {
    case id, source, sourceDetail, startDate, endDate, rawDuration, voicedDuration
    case mergedOffset, mergedDuration, transcript, transcriptError, speakerEmbeddings, manualSpeakers
  }

  init(
    id: String,
    source: RecordingSource,
    sourceDetail: String?,
    startDate: Date,
    endDate: Date,
    rawDuration: Double,
    voicedDuration: Double,
    mergedOffset: Double,
    mergedDuration: Double,
    transcript: [TranscriptLine]?,
    transcriptError: String?,
    speakerEmbeddings: [String: [Float]]? = nil,
    manualSpeakers: [String]? = nil
  ) {
    self.id = id
    self.source = source
    self.sourceDetail = sourceDetail
    self.startDate = startDate
    self.endDate = endDate
    self.rawDuration = rawDuration
    self.voicedDuration = voicedDuration
    self.mergedOffset = mergedOffset
    self.mergedDuration = mergedDuration
    self.transcript = transcript
    self.transcriptError = transcriptError
    self.speakerEmbeddings = speakerEmbeddings
    self.manualSpeakers = manualSpeakers
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    source = try c.decode(RecordingSource.self, forKey: .source)
    sourceDetail = try? c.decodeIfPresent(String.self, forKey: .sourceDetail)
    startDate = try c.decode(Date.self, forKey: .startDate)
    endDate = try c.decode(Date.self, forKey: .endDate)
    rawDuration = try c.decode(Double.self, forKey: .rawDuration)
    voicedDuration = try c.decode(Double.self, forKey: .voicedDuration)
    mergedOffset = try c.decode(Double.self, forKey: .mergedOffset)
    mergedDuration = try c.decode(Double.self, forKey: .mergedDuration)
    transcript = try? c.decodeIfPresent([TranscriptLine].self, forKey: .transcript)
    transcriptError = try? c.decodeIfPresent(String.self, forKey: .transcriptError)
    speakerEmbeddings = try? c.decodeIfPresent([String: [Float]].self, forKey: .speakerEmbeddings)
    manualSpeakers = try? c.decodeIfPresent([String].self, forKey: .manualSpeakers)
  }

  /// Normalized lowercase lookup of speaker names locked by explicit user confirmation/editing.
  var manualSpeakerSet: Set<String> {
    Set((manualSpeakers ?? []).map { $0.lowercased() })
  }

  func isSpeakerManuallyConfirmed(_ raw: String?) -> Bool {
    guard let key = SpeakerIdentity.normalize(raw) else { return false }
    return manualSpeakerSet.contains(key.lowercased())
  }

  /// Lowest unused generic speaker key (`spk_1`, `spk_2`, ...) inside this segment.
  func nextAvailableGenericSpeakerKey(excluding replacing: String? = nil) -> String {
    let existing = Set(
      orderedSpeakers.filter { $0 != replacing }.map { $0.lowercased() })
    var n = 1
    while existing.contains("spk_\(n)") { n += 1 }
    return "spk_\(n)"
  }

  var isTranscribed: Bool { transcript != nil }

  var fullText: String {
    (transcript ?? []).map(\.text).joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Distinct normalized speaker IDs in order of first appearance within this segment.
  var orderedSpeakers: [String] {
    var seen: [String] = []
    for line in transcript ?? [] {
      if let spk = SpeakerIdentity.normalize(line.speaker), !seen.contains(spk) {
        seen.append(spk)
      }
    }
    return seen
  }

  var hasSpeakers: Bool { !orderedSpeakers.isEmpty }
  var hasMultipleSpeakers: Bool { orderedSpeakers.count >= 2 }
  var hasGenericSpeakers: Bool {
    orderedSpeakers.contains { SpeakerIdentity.customName(for: $0) == nil }
  }

  func speakerIndex(for raw: String?) -> Int? {
    guard let spk = SpeakerIdentity.normalize(raw) else { return nil }
    return orderedSpeakers.firstIndex(of: spk)
  }

  /// Groups consecutive lines by the same speaker into clean dialogue turns for UI display.
  var speakerTurns: [SpeakerTurn] {
    let lines = (transcript ?? []).filter {
      !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard !lines.isEmpty else { return [] }
    let speakers = orderedSpeakers
    var turns: [SpeakerTurn] = []
    for (idx, line) in lines.enumerated() {
      let normSpeaker = SpeakerIdentity.normalize(line.speaker)
      let spkIdx = normSpeaker.flatMap { speakers.firstIndex(of: $0) }
      let piece = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let last = turns.last, last.speakerOrderIndex == spkIdx, last.rawSpeaker == normSpeaker {
        let joined = last.text + (Self.needsSpace(between: last.text, and: piece) ? " " : "") + piece
        turns[turns.count - 1] = SpeakerTurn(
          id: last.id, rawSpeaker: last.rawSpeaker, speakerOrderIndex: last.speakerOrderIndex,
          startDate: last.startDate, text: joined)
      } else {
        turns.append(
          SpeakerTurn(
            id: "\(id)-turn-\(idx)", rawSpeaker: normSpeaker, speakerOrderIndex: spkIdx,
            startDate: line.wallClock, text: piece))
      }
    }
    return turns
  }

  func formattedCopyText(language: AppLanguage) -> String {
    let turns = speakerTurns
    guard hasSpeakers, !turns.isEmpty else { return fullText }
    return turns.map { turn in
      if let idx = turn.speakerOrderIndex {
        let name = SpeakerIdentity.displayLabel(
          rawSpeaker: turn.rawSpeaker, orderIndex: idx, source: source, language: language)
        let sep = language == .chinese ? "：" : ": "
        return "\(name)\(sep)\(turn.text)"
      }
      return turn.text
    }.joined(separator: "\n")
  }

  private static func needsSpace(between lhs: String, and rhs: String) -> Bool {
    guard let a = lhs.last, let b = rhs.first else { return false }
    return a.isASCII && b.isASCII
  }
}

nonisolated struct SkippedInternalSpan: Codable, Equatable, Sendable {
  let fileName: String
  let startDate: Date
  let endDate: Date
  let reason: String
}

nonisolated struct DailyManifest: Codable, Equatable, Sendable {
  let dayKey: String
  var segments: [DailySegment] = []
  var skippedOverlaps: [SkippedInternalSpan] = []
  var skippedEchoCount: Int = 0
  var totalLiveRawSeconds: Double = 0
  var totalSystemRawSeconds: Double = 0
  var totalInternalRawSeconds: Double = 0
  var summaryMarkdown: String?
  var summaryProviderLabel: String?
  var summaryError: String?
  var summaryUpdatedAt: Date?
  var lastSummarizedSegmentIDs: [String] = []
  var updatedAt: Date = Date()

  enum CodingKeys: String, CodingKey {
    case dayKey, segments, skippedOverlaps, skippedEchoCount
    case totalLiveRawSeconds, totalSystemRawSeconds, totalInternalRawSeconds
    case summaryMarkdown, summaryProviderLabel, summaryError, summaryUpdatedAt
    case lastSummarizedSegmentIDs, updatedAt
  }

  init(
    dayKey: String,
    segments: [DailySegment] = [],
    skippedOverlaps: [SkippedInternalSpan] = [],
    skippedEchoCount: Int = 0,
    totalLiveRawSeconds: Double = 0,
    totalSystemRawSeconds: Double = 0,
    totalInternalRawSeconds: Double = 0,
    summaryMarkdown: String? = nil,
    summaryProviderLabel: String? = nil,
    summaryError: String? = nil,
    summaryUpdatedAt: Date? = nil,
    lastSummarizedSegmentIDs: [String] = [],
    updatedAt: Date = Date()
  ) {
    self.dayKey = dayKey
    self.segments = segments
    self.skippedOverlaps = skippedOverlaps
    self.skippedEchoCount = skippedEchoCount
    self.totalLiveRawSeconds = totalLiveRawSeconds
    self.totalSystemRawSeconds = totalSystemRawSeconds
    self.totalInternalRawSeconds = totalInternalRawSeconds
    self.summaryMarkdown = summaryMarkdown
    self.summaryProviderLabel = summaryProviderLabel
    self.summaryError = summaryError
    self.summaryUpdatedAt = summaryUpdatedAt
    self.lastSummarizedSegmentIDs = lastSummarizedSegmentIDs
    self.updatedAt = updatedAt
  }

  /// Backward-compatible decode so existing `.daily-state.json` files without newer keys load cleanly.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    dayKey = try c.decode(String.self, forKey: .dayKey)
    segments = (try? c.decode([DailySegment].self, forKey: .segments)) ?? []
    skippedOverlaps = (try? c.decode([SkippedInternalSpan].self, forKey: .skippedOverlaps)) ?? []
    skippedEchoCount = (try? c.decode(Int.self, forKey: .skippedEchoCount)) ?? 0
    totalLiveRawSeconds = (try? c.decode(Double.self, forKey: .totalLiveRawSeconds)) ?? 0
    totalSystemRawSeconds = (try? c.decode(Double.self, forKey: .totalSystemRawSeconds)) ?? 0
    totalInternalRawSeconds = (try? c.decode(Double.self, forKey: .totalInternalRawSeconds)) ?? 0
    summaryMarkdown = try? c.decodeIfPresent(String.self, forKey: .summaryMarkdown)
    summaryProviderLabel = try? c.decodeIfPresent(String.self, forKey: .summaryProviderLabel)
    summaryError = try? c.decodeIfPresent(String.self, forKey: .summaryError)
    summaryUpdatedAt = try? c.decodeIfPresent(Date.self, forKey: .summaryUpdatedAt)
    lastSummarizedSegmentIDs =
      (try? c.decode([String].self, forKey: .lastSummarizedSegmentIDs)) ?? []
    updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date()
  }

  var totalVoicedSeconds: Double {
    segments.reduce(0) { $0 + $1.voicedDuration }
  }

  var totalRawSeconds: Double {
    max(
      totalLiveRawSeconds + totalSystemRawSeconds + totalInternalRawSeconds,
      segments.reduce(0) { $0 + $1.rawDuration })
  }

  var voicedRatio: Double {
    let raw = totalRawSeconds
    guard raw > 0 else { return 0 }
    return min(1, max(0, totalVoicedSeconds / raw))
  }

  var liveCount: Int { segments.filter { $0.source == .live }.count }
  var systemAudioCount: Int { segments.filter { $0.source == .systemAudio }.count }
  var internalCount: Int { segments.filter { $0.source == .internal }.count }

  var hasTranscriptText: Bool {
    segments.contains { !$0.fullText.isEmpty }
  }

  var needsSummaryRefresh: Bool {
    let transcribedIDs = segments.filter { !$0.fullText.isEmpty }.map(\.id)
    guard !transcribedIDs.isEmpty else { return false }
    return transcribedIDs != lastSummarizedSegmentIDs || summaryMarkdown == nil
  }
}

nonisolated struct ImportedRegistry: Codable, Equatable, Sendable {
  var fingerprints: Set<String> = []
}

nonisolated enum DailyStorage {
  private static func makeDayFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar.current
    formatter.timeZone = TimeZone.current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }

  private static func makeEncoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
  }

  private static func makeDecoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }

  static func dayKey(for date: Date) -> String {
    makeDayFormatter().string(from: date)
  }

  /// Lists all recorded `YYYY-MM-DD` day keys in `root` sorted newest-first, always including `alwaysInclude`.
  static func listAvailableDayKeys(root: URL, alwaysInclude: String) -> [String] {
    var keys: Set<String> = [alwaysInclude]
    let fm = FileManager.default
    if let items = try? fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
    {
      for url in items {
        let name = url.lastPathComponent
        guard name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
          continue
        }
        let hasManifest = fm.fileExists(atPath: manifestURL(root: root, dayKey: name).path)
        let hasMD = fm.fileExists(atPath: markdownURL(root: root, dayKey: name).path)
        if hasManifest || hasMD {
          keys.insert(name)
        }
      }
    }
    return keys.sorted(by: >)
  }

  static func dayDirectory(root: URL, dayKey: String) -> URL {
    root.appendingPathComponent(dayKey, isDirectory: true)
  }

  static func workDirectory(root: URL, dayKey: String) -> URL {
    dayDirectory(root: root, dayKey: dayKey).appendingPathComponent(".work", isDirectory: true)
  }

  static func markdownURL(root: URL, dayKey: String) -> URL {
    dayDirectory(root: root, dayKey: dayKey).appendingPathComponent("\(dayKey).md")
  }

  static func mergedAudioURL(root: URL, dayKey: String) -> URL {
    dayDirectory(root: root, dayKey: dayKey).appendingPathComponent("\(dayKey)-merged.m4a")
  }

  static func manifestURL(root: URL, dayKey: String) -> URL {
    dayDirectory(root: root, dayKey: dayKey).appendingPathComponent(".daily-state.json")
  }

  static func importedRegistryURL(root: URL) -> URL {
    root.appendingPathComponent(".imported-internal.json")
  }

  static func ensureDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  static func loadManifest(root: URL, dayKey: String) -> DailyManifest {
    let url = manifestURL(root: root, dayKey: dayKey)
    guard let data = try? Data(contentsOf: url),
      let manifest = try? makeDecoder().decode(DailyManifest.self, from: data)
    else { return DailyManifest(dayKey: dayKey) }
    return manifest
  }

  static func saveManifest(_ manifest: DailyManifest, root: URL) throws {
    let dir = dayDirectory(root: root, dayKey: manifest.dayKey)
    try ensureDirectory(dir)
    var updated = manifest
    updated.updatedAt = Date()
    let data = try makeEncoder().encode(updated)
    try data.write(to: manifestURL(root: root, dayKey: manifest.dayKey), options: .atomic)
  }

  static func loadImportedRegistry(root: URL) -> ImportedRegistry {
    let url = importedRegistryURL(root: root)
    guard let data = try? Data(contentsOf: url),
      let reg = try? makeDecoder().decode(ImportedRegistry.self, from: data)
    else { return ImportedRegistry() }
    return reg
  }

  static func saveImportedRegistry(_ registry: ImportedRegistry, root: URL) throws {
    try ensureDirectory(root)
    let data = try makeEncoder().encode(registry)
    try data.write(to: importedRegistryURL(root: root), options: .atomic)
  }
}
