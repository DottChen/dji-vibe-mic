import Foundation

nonisolated struct LocalCLIStatus: Equatable, Sendable {
  let claude: Bool
  let agy: Bool
  let codex: Bool

  static func probe() -> LocalCLIStatus {
    LocalCLIStatus(
      claude: DailySummarizer.resolveExecutable(named: "claude") != nil,
      agy: DailySummarizer.resolveExecutable(named: "agy") != nil,
      codex: DailySummarizer.resolveExecutable(named: "codex") != nil)
  }

  static let sample = LocalCLIStatus(claude: true, agy: true, codex: false)
}

nonisolated enum SummaryError: LocalizedError, Sendable {
  case executableNotFound(String)
  case missingAPIKey(String)
  case processFailed(String, Int32, String)
  case timeout(String)
  case httpFailure(Int, String)
  case emptyOutput

  var errorDescription: String? {
    switch self {
    case .executableNotFound(let name): "CLI tool not found: \(name)"
    case .missingAPIKey(let provider): "Missing API key for \(provider)"
    case .processFailed(let name, let code, let err): "\(name) exited with \(code): \(err)"
    case .timeout(let name): "\(name) timed out while generating summary"
    case .httpFailure(let code, let body): "Summary API error (\(code)): \(body)"
    case .emptyOutput: "Summarizer returned empty output"
    }
  }
}

/// Tracks active CLI child processes so app shutdown never leaves orphaned `agy`/`claude`/`codex` jobs behind.
nonisolated final class ActiveCLIProcessRegistry: @unchecked Sendable {
  static let shared = ActiveCLIProcessRegistry()
  private let lock = NSLock()
  private var processes: [ObjectIdentifier: Process] = [:]

  func register(_ process: Process) {
    lock.lock()
    processes[ObjectIdentifier(process)] = process
    lock.unlock()
  }

  func unregister(_ process: Process) {
    lock.lock()
    processes.removeValue(forKey: ObjectIdentifier(process))
    lock.unlock()
  }

  func terminateAll() {
    lock.lock()
    let active = Array(processes.values)
    processes.removeAll()
    lock.unlock()
    for p in active where p.isRunning {
      p.terminate()
    }
  }
}

nonisolated enum DailySummarizer {
  static func cancelAllActiveCLIs() {
    ActiveCLIProcessRegistry.shared.terminateAll()
  }

  static func summarize(
    manifest: DailyManifest,
    config: DailyConfig,
    language: AppLanguage
  ) async throws -> (markdown: String, providerLabel: String) {
    let prompt = buildPrompt(manifest: manifest, language: language)
    let system = systemInstruction(language: language)
    let effort = config.effectiveSummaryEffort

    switch config.summaryProvider {
    case .none:
      return ("", "none")

    case .claudeCLI:
      guard let path = resolveExecutable(named: "claude") else {
        throw SummaryError.executableNotFound("claude")
      }
      let model = config.claudeCLIModel.rawValue
      let args = [
        "-p", "--output-format", "text", "--no-session-persistence", "--tools", "",
        "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
        "--model", model, "--effort", effort.rawValue,
      ]
      let fullPrompt = system + "\n\n" + prompt
      let output = try await runCLI(
        executable: path, arguments: args, stdin: fullPrompt, label: "claude")
      return (output, "Claude CLI (\(model) · \(effort.rawValue))")

    case .codexCLI:
      guard let path = resolveExecutable(named: "codex") else {
        throw SummaryError.executableNotFound("codex")
      }
      let model = config.codexCLIModel.rawValue
      let outputFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibemic-codex-\(UUID().uuidString).md")
      defer { try? FileManager.default.removeItem(at: outputFile) }
      let args = [
        "exec",
        "--skip-git-repo-check",
        "--sandbox", "read-only",
        "--output-last-message", outputFile.path,
        "-m", model,
        "-c", "model_reasoning_effort=\"\(effort.rawValue)\"",
        "-",
      ]
      let fullPrompt = system + "\n\n" + prompt
      let stdout = try await runCLI(
        executable: path, arguments: args, stdin: fullPrompt, label: "codex",
        allowEmptyStdout: true)
      let fileText = (try? String(contentsOf: outputFile, encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let finalText = (fileText?.isEmpty == false ? fileText! : stdout)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !finalText.isEmpty else { throw SummaryError.emptyOutput }
      return (stripOuterCodeFence(finalText), "Codex CLI (\(model) · \(effort.rawValue))")

    case .agyCLI:
      guard let path = resolveExecutable(named: "agy") else {
        throw SummaryError.executableNotFound("agy")
      }
      let resolvedModel = config.agyCLIModel.resolvedModelID(effort: effort)
      let fullPrompt = system + "\n\n" + prompt
      let args = [
        "--output-format", "text", "--disable-slash-commands",
        "--effort", effort.rawValue,
        "--print-timeout", "120s",
        "--model", resolvedModel,
        "--print=\(fullPrompt)",
      ]
      let output = try await runCLI(executable: path, arguments: args, stdin: nil, label: "agy")
      return (output, "agy CLI (\(config.agyCLIModel.rawValue) · \(effort.rawValue))")

    case .openAI:
      let key = KeychainStore.read(.openAI)
      guard !key.isEmpty else { throw SummaryError.missingAPIKey("OpenAI") }
      let model = config.summaryOpenAIModel.rawValue
      let output = try await summarizeOpenAI(
        model: model, effort: effort, apiKey: key, system: system, prompt: prompt)
      return (output, "OpenAI (\(model) · \(effort.rawValue))")

    case .anthropic:
      let key = KeychainStore.read(.anthropic)
      guard !key.isEmpty else { throw SummaryError.missingAPIKey("Anthropic") }
      let model = config.summaryAnthropicModel.rawValue
      let output = try await summarizeAnthropic(
        model: model, effort: effort, apiKey: key, system: system, prompt: prompt)
      return (output, "Claude API (\(model) · \(effort.rawValue))")

    case .gemini:
      let key = KeychainStore.read(.gemini)
      guard !key.isEmpty else { throw SummaryError.missingAPIKey("Gemini") }
      let model = config.summaryGeminiModel.rawValue
      let output = try await summarizeGemini(
        model: model, effort: effort, apiKey: key, system: system, prompt: prompt)
      return (output, "Gemini (\(model) · \(effort.rawValue))")
    }
  }

  /// Resolves an executable across standard user/brew/system paths and PATH.
  /// `FileManager.default.isExecutableFile` automatically rejects broken symlinks.
  static func resolveExecutable(named name: String, customPath: String = "") -> String? {
    let custom = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
      .expandingTildeInPath
    if !custom.isEmpty, FileManager.default.isExecutableFile(atPath: custom) {
      return custom
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var candidates = [
      "\(home)/.local/bin/\(name)",
      "/opt/homebrew/bin/\(name)",
      "/usr/local/bin/\(name)",
      "/usr/bin/\(name)",
    ]
    if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
      for dir in pathEnv.split(separator: ":") {
        candidates.append("\(dir)/\(name)")
      }
    }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  // MARK: - Prompt Construction

  private static func systemInstruction(language: AppLanguage) -> String {
    if language == .chinese {
      return """
        你是一个精准的个人语音日志整理助手。你会收到同一天来自「实时麦克风」（用户本人发言）、「电脑音频」（会议对方、语音通话或视频播放中的人声）和「发射器内录」（外出离线录音）的语音转录内容。
        请只输出干净的 Markdown 正文（不要输出一级标题 `#` 或代码块包裹），使用以下结构：
        ### 核心要点
        （3-6 条简洁要点，提炼当天最重要的讨论、想法和结论）

        ### 按主题整理
        （按话题或时间段分组总结对话内容，注明时间段，如有电脑音频会议对话或发射器内录来源可简短标注）

        ### 待办与后续
        （提取明确提到的行动项、跟进事项或提醒，使用 `- [ ] ` 复选框；若没有明确待办可省略此节）

        要求：忠实于原始转录，不编造未说过的内容；自动修正明显的语音识别错别字；保留专有名词和英文术语；如同时包含「实时麦克风」和「电脑音频」或说话人标记（如「说话人 1」「对方 1」「对方 2」），请在总结和待办中清晰区分「我」与「对方」的观点与分工。
        """
    }
    return """
      You are a concise personal voice journal summarizer. You receive a full day's speech transcript \
      from Live Mic (the user), System Audio (remote meeting/call participants or played speech), \
      and Transmitter Internal recordings.
      Output clean Markdown body ONLY (no top-level `#` heading and no fenced code block wrapper), \
      using these sections:
      ### Key Takeaways
      (3-6 concise bullet points of the day's key discussions, ideas, and decisions)

      ### Topics & Timeline
      (Group discussions by topic or time block, referencing timestamps and noting System Audio meetings or Transmitter Internal clips when relevant)

      ### Action Items
      (Concrete follow-ups using `- [ ] ` checkboxes; omit this section if none were mentioned)

      Stay strictly grounded in the transcript without inventing facts; silently fix obvious ASR typos; when System Audio segments or speaker labels (Speaker 1, Remote 1, Remote 2, ...) are present, clearly attribute points and action items between the user and remote participants.
      """
  }

  static func buildPrompt(manifest: DailyManifest, language: AppLanguage) -> String {
    let timeFmt = DateFormatter()
    timeFmt.locale = Locale(identifier: "en_US_POSIX")
    timeFmt.dateFormat = "HH:mm:ss"

    var lines: [String] = []
    lines.append("Date: \(manifest.dayKey)")
    var segCounts = ["\(manifest.liveCount) live mic"]
    if manifest.systemAudioCount > 0 {
      segCounts.append("\(manifest.systemAudioCount) system audio")
    }
    segCounts.append("\(manifest.internalCount) transmitter internal")
    lines.append("Segments: " + segCounts.joined(separator: ", "))
    lines.append("")
    lines.append("Transcript:")

    let hasDualChannel = manifest.systemAudioCount > 0
    for seg in manifest.segments {
      let text = seg.fullText
      guard !text.isEmpty else { continue }
      let start = timeFmt.string(from: seg.startDate)
      let end = timeFmt.string(from: seg.endDate)
      let src: String =
        switch seg.source {
        case .live:
          hasDualChannel
            ? language.text("实时麦克风（我）", "Live Mic (Me)")
            : seg.source.label(language)
        case .systemAudio:
          language.text("电脑音频（对方/播放人声）", "System Audio (Remote)")
        case .internal:
          seg.source.label(language)
        }
      let detail = seg.sourceDetail.map { " (\($0))" } ?? ""
      lines.append("\n[\(start) - \(end) | \(src)\(detail)]")
      for item in seg.transcript ?? [] {
        if let spkIdx = seg.speakerIndex(for: item.speaker) {
          let label = SpeakerIdentity.displayLabel(
            rawSpeaker: item.speaker, orderIndex: spkIdx, source: seg.source, language: language)
          lines.append("- \(timeFmt.string(from: item.wallClock)) [\(label)] \(item.text)")
        } else {
          lines.append("- \(timeFmt.string(from: item.wallClock)) \(item.text)")
        }
      }
    }
    return lines.joined(separator: "\n")
  }

  // MARK: - Local CLI Runner

  private static func runCLI(
    executable: String, arguments: [String], stdin: String?, label: String,
    allowEmptyStdout: Bool = false
  ) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let scratch = FileManager.default.temporaryDirectory
          .appendingPathComponent("vibemic-cli-workdir", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        process.currentDirectoryURL = scratch

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
        env.removeValue(forKey: "CLAUDECODE")
        process.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
          try process.run()
        } catch {
          continuation.resume(throwing: error)
          return
        }
        ActiveCLIProcessRegistry.shared.register(process)
        defer { ActiveCLIProcessRegistry.shared.unregister(process) }

        DispatchQueue.global(qos: .utility).async {
          if let stdin {
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
          }
          try? inPipe.fileHandleForWriting.close()
        }

        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
          outData = outPipe.fileHandleForReading.readDataToEndOfFile()
          group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
          errData = errPipe.fileHandleForReading.readDataToEndOfFile()
          group.leave()
        }

        let deadline = DispatchTime.now() + .seconds(125)
        var timedOut = false
        let waitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
          process.waitUntilExit()
          waitSem.signal()
        }
        if waitSem.wait(timeout: deadline) == .timedOut {
          timedOut = true
          process.terminate()
          _ = waitSem.wait(timeout: .now() + .seconds(3))
        }
        _ = group.wait(timeout: .now() + .seconds(5))

        if timedOut {
          continuation.resume(throwing: SummaryError.timeout(label))
          return
        }
        let stdout = (String(data: outData, encoding: .utf8) ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = (String(data: errData, encoding: .utf8) ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
          continuation.resume(
            throwing: SummaryError.processFailed(
              label, process.terminationStatus, String(stderr.prefix(280))))
          return
        }
        if !allowEmptyStdout && stdout.isEmpty {
          continuation.resume(throwing: SummaryError.emptyOutput)
          return
        }
        continuation.resume(returning: stripOuterCodeFence(stdout))
      }
    }
  }

  // MARK: - Cloud API Runners (Official Endpoints + Reasoning Effort)

  private static func summarizeOpenAI(
    model: String, effort: ReasoningEffort, apiKey: String, system: String, prompt: String
  ) async throws -> String {
    guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else {
      throw SummaryError.httpFailure(0, "Invalid OpenAI URL")
    }
    let body: [String: Any] = [
      "model": model,
      "reasoning_effort": effort.rawValue,
      "messages": [
        ["role": "system", "content": system],
        ["role": "user", "content": prompt],
      ],
    ]
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 180
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      throw SummaryError.httpFailure(
        code, String((String(data: data, encoding: .utf8) ?? "").prefix(240)))
    }
    struct Payload: Decodable {
      struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message?
      }
      let choices: [Choice]?
    }
    let text = (try JSONDecoder().decode(Payload.self, from: data))
      .choices?.first?.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !text.isEmpty else { throw SummaryError.emptyOutput }
    return stripOuterCodeFence(text)
  }

  private static func summarizeAnthropic(
    model: String, effort: ReasoningEffort, apiKey: String, system: String, prompt: String
  ) async throws -> String {
    guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
      throw SummaryError.httpFailure(0, "Invalid Anthropic URL")
    }
    let body: [String: Any] = [
      "model": model,
      "max_tokens": 4096,
      "system": system,
      "output_config": ["effort": effort.rawValue],
      "messages": [["role": "user", "content": prompt]],
    ]
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 180
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      throw SummaryError.httpFailure(
        code, String((String(data: data, encoding: .utf8) ?? "").prefix(240)))
    }
    struct Payload: Decodable {
      struct Block: Decodable { let text: String? }
      let content: [Block]?
    }
    let text = (try JSONDecoder().decode(Payload.self, from: data))
      .content?.compactMap(\.text).joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !text.isEmpty else { throw SummaryError.emptyOutput }
    return stripOuterCodeFence(text)
  }

  private static func summarizeGemini(
    model: String, effort: ReasoningEffort, apiKey: String, system: String, prompt: String
  ) async throws -> String {
    guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")
    else {
      throw SummaryError.httpFailure(0, "Invalid Gemini Interactions URL")
    }
    let body: [String: Any] = [
      "model": model,
      "system_instruction": system,
      "input": prompt,
      "generation_config": [
        "thinking_level": effort.rawValue
      ],
    ]
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 180
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
    req.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      throw SummaryError.httpFailure(
        code, String((String(data: data, encoding: .utf8) ?? "").prefix(240)))
    }
    let text = try GeminiInteractionsParser.extractText(from: data)
    guard !text.isEmpty else { throw SummaryError.emptyOutput }
    return stripOuterCodeFence(text)
  }

  static func stripOuterCodeFence(_ text: String) -> String {
    let lines = text.components(separatedBy: .newlines)
    guard lines.count >= 2,
      lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true,
      lines.last?.trimmingCharacters(in: .whitespaces) == "```"
    else { return text }
    return lines.dropFirst().dropLast().joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
