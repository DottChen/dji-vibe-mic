import Foundation

nonisolated struct APIKeyCheckResult: Equatable, Sendable {
  let ok: Bool
  let shortBadge: String
  let detail: String
}

/// Lightweight live API credential validator for OpenAI, Anthropic, Gemini, and Doubao Flash ASR.
nonisolated enum APIKeyValidator {
  static func validate(
    account: SecretAccount,
    key: String,
    doubaoModel: DoubaoTranscriptionModel,
    language: AppLanguage
  ) async -> APIKeyCheckResult {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return APIKeyCheckResult(ok: true, shortBadge: "", detail: "")
    }

    do {
      switch account {
      case .openAI:
        return try await validateOpenAI(key: trimmed, language: language)
      case .anthropic:
        return try await validateAnthropic(key: trimmed, language: language)
      case .gemini:
        return try await validateGemini(key: trimmed, language: language)
      case .doubao:
        return try await validateDoubao(credential: trimmed, model: doubaoModel, language: language)
      }
    } catch let urlErr as URLError {
      switch urlErr.code {
      case .timedOut:
        return APIKeyCheckResult(
          ok: false,
          shortBadge: language.text("请求超时", "Timeout"),
          detail: language.text("连接验证接口超时，请检查网络或代理设置", "Validation request timed out"))
      case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost:
        return APIKeyCheckResult(
          ok: false,
          shortBadge: language.text("网络不可达", "Network"),
          detail: urlErr.localizedDescription)
      default:
        return APIKeyCheckResult(
          ok: false,
          shortBadge: language.text("网络错误", "Network"),
          detail: urlErr.localizedDescription)
      }
    } catch {
      return APIKeyCheckResult(
        ok: false,
        shortBadge: language.text("验证失败", "Failed"),
        detail: error.localizedDescription)
    }
  }

  // MARK: - Provider Probes (Zero-Cost Model List or Minimal Silent WAV Probe)

  private static func validateOpenAI(key: String, language: AppLanguage) async throws
    -> APIKeyCheckResult
  {
    var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    req.httpMethod = "GET"
    req.timeoutInterval = 12
    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    return classifyStandardHTTP(statusCode: code, data: data, language: language)
  }

  private static func validateAnthropic(key: String, language: AppLanguage) async throws
    -> APIKeyCheckResult
  {
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
    req.httpMethod = "GET"
    req.timeoutInterval = 12
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    return classifyStandardHTTP(statusCode: code, data: data, language: language)
  }

  private static func validateGemini(key: String, language: AppLanguage) async throws
    -> APIKeyCheckResult
  {
    var req = URLRequest(
      url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!)
    req.httpMethod = "GET"
    req.timeoutInterval = 12
    req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    return classifyStandardHTTP(statusCode: code, data: data, language: language)
  }

  private static func validateDoubao(
    credential: String,
    model: DoubaoTranscriptionModel,
    language: AppLanguage
  ) async throws -> APIKeyCheckResult {
    if model.isStreamingWebSocket {
      do {
        _ = try await SpeechTranscriptionService.runDoubaoSAUCSession(
          pcmData: Data(count: 6_400),
          model: model,
          credential: credential,
          timeoutSeconds: 12)
        return APIKeyCheckResult(ok: true, shortBadge: "", detail: "")
      } catch let TranscriptionError.httpFailure(code, message) {
        return classifyDoubaoResponse(
          httpCode: code >= 100 && code < 600 ? code : 400,
          apiStatus: code >= 1000 ? "\(code)" : "",
          apiMessage: message,
          data: Data(),
          language: language)
      }
    }

    var req = URLRequest(
      url: URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")!)
    req.httpMethod = "POST"
    req.timeoutInterval = 12
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(model.rawValue, forHTTPHeaderField: "X-Api-Resource-Id")
    req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
    req.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
    for (header, value) in SpeechTranscriptionService.doubaoAuthHeaders(for: credential) {
      req.setValue(value, forHTTPHeaderField: header)
    }

    let payload: [String: Any] = [
      "user": ["uid": "vibemic-keycheck"],
      "audio": [
        "data": minimalSilentWAVData().base64EncodedString(),
        "format": "wav",
      ],
      "request": [
        "model_name": "bigmodel",
      ],
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let (data, response) = try await URLSession.shared.data(for: req)
    let http = response as? HTTPURLResponse
    let code = http?.statusCode ?? 0
    let apiStatus = http?.value(forHTTPHeaderField: "X-Api-Status-Code") ?? ""
    let apiMessage = http?.value(forHTTPHeaderField: "X-Api-Message") ?? ""
    return classifyDoubaoResponse(
      httpCode: code, apiStatus: apiStatus, apiMessage: apiMessage, data: data, language: language)
  }

  // MARK: - Deterministic Classifiers (Unit-Tested)

  static func classifyStandardHTTP(
    statusCode: Int, data: Data, language: AppLanguage
  ) -> APIKeyCheckResult {
    if (200..<300).contains(statusCode) {
      return APIKeyCheckResult(ok: true, shortBadge: "", detail: "")
    }
    let serverMsg = extractErrorMessage(from: data)
    let lower = serverMsg.lowercased()
    let short: String
    if statusCode == 401
      || lower.contains("api_key_invalid")
      || lower.contains("api key not valid")
      || lower.contains("invalid api key")
      || lower.contains("incorrect api key")
      || lower.contains("invalid x-api-key")
    {
      short = language.text("密钥无效", "Invalid Key")
    } else if statusCode == 403 {
      short = language.text("无权限", "Forbidden")
    } else if statusCode == 429 {
      short = language.text("限流/额度不足", "Quota / Limit")
    } else {
      short = language.text("验证失败 (\(statusCode))", "Error \(statusCode)")
    }
    let detail = serverMsg.isEmpty ? "HTTP \(statusCode)" : "HTTP \(statusCode): \(serverMsg)"
    return APIKeyCheckResult(ok: false, shortBadge: short, detail: detail)
  }

  static func classifyDoubaoResponse(
    httpCode: Int, apiStatus: String, apiMessage: String, data: Data, language: AppLanguage
  ) -> APIKeyCheckResult {
    // 20000000 = OK, 20000003 = Silent audio (confirms auth + resource permission passed!)
    if (200..<300).contains(httpCode),
      apiStatus.isEmpty || apiStatus == "20000000" || apiStatus == "20000003"
    {
      return APIKeyCheckResult(ok: true, shortBadge: "", detail: "")
    }
    let bodyMsg = extractErrorMessage(from: data)
    let detailMsg = !apiMessage.isEmpty ? apiMessage : bodyMsg
    let lower = detailMsg.lowercased()
    let short: String
    if httpCode == 401 || apiStatus == "45000010"
      || lower.contains("auth") || lower.contains("unauthorized")
      || lower.contains("invalid key") || lower.contains("token")
    {
      short = language.text("密钥无效", "Invalid Key")
    } else if httpCode == 403 || apiStatus == "45000030"
      || lower.contains("permission") || lower.contains("resource") || lower.contains("grant")
    {
      short = language.text("未开通/无权限", "No Access")
    } else if httpCode == 429 || lower.contains("quota") || lower.contains("limit") {
      short = language.text("额度/限流", "Quota / Limit")
    } else {
      let codeTag = apiStatus.isEmpty ? "\(httpCode)" : apiStatus
      short = language.text("验证失败", "Failed (\(codeTag))")
    }
    let prefix = apiStatus.isEmpty ? "HTTP \(httpCode)" : "[\(apiStatus)]"
    let detail = detailMsg.isEmpty ? prefix : "\(prefix) \(detailMsg)"
    return APIKeyCheckResult(ok: false, shortBadge: short, detail: detail)
  }

  static func extractErrorMessage(from data: Data) -> String {
    guard !data.isEmpty else { return "" }
    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
        return msg.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      if let msg = obj["message"] as? String {
        return msg.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      if let err = obj["error"] as? String {
        return err.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    return String(data: data, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .prefix(160)
      .description ?? ""
  }

  /// Generates a valid 0.2s 16 kHz 16-bit mono silent PCM WAV (6,444 bytes) for Doubao auth probes.
  static func minimalSilentWAVData() -> Data {
    let sampleRate: UInt32 = 16_000
    let channels: UInt16 = 1
    let bitsPerSample: UInt16 = 16
    let numSamples: UInt32 = 3_200  // 0.2 seconds
    let dataSize = numSamples * UInt32(channels) * UInt32(bitsPerSample / 8)
    let riffSize = 36 + dataSize
    let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
    let blockAlign = channels * (bitsPerSample / 8)

    var wav = Data(capacity: Int(44 + dataSize))
    func appendLE<T: FixedWidthInteger>(_ value: T) {
      var le = value.littleEndian
      withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
    }
    wav.append(contentsOf: "RIFF".utf8)
    appendLE(riffSize)
    wav.append(contentsOf: "WAVE".utf8)
    wav.append(contentsOf: "fmt ".utf8)
    appendLE(UInt32(16))
    appendLE(UInt16(1))  // PCM
    appendLE(channels)
    appendLE(sampleRate)
    appendLE(byteRate)
    appendLE(blockAlign)
    appendLE(bitsPerSample)
    wav.append(contentsOf: "data".utf8)
    appendLE(dataSize)
    wav.append(Data(count: Int(dataSize)))
    return wav
  }
}
