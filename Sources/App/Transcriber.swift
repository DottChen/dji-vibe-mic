import AVFoundation
import Foundation
import Speech
import zlib

nonisolated enum TranscriptionError: LocalizedError, Sendable {
  case unsupportedLocale(String)
  case missingAPIKey(String)
  case httpFailure(Int, String)
  case invalidResponse(String)

  var errorDescription: String? {
    switch self {
    case .unsupportedLocale(let id): "Unsupported on-device transcription locale: \(id)"
    case .missingAPIKey(let provider): "Missing API key for \(provider)"
    case .httpFailure(let code, let body): "Transcription API error (\(code)): \(body)"
    case .invalidResponse(let detail): "Invalid transcription response: \(detail)"
    }
  }
}

nonisolated enum SpeechTranscriptionService {
  static func transcribe(
    audioURL: URL,
    segmentStart: Date,
    config: DailyConfig,
    onStatus: (@Sendable (String) -> Void)? = nil
  ) async throws -> [TranscriptLine] {
    switch config.transcriptionProvider {
    case .appleOffline:
      return try await transcribeWithAppleSpeech(
        audioURL: audioURL, segmentStart: segmentStart,
        localeIdentifier: config.transcriptionLocale.rawValue, onStatus: onStatus)

    case .doubao:
      let key = KeychainStore.read(.doubao)
      guard !key.isEmpty else { throw TranscriptionError.missingAPIKey("Doubao") }
      if config.transcriptionDoubaoModel.isStreamingWebSocket {
        return try await transcribeWithDoubaoSAUC(
          audioURL: audioURL, segmentStart: segmentStart,
          model: config.transcriptionDoubaoModel,
          diarize: config.enableSpeakerDiarization,
          credential: key)
      }
      return try await transcribeWithDoubaoFlash(
        audioURL: audioURL, segmentStart: segmentStart,
        model: config.transcriptionDoubaoModel,
        diarize: config.enableSpeakerDiarization,
        credential: key)

    case .gemini:
      let key = KeychainStore.read(.gemini)
      guard !key.isEmpty else { throw TranscriptionError.missingAPIKey("Gemini") }
      return try await transcribeWithGemini(
        audioURL: audioURL, segmentStart: segmentStart,
        model: config.transcriptionGeminiModel,
        locale: config.transcriptionLocale.rawValue,
        diarize: config.enableSpeakerDiarization,
        apiKey: key)

    case .openAI:
      let key = KeychainStore.read(.openAI)
      guard !key.isEmpty else { throw TranscriptionError.missingAPIKey("OpenAI") }
      return try await transcribeWithOpenAI(
        audioURL: audioURL, segmentStart: segmentStart,
        model: config.transcriptionOpenAIModel,
        locale: config.transcriptionLocale.rawValue,
        diarize: config.enableSpeakerDiarization,
        apiKey: key)
    }
  }

  // MARK: - Apple macOS 26+ On-Device SpeechAnalyzer

  private static func transcribeWithAppleSpeech(
    audioURL: URL,
    segmentStart: Date,
    localeIdentifier: String,
    onStatus: (@Sendable (String) -> Void)?
  ) async throws -> [TranscriptLine] {
    let requested = Locale(identifier: localeIdentifier.isEmpty ? "zh-CN" : localeIdentifier)
    guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
      throw TranscriptionError.unsupportedLocale(requested.identifier)
    }

    let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
    let status = await AssetInventory.status(forModules: [transcriber])
    switch status {
    case .unsupported:
      throw TranscriptionError.unsupportedLocale(locale.identifier)
    case .supported, .downloading:
      onStatus?("Downloading on-device speech model (\(locale.identifier))…")
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
      {
        try await request.downloadAndInstall()
      }
    case .installed:
      break
    @unknown default:
      break
    }

    let audioFile = try AVAudioFile(forReading: audioURL)
    let analyzer = SpeechAnalyzer(modules: [transcriber])

    async let collected: [TranscriptLine] = {
      var lines: [TranscriptLine] = []
      for try await result in transcriber.results {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        let start = max(0, result.range.start.seconds.isFinite ? result.range.start.seconds : 0)
        let end = max(start, result.range.end.seconds.isFinite ? result.range.end.seconds : start)
        lines.append(
          TranscriptLine(
            startOffset: start,
            endOffset: end,
            wallClock: segmentStart.addingTimeInterval(start),
            text: text))
      }
      return lines
    }()

    let lastTime = try await analyzer.analyzeSequence(from: audioFile)
    if let lastTime {
      try await analyzer.finalizeAndFinish(through: lastTime)
    } else {
      try await analyzer.finalizeAndFinishThroughEndOfInput()
    }
    return try await collected
  }

  // MARK: - Doubao / Volcengine Flash ASR (Seed-ASR 2.0 & 1.0)

  /// Parses either a single `X-Api-Key` or a colon-separated `AppID:AccessToken` credential.
  static func doubaoAuthHeaders(for credential: String) -> [(String, String)] {
    let trimmed = credential.trimmingCharacters(in: .whitespacesAndNewlines)
    if let sep = trimmed.firstIndex(of: ":") {
      let appID = String(trimmed[..<sep]).trimmingCharacters(in: .whitespaces)
      let token = String(trimmed[trimmed.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
      if !appID.isEmpty && !token.isEmpty {
        return [("X-Api-App-Key", appID), ("X-Api-Access-Key", token)]
      }
    }
    return [("X-Api-Key", trimmed)]
  }

  private static func transcribeWithDoubaoFlash(
    audioURL: URL,
    segmentStart: Date,
    model: DoubaoTranscriptionModel,
    diarize: Bool,
    credential: String
  ) async throws -> [TranscriptLine] {
    guard
      let endpoint = URL(
        string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")
    else {
      throw TranscriptionError.invalidResponse("Invalid Doubao endpoint URL")
    }
    let audioData = try Data(contentsOf: audioURL)
    let ext = audioURL.pathExtension.lowercased()
    let format = ["wav", "mp3", "m4a", "ogg", "flac", "pcm"].contains(ext) ? ext : "m4a"

    func perform(withSpeakerInfo: Bool) async throws -> [TranscriptLine] {
      var reqOpts: [String: Any] = [
        "model_name": "bigmodel",
        "enable_itn": true,
        "enable_punc": true,
        "show_utterances": true,
      ]
      if withSpeakerInfo {
        reqOpts["enable_speaker_info"] = true
      }
      let payload: [String: Any] = [
        "user": ["uid": "vibemic"],
        "audio": [
          "data": audioData.base64EncodedString(),
          "format": format,
        ],
        "request": reqOpts,
      ]

      var request = URLRequest(url: endpoint)
      request.httpMethod = "POST"
      request.timeoutInterval = 180
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(model.rawValue, forHTTPHeaderField: "X-Api-Resource-Id")
      request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
      request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
      for (header, value) in doubaoAuthHeaders(for: credential) {
        request.setValue(value, forHTTPHeaderField: header)
      }
      request.httpBody = try JSONSerialization.data(withJSONObject: payload)

      let (data, response) = try await URLSession.shared.data(for: request)
      let http = response as? HTTPURLResponse
      let code = http?.statusCode ?? 0
      guard (200..<300).contains(code) else {
        let body = String(data: data, encoding: .utf8) ?? ""
        throw TranscriptionError.httpFailure(code, String(body.prefix(240)))
      }
      if let apiStatus = http?.value(forHTTPHeaderField: "X-Api-Status-Code"),
        !apiStatus.isEmpty
      {
        if apiStatus == "20000003" { return [] }  // Silent audio clip
        if apiStatus != "20000000" {
          let msg =
            http?.value(forHTTPHeaderField: "X-Api-Message")
            ?? (String(data: data, encoding: .utf8) ?? "")
          throw TranscriptionError.httpFailure(Int(apiStatus) ?? code, String(msg.prefix(240)))
        }
      }
      return try DoubaoResponseParser.extractLines(from: data, segmentStart: segmentStart)
    }

    if diarize {
      do {
        return try await perform(withSpeakerInfo: true)
      } catch let TranscriptionError.httpFailure(code, msg)
        where code == 45_000_001 || code == 45_000_030 || msg.lowercased().contains("speaker")
      {
        return try await perform(withSpeakerInfo: false)
      }
    }
    return try await perform(withSpeakerInfo: false)
  }

  // MARK: - Doubao / Volcengine SAUC V3 WebSocket (`volc.seedasr.sauc.duration`, Seed-ASR 2.0/2.5 & 1.0)

  static func decodePCM16kMono(from audioURL: URL) throws -> Data {
    let file = try AVAudioFile(forReading: audioURL)
    let srcFormat = file.processingFormat
    guard
      let dstFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: srcFormat, to: dstFormat)
    else {
      throw TranscriptionError.invalidResponse("Unable to initialize 16 kHz PCM converter")
    }
    let readCap: AVAudioFrameCount = 32_768
    guard let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: readCap) else {
      throw TranscriptionError.invalidResponse("Unable to allocate PCM read buffer")
    }
    var pcm = Data()
    while file.framePosition < file.length {
      try file.read(into: srcBuf, frameCount: readCap)
      if srcBuf.frameLength == 0 { break }
      let outCap = AVAudioFrameCount(
        ceil(Double(srcBuf.frameLength) * 16_000.0 / max(1, srcFormat.sampleRate)) + 128)
      guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCap) else {
        continue
      }
      var supplied = false
      var convErr: NSError?
      let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
        if supplied {
          outStatus.pointee = .noDataNow
          return nil
        }
        supplied = true
        outStatus.pointee = .haveData
        return srcBuf
      }
      if status == .error, let convErr { throw convErr }
      if outBuf.frameLength > 0, let ptr = outBuf.int16ChannelData?[0] {
        pcm.append(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
      }
    }
    return pcm
  }

  /// Streams 16 kHz 16-bit mono PCM over Volcengine SAUC V3 WebSocket (`bigmodel_nostream`)
  /// for highest accuracy using Seed-ASR 2.0/2.5 (`volc.seedasr.sauc.duration`) or 1.0 (`volc.bigasr.sauc.duration`).
  static func runDoubaoSAUCSession(
    pcmData: Data,
    model: DoubaoTranscriptionModel,
    credential: String,
    diarize: Bool = false,
    timeoutSeconds: TimeInterval = 120
  ) async throws -> Data {
    guard
      let url = URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_nostream")
    else {
      throw TranscriptionError.invalidResponse("Invalid Doubao SAUC endpoint URL")
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = timeoutSeconds
    req.setValue(model.rawValue, forHTTPHeaderField: "X-Api-Resource-Id")
    req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
    for (header, value) in doubaoAuthHeaders(for: credential) {
      req.setValue(value, forHTTPHeaderField: header)
    }

    let ws = URLSession.shared.webSocketTask(with: req)
    ws.resume()
    defer { ws.cancel(with: .normalClosure, reason: nil) }

    do {
      var reqOpts: [String: Any] = [
        "model_name": "bigmodel",
        "enable_itn": true,
        "enable_punc": true,
        "show_utterances": true,
      ]
      if diarize {
        reqOpts["enable_speaker_info"] = true
      }
      let initPayload: [String: Any] = [
        "user": ["uid": "vibemic"],
        "audio": [
          "format": "pcm",
          "codec": "raw",
          "rate": 16_000,
          "bits": 16,
          "channel": 1,
        ],
        "request": reqOpts,
      ]
      let initJSON = try JSONSerialization.data(withJSONObject: initPayload)
      let initFrame = try DoubaoSAUCProtocol.encodeFullClientRequest(jsonPayload: initJSON)
      try await ws.send(.data(initFrame))

      // Read server ack to full client request (may also report immediate auth/param error).
      let ackMsg = try await ws.receive()
      if case .data(let ackData) = ackMsg {
        switch try DoubaoSAUCProtocol.decodeServerFrame(ackData) {
        case .error(let code, let message):
          throw TranscriptionError.httpFailure(Int(code), message)
        case .response:
          break
        }
      }

      // Stream PCM audio in 200ms chunks (6,400 bytes @ 16kHz 16-bit mono); mark last chunk with NEG_SEQUENCE.
      let audioBytes = pcmData.isEmpty ? Data(count: 6_400) : pcmData
      let chunkSize = 6_400
      var offset = 0
      var latestJSON = Data()

      // Launch concurrent receiver so server frames never back-pressure the WebSocket buffer.
      let receiverTask = Task<Data, Error> {
        var finalPayload = Data()
        while true {
          let message: URLSessionWebSocketTask.Message
          do {
            message = try await ws.receive()
          } catch {
            if !finalPayload.isEmpty { return finalPayload }
            throw error
          }
          guard case .data(let frameData) = message else { continue }
          switch try DoubaoSAUCProtocol.decodeServerFrame(frameData) {
          case .error(let code, let msg):
            throw TranscriptionError.httpFailure(Int(code), msg)
          case .response(let isLast, let json):
            if !json.isEmpty { finalPayload = json }
            if isLast { return finalPayload }
          }
        }
      }

      while offset < audioBytes.count {
        let end = min(audioBytes.count, offset + chunkSize)
        let isLast = end >= audioBytes.count
        let slice = audioBytes[offset..<end]
        let frame = try DoubaoSAUCProtocol.encodeAudioChunk(Data(slice), isLast: isLast)
        try await ws.send(.data(frame))
        offset = end
      }

      latestJSON = try await receiverTask.value
      return latestJSON
    } catch let txErr as TranscriptionError {
      throw txErr
    } catch {
      if let http = ws.response as? HTTPURLResponse {
        let apiStatus = http.value(forHTTPHeaderField: "X-Api-Status-Code") ?? ""
        let apiMessage = http.value(forHTTPHeaderField: "X-Api-Message") ?? ""
        let code = Int(apiStatus) ?? http.statusCode
        let detail = apiMessage.isEmpty ? error.localizedDescription : "[\(apiStatus)] \(apiMessage)"
        throw TranscriptionError.httpFailure(code, detail)
      }
      throw error
    }
  }

  private static func transcribeWithDoubaoSAUC(
    audioURL: URL,
    segmentStart: Date,
    model: DoubaoTranscriptionModel,
    diarize: Bool,
    credential: String
  ) async throws -> [TranscriptLine] {
    let pcm = try decodePCM16kMono(from: audioURL)
    let jsonData: Data
    if diarize {
      do {
        jsonData = try await runDoubaoSAUCSession(
          pcmData: pcm, model: model, credential: credential, diarize: true)
      } catch let TranscriptionError.httpFailure(code, msg)
        where code == 45_000_001 || code == 45_000_030 || msg.lowercased().contains("speaker")
      {
        jsonData = try await runDoubaoSAUCSession(
          pcmData: pcm, model: model, credential: credential, diarize: false)
      }
    } else {
      jsonData = try await runDoubaoSAUCSession(
        pcmData: pcm, model: model, credential: credential, diarize: false)
    }
    guard !jsonData.isEmpty else { return [] }
    return try DoubaoResponseParser.extractLines(from: jsonData, segmentStart: segmentStart)
  }

  // MARK: - OpenAI Speech-to-Text (`gpt-transcribe` & `gpt-4o-transcribe-diarize`)

  private static func transcribeWithOpenAI(
    audioURL: URL,
    segmentStart: Date,
    model: OpenAITranscriptionModel,
    locale: String,
    diarize: Bool,
    apiKey: String
  ) async throws -> [TranscriptLine] {
    guard let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions") else {
      throw TranscriptionError.invalidResponse("Bad OpenAI endpoint URL")
    }
    let audioData = try Data(contentsOf: audioURL)
    let langCode = locale.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
    let effectiveModel: OpenAITranscriptionModel =
      diarize && model == .gpt4oTranscribeDiarize ? .gpt4oTranscribeDiarize : model

    func perform(format: String) async throws -> (Int, Data) {
      let boundary = "VibeMic-\(UUID().uuidString)"
      var body = Data()
      func appendField(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
        body.append(Data("\(value)\r\n".utf8))
      }
      appendField("model", effectiveModel.rawValue)
      appendField("response_format", format)
      if effectiveModel == .gpt4oTranscribeDiarize {
        appendField("chunking_strategy", "auto")
      }
      if let langCode, !langCode.isEmpty { appendField("language", langCode) }
      body.append(Data("--\(boundary)\r\n".utf8))
      body.append(
        Data(
          "Content-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\r\n"
            .utf8))
      body.append(Data("Content-Type: audio/mp4\r\n\r\n".utf8))
      body.append(audioData)
      body.append(Data("\r\n--\(boundary)--\r\n".utf8))

      var request = URLRequest(url: endpoint)
      request.httpMethod = "POST"
      request.timeoutInterval = 180
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
      request.setValue(
        "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
      let (data, response) = try await URLSession.shared.data(for: request)
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      return (code, data)
    }

    let preferredFormat =
      (diarize && effectiveModel == .gpt4oTranscribeDiarize) ? "diarized_json" : "verbose_json"
    var (code, data) = try await perform(format: preferredFormat)
    if code == 400 {
      (code, data) = try await perform(format: "json")
    }
    guard (200..<300).contains(code) else {
      let message = String(data: data, encoding: .utf8) ?? ""
      throw TranscriptionError.httpFailure(code, String(message.prefix(240)))
    }

    struct OpenAIPayload: Decodable {
      struct Segment: Decodable {
        let start: Double?
        let end: Double?
        let text: String?
        let speaker: String?
      }
      let text: String?
      let segments: [Segment]?
    }

    let decoded = try JSONDecoder().decode(OpenAIPayload.self, from: data)
    if let segments = decoded.segments, !segments.isEmpty {
      let lines = segments.compactMap { seg -> TranscriptLine? in
        let rawText = (seg.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else { return nil }
        let start = max(0, seg.start ?? 0)
        let end = max(start, seg.end ?? start)
        return TranscriptLine(
          startOffset: start, endOffset: end,
          wallClock: segmentStart.addingTimeInterval(start),
          text: rawText,
          speaker: diarize ? seg.speaker : nil)
      }
      if !lines.isEmpty { return lines }
    }
    let full = (decoded.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !full.isEmpty else { return [] }
    return [TranscriptLine(startOffset: 0, endOffset: 0, wallClock: segmentStart, text: full)]
  }

  // MARK: - Google Gemini Interactions API (`gemini-3.5-transcribe` & Multimodal 3.8 / 4)

  private static func transcribeWithGemini(
    audioURL: URL,
    segmentStart: Date,
    model: GeminiTranscriptionModel,
    locale: String,
    diarize: Bool,
    apiKey: String
  ) async throws -> [TranscriptLine] {
    guard let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")
    else {
      throw TranscriptionError.invalidResponse("Invalid Gemini Interactions URL")
    }
    let audioData = try Data(contentsOf: audioURL)
    let ext = audioURL.pathExtension.lowercased()
    let mimeType =
      switch ext {
      case "wav": "audio/wav"
      case "mp3": "audio/mp3"
      case "flac": "audio/flac"
      case "ogg": "audio/ogg"
      case "aac": "audio/aac"
      default: "audio/m4a"
      }

    let audioItem: [String: Any] = [
      "type": "audio",
      "data": audioData.base64EncodedString(),
      "mime_type": mimeType,
    ]

    let payload: [String: Any]
    if model.isDedicatedASR {
      let modeConfig: Any =
        diarize
        ? ["type": "verbatim", "diarization_mode": "speaker"]
        : "smart"
      payload = [
        "model": model.rawValue,
        "input": [audioItem],
        "generation_config": [
          "transcription_config": [
            "mode": modeConfig
          ]
        ],
      ]
    } else {
      let speakerInstruction =
        diarize
        ? "Identify distinct speakers consistently as Speaker 1, Speaker 2, etc., and format every line strictly as [MM:SS] [Speaker 1] transcribed text."
        : "Output one utterance per line formatted strictly as [MM:SS] transcribed text."
      let prompt = """
        Transcribe all spoken speech in this audio verbatim. Keep original languages accurately \
        (especially Chinese and English mixed speech; primary locale hint: \(locale)). \
        Ignore silence, breathing, and mechanical clicks. \
        \(speakerInstruction) \
        If there is no intelligible speech, output an empty response.
        """
      payload = [
        "model": model.rawValue,
        "input": [
          ["type": "text", "text": prompt],
          audioItem,
        ],
      ]
    }

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 180
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
    request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let (data, response) = try await URLSession.shared.data(for: request)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      let message = String(data: data, encoding: .utf8) ?? ""
      throw TranscriptionError.httpFailure(code, String(message.prefix(240)))
    }
    if model.isDedicatedASR, diarize,
      let annotatedLines = GeminiInteractionsParser.extractWordAnnotatedLines(
        from: data, segmentStart: segmentStart),
      !annotatedLines.isEmpty
    {
      return annotatedLines
    }
    let rawText = try GeminiInteractionsParser.extractText(from: data)
    return parseTimestampedLines(rawText, segmentStart: segmentStart)
  }

  /// Extracts optional speaker prefixes such as `[Speaker 1] text`, `spk_1: text`, `说话人 2：text`.
  static func splitSpeakerPrefix(from text: String) -> (speaker: String?, text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let bracketPattern = #"^\[((?:Speaker|spk|SPEAKER|说话人)[\s_\-]*[A-Za-z0-9]+)\]\s*[:：]?\s*(.+)$"#
    if let regex = try? NSRegularExpression(pattern: bracketPattern),
      let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
      let sRange = Range(match.range(at: 1), in: trimmed),
      let tRange = Range(match.range(at: 2), in: trimmed)
    {
      return (String(trimmed[sRange]), String(trimmed[tRange]).trimmingCharacters(in: .whitespaces))
    }
    let colonPattern = #"^((?:Speaker|spk|SPEAKER|说话人)[\s_\-]*[A-Za-z0-9]+)\s*[:：]\s*(.+)$"#
    if let regex = try? NSRegularExpression(pattern: colonPattern),
      let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
      let sRange = Range(match.range(at: 1), in: trimmed),
      let tRange = Range(match.range(at: 2), in: trimmed)
    {
      return (String(trimmed[sRange]), String(trimmed[tRange]).trimmingCharacters(in: .whitespaces))
    }
    return (nil, trimmed)
  }

  static func parseTimestampedLines(_ text: String, segmentStart: Date) -> [TranscriptLine] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let regex = try? NSRegularExpression(
      pattern: #"^\s*\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]\s*(.+)$"#)
    var lines: [TranscriptLine] = []
    for rawLine in trimmed.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !line.isEmpty else { continue }
      if let regex,
        let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
        let mRange = Range(match.range(at: 2), in: line),
        let sRange = Range(match.range(at: 3), in: line),
        let tRange = Range(match.range(at: 4), in: line),
        let mins = Int(line[mRange]),
        let secs = Int(line[sRange])
      {
        let hours: Int = {
          guard match.range(at: 1).location != NSNotFound,
            let hRange = Range(match.range(at: 1), in: line)
          else { return 0 }
          return Int(line[hRange]) ?? 0
        }()
        let offset = Double(hours * 3600 + mins * 60 + secs)
        let rawContent = String(line[tRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let (speaker, content) = splitSpeakerPrefix(from: rawContent)
        guard !content.isEmpty else { continue }
        lines.append(
          TranscriptLine(
            startOffset: offset, endOffset: offset,
            wallClock: segmentStart.addingTimeInterval(offset),
            text: content, speaker: speaker))
      } else {
        let lastOffset = lines.last?.endOffset ?? 0
        let (speaker, content) = splitSpeakerPrefix(from: line)
        guard !content.isEmpty else { continue }
        lines.append(
          TranscriptLine(
            startOffset: lastOffset, endOffset: lastOffset,
            wallClock: segmentStart.addingTimeInterval(lastOffset),
            text: content, speaker: speaker))
      }
    }
    return lines
  }
}

// MARK: - Provider Response Parsers

nonisolated enum DoubaoResponseParser {
  /// Accepts speaker IDs returned as either JSON string (`"speaker_0"`, `"1"`) or integer (`0`, `1`).
  struct FlexibleSpeakerID: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
      let c = try decoder.singleValueContainer()
      if let s = try? c.decode(String.self) {
        value = s
      } else if let n = try? c.decode(Int.self) {
        value = String(n)
      } else {
        value = ""
      }
    }
  }

  struct Response: Decodable {
    struct Result: Decodable {
      struct Utterance: Decodable {
        struct Word: Decodable {
          let text: String?
          let start_time: Double?
          let end_time: Double?
        }
        struct Additions: Decodable {
          let speaker: FlexibleSpeakerID?
          let speaker_id: FlexibleSpeakerID?
          let spk: FlexibleSpeakerID?
        }
        let text: String?
        let start_time: Double?
        let end_time: Double?
        let speaker: FlexibleSpeakerID?
        let speaker_id: FlexibleSpeakerID?
        let additions: Additions?
        let words: [Word]?
      }
      let text: String?
      let utterances: [Utterance]?
    }
    let code: Int?
    let message: String?
    let text: String?
    let result: Result?
  }

  static func extractLines(from data: Data, segmentStart: Date) throws -> [TranscriptLine] {
    let decoded = try JSONDecoder().decode(Response.self, from: data)
    if let code = decoded.code, code != 0 && code != 1000 && code != 20_000_000 {
      throw TranscriptionError.httpFailure(code, decoded.message ?? "Doubao ASR error")
    }
    if let utterances = decoded.result?.utterances, !utterances.isEmpty {
      var lines: [TranscriptLine] = []
      for u in utterances {
        let text = (u.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        let start = max(0, (u.start_time ?? 0) / 1000.0)
        let end = max(start, (u.end_time ?? (start * 1000.0)) / 1000.0)
        let rawSpeaker =
          u.additions?.speaker?.value
          ?? u.additions?.speaker_id?.value
          ?? u.additions?.spk?.value
          ?? u.speaker?.value
          ?? u.speaker_id?.value
        // If no cloud speaker tag is present and the utterance spans multiple sentences, split into
        // sentence-level lines using Doubao's word-level timestamps so downstream CoreML speaker
        // diarization aligns transitions precisely at sentence boundaries (never mid-sentence).
        if SpeakerIdentity.normalize(rawSpeaker) == nil {
          let split = splitUtteranceIntoSentences(
            text: text, start: start, end: end, words: u.words ?? [], segmentStart: segmentStart)
          lines.append(contentsOf: split)
        } else {
          lines.append(
            TranscriptLine(
              startOffset: start, endOffset: end,
              wallClock: segmentStart.addingTimeInterval(start),
              text: text,
              speaker: rawSpeaker))
        }
      }
      if !lines.isEmpty { return lines }
    }
    let fallback = (decoded.result?.text ?? decoded.text ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !fallback.isEmpty else { return [] }
    return [TranscriptLine(startOffset: 0, endOffset: 0, wallClock: segmentStart, text: fallback)]
  }

  /// Splits a long Doubao utterance into sentence-level `TranscriptLine`s with exact word-level
  /// start/end timestamps (falling back to proportional character-length interpolation when
  /// word timestamps aren't returned).
  private static func splitUtteranceIntoSentences(
    text: String,
    start: Double,
    end: Double,
    words: [Response.Result.Utterance.Word],
    segmentStart: Date
  ) -> [TranscriptLine] {
    let sentences = SentenceSplitter.split(text)
    guard sentences.count > 1 else {
      return [
        TranscriptLine(
          startOffset: start, endOffset: end,
          wallClock: segmentStart.addingTimeInterval(start),
          text: text, speaker: nil)
      ]
    }

    // Build normalized word timeline (filtering invalid entries)
    struct TimedWord {
      let norm: String
      let start: Double
      let end: Double
    }
    let timedWords: [TimedWord] = words.compactMap { w in
      guard let raw = w.text else { return nil }
      let norm = SentenceSplitter.normalizeForMatch(raw)
      guard !norm.isEmpty, let st = w.start_time, let en = w.end_time else { return nil }
      let s = max(start, st / 1000.0)
      let e = max(s, en / 1000.0)
      return TimedWord(norm: norm, start: s, end: e)
    }

    let totalChars = max(1, sentences.reduce(0) { $0 + max(1, $1.count) })
    let spanDur = max(0, end - start)
    var charCursor = 0
    var wordCursor = 0
    var out: [TranscriptLine] = []

    for sentence in sentences {
      let sNorm = SentenceSplitter.normalizeForMatch(sentence)
      var matchedStart: Double?
      var matchedEnd: Double?

      if !timedWords.isEmpty && !sNorm.isEmpty {
        var remaining = sNorm
        var idx = wordCursor
        var firstIdx: Int?
        var lastIdx: Int?
        while idx < timedWords.count && !remaining.isEmpty {
          let w = timedWords[idx].norm
          if remaining.hasPrefix(w) {
            if firstIdx == nil { firstIdx = idx }
            lastIdx = idx
            remaining.removeFirst(w.count)
            idx += 1
          } else if let range = remaining.range(of: w),
            remaining.distance(from: remaining.startIndex, to: range.lowerBound) <= 3
          {
            if firstIdx == nil { firstIdx = idx }
            lastIdx = idx
            remaining = String(remaining[range.upperBound...])
            idx += 1
          } else if firstIdx == nil && idx - wordCursor < 3 {
            // Skip stray filler word not kept in punctuated text
            idx += 1
          } else {
            break
          }
        }
        if let f = firstIdx, let l = lastIdx {
          matchedStart = timedWords[f].start
          matchedEnd = timedWords[l].end
          wordCursor = l + 1
        }
      }

      let propStart = start + spanDur * (Double(charCursor) / Double(totalChars))
      charCursor += max(1, sentence.count)
      let propEnd = start + spanDur * (Double(charCursor) / Double(totalChars))

      let lineStart = matchedStart ?? propStart
      let lineEnd = max(lineStart, matchedEnd ?? propEnd)
      out.append(
        TranscriptLine(
          startOffset: lineStart,
          endOffset: lineEnd,
          wallClock: segmentStart.addingTimeInterval(lineStart),
          text: sentence,
          speaker: nil))
    }
    return out
  }
}

/// Shared bilingual (Chinese + English) sentence boundary splitter used by ASR parsers and local diarizer.
nonisolated enum SentenceSplitter {
  private static let abbreviations: Set<String> = [
    "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e", "u.s", "u.k",
  ]

  /// Splits text at sentence-ending punctuation (`.?!。？！`), handling Doubao's occasional missing
  /// space after `.` (e.g. `two jobs.yeah.you're`) while preserving decimals (`0.3.0`) and abbreviations (`Mr.`).
  static func split(_ text: String) -> [String] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let chars = Array(trimmed)
    var results: [String] = []
    var start = 0

    func isCJKTerminal(_ c: Character) -> Bool {
      c == "。" || c == "？" || c == "！"
    }
    func isASCIITerminal(_ c: Character) -> Bool {
      c == "." || c == "?" || c == "!"
    }

    var i = 0
    while i < chars.count {
      let c = chars[i]
      if isCJKTerminal(c) {
        while i + 1 < chars.count && (isCJKTerminal(chars[i + 1]) || "”’」』)".contains(chars[i + 1])) {
          i += 1
        }
        let piece = String(chars[start...i]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !piece.isEmpty { results.append(piece) }
        i += 1
        while i < chars.count && chars[i].isWhitespace { i += 1 }
        start = i
        continue
      }

      if isASCIITerminal(c) {
        let prevIsDigit = i > 0 && chars[i - 1].isNumber
        let nextIsDigit = i + 1 < chars.count && chars[i + 1].isNumber
        // Never break decimal numbers like 3.5 or version strings like 0.3.0
        if c == "." && prevIsDigit && nextIsDigit {
          i += 1
          continue
        }
        // Check common abbreviations before `.`
        if c == "." {
          let wordStart = (start..<i).reversed().first { chars[$0].isWhitespace }.map { $0 + 1 } ?? start
          let prevWord = String(chars[wordStart..<i]).lowercased()
          if abbreviations.contains(prevWord) {
            i += 1
            continue
          }
          // Avoid breaking domain/file extensions like `apple.com` where the dot is followed by a short TLD
          if i + 1 < chars.count && chars[i + 1].isLetter && i > 0 && chars[i - 1].isLetter {
            // Look ahead to the next token after `.`
            var k = i + 1
            while k < chars.count && chars[k].isLetter { k += 1 }
            let nextTok = String(chars[(i + 1)..<k]).lowercased()
            let tlds: Set<String> = ["com", "org", "net", "io", "ai", "dev", "app", "cn", "gov", "edu", "wav", "m4a", "md"]
            if tlds.contains(nextTok) {
              i += 1
              continue
            }
          }
        }
        // Consume ellipsis `...` or closing quotes `."`
        while i + 1 < chars.count && (isASCIITerminal(chars[i + 1]) || "\"'”’)".contains(chars[i + 1])) {
          i += 1
        }
        let nextIsBoundary = (i + 1 >= chars.count) || chars[i + 1].isWhitespace || chars[i + 1].isLetter
        if nextIsBoundary {
          let piece = String(chars[start...i]).trimmingCharacters(in: .whitespacesAndNewlines)
          if !piece.isEmpty { results.append(piece) }
          i += 1
          while i < chars.count && chars[i].isWhitespace { i += 1 }
          start = i
          continue
        }
      }
      i += 1
    }

    if start < chars.count {
      let tail = String(chars[start..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !tail.isEmpty { results.append(tail) }
    }
    return results
  }

  static func normalizeForMatch(_ raw: String) -> String {
    var out = ""
    out.reserveCapacity(raw.count)
    for scalar in raw.lowercased().unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value) {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }
}

/// Minimal standard Gzip helper backed by macOS system `libz` for Volcengine SAUC V3 WebSocket framing.
nonisolated enum DoubaoGzip {
  static func compress(_ input: Data) throws -> Data {
    var stream = z_stream()
    let initStatus = deflateInit2_(
      &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED,
      MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else {
      throw TranscriptionError.invalidResponse("zlib deflateInit2 failed (\(initStatus))")
    }
    defer { deflateEnd(&stream) }

    var output = Data()
    let chunkSize = 16_384
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    var status: Int32 = Z_OK

    input.withUnsafeBytes { rawBuf in
      stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawBuf.bindMemory(to: Bytef.self).baseAddress)
      stream.avail_in = uInt(input.count)

      repeat {
        let produced: Int = buffer.withUnsafeMutableBytes { outBuf in
          stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
          stream.avail_out = uInt(chunkSize)
          status = deflate(&stream, Z_FINISH)
          return chunkSize - Int(stream.avail_out)
        }
        if produced > 0 {
          output.append(buffer, count: produced)
        }
      } while status == Z_OK
    }

    guard status == Z_STREAM_END else {
      throw TranscriptionError.invalidResponse("zlib deflate failed (\(status))")
    }
    return output
  }

  static func decompress(_ input: Data) throws -> Data {
    guard !input.isEmpty else { return Data() }
    var stream = z_stream()
    let initStatus = inflateInit2_(
      &stream, MAX_WBITS + 32,
      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else {
      throw TranscriptionError.invalidResponse("zlib inflateInit2 failed (\(initStatus))")
    }
    defer { inflateEnd(&stream) }

    var output = Data()
    let chunkSize = 16_384
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    var status: Int32 = Z_OK

    input.withUnsafeBytes { rawBuf in
      stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawBuf.bindMemory(to: Bytef.self).baseAddress)
      stream.avail_in = uInt(input.count)

      repeat {
        let produced: Int = buffer.withUnsafeMutableBytes { outBuf in
          stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
          stream.avail_out = uInt(chunkSize)
          status = inflate(&stream, Z_NO_FLUSH)
          return chunkSize - Int(stream.avail_out)
        }
        if produced > 0 {
          output.append(buffer, count: produced)
        }
        if status == Z_BUF_ERROR && produced == 0 { break }
      } while status == Z_OK
    }

    guard status == Z_STREAM_END || !output.isEmpty else {
      throw TranscriptionError.invalidResponse("zlib inflate failed (\(status))")
    }
    return output
  }
}

/// Volcengine Speech ASR V3 SAUC Binary WebSocket protocol encoder/decoder.
nonisolated enum DoubaoSAUCProtocol {
  enum ServerFrame: Equatable, Sendable {
    case response(isLast: Bool, json: Data)
    case error(code: UInt32, message: String)
  }

  static func encodeFullClientRequest(jsonPayload: Data) throws -> Data {
    let gz = try DoubaoGzip.compress(jsonPayload)
    var frame = Data(capacity: 8 + gz.count)
    // Byte 0: proto v1 (1) | header size 4 bytes (1) = 0x11
    // Byte 1: FULL_CLIENT_REQUEST (1) | NO_SEQUENCE (0) = 0x10
    // Byte 2: JSON (1) | GZIP (1) = 0x11
    // Byte 3: Reserved = 0x00
    frame.append(contentsOf: [0x11, 0x10, 0x11, 0x00])
    appendBigEndian(UInt32(gz.count), to: &frame)
    frame.append(gz)
    return frame
  }

  static func encodeAudioChunk(_ pcmChunk: Data, isLast: Bool) throws -> Data {
    let gz = try DoubaoGzip.compress(pcmChunk)
    var frame = Data(capacity: 8 + gz.count)
    // Byte 1: AUDIO_ONLY_REQUEST (2) | NEG_SEQUENCE (2) if final else NO_SEQUENCE (0)
    // Byte 2: RAW (0) | GZIP (1) = 0x01
    let typeAndFlags: UInt8 = isLast ? 0x22 : 0x20
    frame.append(contentsOf: [0x11, typeAndFlags, 0x01, 0x00])
    appendBigEndian(UInt32(gz.count), to: &frame)
    frame.append(gz)
    return frame
  }

  static func decodeServerFrame(_ data: Data) throws -> ServerFrame {
    guard data.count >= 4 else {
      throw TranscriptionError.invalidResponse("SAUC frame too short (\(data.count) bytes)")
    }
    let headerSize = Int(data[0] & 0x0F) * 4
    guard headerSize >= 4, data.count >= headerSize else {
      throw TranscriptionError.invalidResponse("Invalid SAUC header size")
    }
    let messageType = (data[1] >> 4) & 0x0F
    let flags = data[1] & 0x0F
    let compression = data[2] & 0x0F

    switch messageType {
    case 0x09:  // FULL_SERVER_RESPONSE
      var offset = headerSize
      if (flags & 0x01) != 0 {
        guard offset + 4 <= data.count else {
          throw TranscriptionError.invalidResponse("Truncated SAUC sequence")
        }
        offset += 4
      }
      let isLast = (flags & 0x02) != 0
      guard offset + 4 <= data.count else {
        throw TranscriptionError.invalidResponse("Truncated SAUC payload length")
      }
      let payloadLen = Int(readBigEndianUInt32(data, at: offset))
      offset += 4
      let end = min(data.count, offset + payloadLen)
      let rawPayload = Data(data[offset..<end])
      let decoded =
        compression == 0x01 ? try DoubaoGzip.decompress(rawPayload) : rawPayload
      return .response(isLast: isLast, json: decoded)

    case 0x0F:  // SERVER_ERROR_RESPONSE
      var offset = headerSize
      guard offset + 8 <= data.count else {
        throw TranscriptionError.invalidResponse("Truncated SAUC error frame")
      }
      let code = readBigEndianUInt32(data, at: offset)
      let msgLen = Int(readBigEndianUInt32(data, at: offset + 4))
      offset += 8
      let end = min(data.count, offset + msgLen)
      let rawMsg = Data(data[offset..<end])
      let decoded = compression == 0x01 ? (try? DoubaoGzip.decompress(rawMsg)) ?? rawMsg : rawMsg
      let text = String(data: decoded, encoding: .utf8) ?? "SAUC error \(code)"
      return .error(code: code, message: text)

    default:
      return .response(isLast: false, json: Data())
    }
  }

  private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
  }

  private static func readBigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
    let b0 = UInt32(data[offset]) << 24
    let b1 = UInt32(data[offset + 1]) << 16
    let b2 = UInt32(data[offset + 2]) << 8
    let b3 = UInt32(data[offset + 3])
    return b0 | b1 | b2 | b3
  }
}

nonisolated enum GeminiInteractionsParser {
  struct InteractionsResponse: Decodable {
    struct Annotation: Decodable {
      let type: String?
      let text: String?
      let speaker: String?
      let start_offset: String?
      let end_offset: String?
      let start_index: Int?
      let end_index: Int?
    }
    struct Step: Decodable {
      struct ContentItem: Decodable {
        let type: String?
        let text: String?
        let annotations: [Annotation]?
      }
      let type: String?
      let content: [ContentItem]?
    }
    struct OutputItem: Decodable {
      let type: String?
      let text: String?
      let annotations: [Annotation]?
    }
    let output_text: String?
    let outputs: [OutputItem]?
    let steps: [Step]?
  }

  /// Extracts speaker-attributed turns from Gemini 3.5 Transcribe's `word_info` annotations
  /// (per Interactions API v1beta: `steps[].content[].annotations` with `type == "word_info"`).
  static func extractWordAnnotatedLines(from data: Data, segmentStart: Date) -> [TranscriptLine]? {
    guard let decoded = try? JSONDecoder().decode(InteractionsResponse.self, from: data) else {
      return nil
    }
    var contentBlocks: [(fullText: String, words: [InteractionsResponse.Annotation])] = []
    for step in decoded.steps ?? [] where step.type == "model_output" || step.type == nil {
      for item in step.content ?? [] where item.type == "text" || item.type == nil {
        let words = (item.annotations ?? []).filter { $0.type == "word_info" }
        if !words.isEmpty {
          contentBlocks.append((item.text ?? "", words))
        }
      }
    }
    if contentBlocks.isEmpty {
      for item in decoded.outputs ?? [] where item.type == "text" || item.type == nil {
        let words = (item.annotations ?? []).filter { $0.type == "word_info" }
        if !words.isEmpty {
          contentBlocks.append((item.text ?? "", words))
        }
      }
    }
    guard !contentBlocks.isEmpty else { return nil }

    // Only use word annotations when at least one word actually carries a speaker label.
    let hasAnySpeaker = contentBlocks.contains { block in
      block.words.contains { SpeakerIdentity.normalize($0.speaker) != nil }
    }
    guard hasAnySpeaker else { return nil }

    var lines: [TranscriptLine] = []
    for block in contentBlocks {
      struct Run {
        let speaker: String?
        var words: [InteractionsResponse.Annotation]
      }
      var runs: [Run] = []
      for word in block.words {
        let spk = SpeakerIdentity.normalize(word.speaker)
        if let last = runs.last, last.speaker == spk {
          runs[runs.count - 1].words.append(word)
        } else {
          runs.append(Run(speaker: spk, words: [word]))
        }
      }

      let utf8 = Array(block.fullText.utf8)
      let canSliceUTF8 =
        !utf8.isEmpty
        && runs.allSatisfy { run in
          guard let first = run.words.first?.start_index, let last = run.words.last?.end_index else {
            return false
          }
          return first >= 0 && last >= first && last <= utf8.count
        }

      for (idx, run) in runs.enumerated() {
        let text: String
        if canSliceUTF8, let s = run.words.first?.start_index {
          let nextStart =
            idx + 1 < runs.count ? (runs[idx + 1].words.first?.start_index ?? utf8.count) : utf8.count
          let e = max(s, min(utf8.count, nextStart))
          text = String(decoding: utf8[s..<e], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
          var built = ""
          for w in run.words {
            let piece = (w.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if !built.isEmpty, let a = built.last, let b = piece.first, a.isASCII && b.isASCII,
              !",.!?;:)]}".contains(b)
            {
              built += " "
            }
            built += piece
          }
          text = built
        }
        guard !text.isEmpty else { continue }
        let startSec = parseGoogleDuration(run.words.first?.start_offset) ?? (lines.last?.endOffset ?? 0)
        let endSec = max(startSec, parseGoogleDuration(run.words.last?.end_offset) ?? startSec)
        lines.append(
          TranscriptLine(
            startOffset: startSec, endOffset: endSec,
            wallClock: segmentStart.addingTimeInterval(startSec),
            text: text, speaker: run.speaker))
      }
    }
    return lines.isEmpty ? nil : lines
  }

  private static func parseGoogleDuration(_ raw: String?) -> Double? {
    guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
      return nil
    }
    if s.hasSuffix("s") { s.removeLast() }
    guard let v = Double(s), v.isFinite, v >= 0 else { return nil }
    return v
  }

  struct LegacyResponse: Decodable {
    struct Candidate: Decodable {
      struct Content: Decodable {
        struct Part: Decodable { let text: String? }
        let parts: [Part]?
      }
      let content: Content?
    }
    let candidates: [Candidate]?
  }

  static func extractText(from data: Data) throws -> String {
    if let decoded = try? JSONDecoder().decode(InteractionsResponse.self, from: data) {
      if let direct = decoded.output_text?.trimmingCharacters(in: .whitespacesAndNewlines),
        !direct.isEmpty
      {
        return direct
      }
      if let steps = decoded.steps {
        var parts: [String] = []
        for step in steps where step.type == "model_output" || step.type == nil {
          for item in step.content ?? [] where item.type == "text" || item.type == nil {
            if let text = item.text { parts.append(text) }
          }
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
      }
      if let outputs = decoded.outputs {
        var parts: [String] = []
        for item in outputs where item.type == "text" || item.type == nil {
          if let text = item.text { parts.append(text) }
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
      }
    }
    let legacy = try JSONDecoder().decode(LegacyResponse.self, from: data)
    let parts = legacy.candidates?.first?.content?.parts ?? []
    return parts.compactMap(\.text).joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
