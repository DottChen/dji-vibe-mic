import AppKit
import Foundation
import Security

nonisolated struct UpdateVersion: Comparable, Equatable, CustomStringConvertible, Sendable {
  let components: [Int]
  let prerelease: String?

  init?(_ raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let regex = try? NSRegularExpression(pattern: #"(\d+\.\d+(?:\.\d+)*)(?:-([0-9A-Za-z.-]+))?"#),
      let match = regex.firstMatch(
        in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
      let coreRange = Range(match.range(at: 1), in: trimmed)
    else { return nil }
    let numeric = trimmed[coreRange].split(separator: ".").compactMap { Int($0) }
    guard !numeric.isEmpty else { return nil }
    components = numeric
    if match.range(at: 2).location != NSNotFound,
      let preRange = Range(match.range(at: 2), in: trimmed)
    {
      prerelease = String(trimmed[preRange])
    } else {
      prerelease = nil
    }
  }

  var description: String {
    let base = components.map(String.init).joined(separator: ".")
    return prerelease.map { "\(base)-\($0)" } ?? base
  }

  static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
    let count = max(lhs.components.count, rhs.components.count)
    for i in 0..<count {
      let a = i < lhs.components.count ? lhs.components[i] : 0
      let b = i < rhs.components.count ? rhs.components[i] : 0
      if a != b { return a < b }
    }
    switch (lhs.prerelease, rhs.prerelease) {
    case (nil, nil): return false
    case (_?, nil): return true
    case (nil, _?): return false
    case (let a?, let b?): return a < b
    }
  }
}

nonisolated struct ReleaseAsset: Decodable, Equatable, Sendable {
  let name: String
  let browserDownloadURL: URL
  let size: Int

  enum CodingKeys: String, CodingKey {
    case name
    case browserDownloadURL = "browser_download_url"
    case size
  }
}

nonisolated struct GitHubRelease: Decodable, Sendable {
  let tagName: String
  let name: String?
  let body: String?
  let htmlURL: URL
  let draft: Bool
  let prerelease: Bool
  let assets: [ReleaseAsset]

  enum CodingKeys: String, CodingKey {
    case tagName = "tag_name"
    case name
    case body
    case htmlURL = "html_url"
    case draft
    case prerelease
    case assets
  }
}

final class Updater {
  nonisolated static let repository = "lovin-studio/dji-vibe-mic"

  private var busy = false
  private var progressPanel: NSPanel?
  private var progressLabel: NSTextField?

  var isBusy: Bool { busy }

  nonisolated static var currentVersionString: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
  }

  nonisolated static var currentArch: String {
    #if arch(arm64)
      return "arm64"
    #else
      return "x86_64"
    #endif
  }

  nonisolated static func selectAsset(from assets: [ReleaseAsset], arch: String = currentArch)
    -> ReleaseAsset?
  {
    let zips = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
    if let exact = zips.first(where: { $0.name.lowercased().contains(arch.lowercased()) }) {
      return exact
    }
    if let universal = zips.first(where: { $0.name.lowercased().contains("universal") }) {
      return universal
    }
    return zips.first
  }

  func check(model: AppModel, prepareShutdown: @escaping (@escaping @MainActor () -> Void) -> Void) {
    let lang = model.language
    if model.preview {
      presentAlert(
        title: lang.text("离线预览模式", "Offline Preview"),
        message: lang.text("离线预览不会连接网络检查更新。", "Offline preview does not check for updates."),
        button: lang.text("好的", "OK")
      )
      return
    }
    guard !busy else {
      progressPanel?.makeKeyAndOrderFront(nil)
      return
    }
    busy = true
    showProgress(lang.text("正在检查更新…", "Checking for updates…"), lang: lang)

    Task { [weak self] in
      guard let self else { return }
      do {
        let release = try await Self.fetchLatestRelease()
        self.hideProgress()
        guard let remote = UpdateVersion(release.tagName),
          let local = UpdateVersion(Self.currentVersionString)
        else {
          self.busy = false
          self.presentAlert(
            title: lang.text("无法解析版本号", "Unable to Parse Version"),
            message: lang.text(
              "远端版本标记为「\(release.tagName)」，当前版本为 \(Self.currentVersionString)。",
              "Remote tag is \"\(release.tagName)\", current version is \(Self.currentVersionString)."
            ),
            button: lang.text("好的", "OK")
          )
          return
        }

        if remote <= local {
          self.busy = false
          self.presentAlert(
            title: lang.text("已是最新版本", "You're Up to Date"),
            message: lang.text(
              "当前安装的 VibeMic（v\(local)）已经是最新版本。",
              "VibeMic v\(local) is currently the newest version available."
            ),
            button: lang.text("好的", "OK")
          )
          return
        }

        guard let asset = Self.selectAsset(from: release.assets) else {
          self.busy = false
          self.presentAlert(
            title: lang.text("发现新版本 v\(remote)", "Update Available (v\(remote))"),
            message: lang.text(
              "该版本未附带适用于 \(Self.currentArch) 的 .zip 更新包，请前往 GitHub Releases 手动下载。",
              "No .zip update archive for \(Self.currentArch) was attached to this release."
            ),
            button: lang.text("打开页面", "Open Release Page"),
            secondary: lang.text("取消", "Cancel"),
            onPrimary: { NSWorkspace.shared.open(release.htmlURL) }
          )
          return
        }

        let notes = Self.summarize(release.body, lang: lang)
        let sizeMB = String(format: "%.1f MB", Double(asset.size) / 1_048_576.0)
        let prompt = lang.text(
          "当前版本：v\(local)\n最新版本：v\(remote)（\(sizeMB)）\n\n\(notes)",
          "Current version: v\(local)\nLatest version: v\(remote) (\(sizeMB))\n\n\(notes)"
        )
        self.presentAlert(
          title: lang.text("发现新版本 v\(remote)", "VibeMic v\(remote) is Available"),
          message: prompt,
          button: lang.text("下载并安装", "Download & Install"),
          secondary: lang.text("稍后", "Later"),
          onPrimary: { [weak self] in
            self?.downloadAndInstall(asset: asset, version: remote, lang: lang, prepareShutdown: prepareShutdown)
          },
          onSecondary: { [weak self] in
            self?.busy = false
          }
        )
      } catch {
        self.hideProgress()
        self.busy = false
        self.presentAlert(
          title: lang.text("检查更新失败", "Update Check Failed"),
          message: error.localizedDescription,
          button: lang.text("好的", "OK")
        )
      }
    }
  }

  private func downloadAndInstall(
    asset: ReleaseAsset,
    version: UpdateVersion,
    lang: AppLanguage,
    prepareShutdown: @escaping (@escaping @MainActor () -> Void) -> Void
  ) {
    let targetURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
    let parentURL = targetURL.deletingLastPathComponent()
    let fm = FileManager.default
    guard targetURL.pathExtension == "app",
      fm.isWritableFile(atPath: targetURL.path),
      fm.isWritableFile(atPath: parentURL.path)
    else {
      busy = false
      presentAlert(
        title: lang.text("无法在当前位置更新", "Cannot Update at Current Location"),
        message: lang.text(
          "当前应用位于只读目录（\(targetURL.path)）。请先将其拖入「应用程序」文件夹后再使用自动更新。",
          "The app is running from a read-only location (\(targetURL.path)). Move it to /Applications first."
        ),
        button: lang.text("好的", "OK")
      )
      return
    }

    showProgress(
      lang.text("正在下载 v\(version) 并校验签名…", "Downloading v\(version) and verifying signature…"),
      lang: lang
    )

    Task { [weak self] in
      guard let self else { return }
      do {
        let prepared = try await Self.downloadAndVerify(asset: asset)
        self.showProgress(lang.text("正在安装并重启…", "Installing and relaunching…"), lang: lang)
        prepareShutdown {
          do {
            try Self.launchSwapHelper(
              targetApp: targetURL,
              stagedApp: prepared.appURL,
              workDir: prepared.workDir
            )
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
              Darwin.exit(0)
            }
          } catch {
            try? FileManager.default.removeItem(at: prepared.workDir)
            self.hideProgress()
            self.busy = false
            self.presentAlert(
              title: lang.text("安装失败", "Installation Failed"),
              message: error.localizedDescription,
              button: lang.text("好的", "OK")
            )
          }
        }
      } catch {
        self.hideProgress()
        self.busy = false
        self.presentAlert(
          title: lang.text("更新失败", "Update Failed"),
          message: error.localizedDescription,
          button: lang.text("好的", "OK")
        )
      }
    }
  }

  private enum UpdateError: LocalizedError {
    case httpStatus(Int)
    case noRelease
    case extractFailed
    case missingAppBundle
    case bundleIDMismatch(expected: String, actual: String)
    case signatureInvalid
    case missingTeamID
    case teamIDMismatch(expected: String, actual: String)

    var errorDescription: String? {
      switch self {
      case .httpStatus(let code):
        return "GitHub API returned HTTP \(code)."
      case .noRelease:
        return "No published release found at github.com/\(Updater.repository)."
      case .extractFailed:
        return "Failed to extract the downloaded update archive."
      case .missingAppBundle:
        return "No .app bundle was found inside the update archive."
      case .bundleIDMismatch(let expected, let actual):
        return "Bundle identifier mismatch (expected \(expected), got \(actual))."
      case .signatureInvalid:
        return "The downloaded app failed strict code signature verification."
      case .missingTeamID:
        return "The downloaded app is not signed with a valid Apple Developer Team ID."
      case .teamIDMismatch(let expected, let actual):
        return "Developer Team ID mismatch (expected \(expected), got \(actual))."
      }
    }
  }

  nonisolated private static func githubRequest(url: URL, api: Bool = false) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    if api {
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    }
    request.setValue("VibeMic/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
    return request
  }

  nonisolated static func tag(fromReleaseURL url: URL) -> String? {
    let parts = url.pathComponents
    guard let idx = parts.firstIndex(of: "tag"), idx + 1 < parts.count else { return nil }
    let value = parts[idx + 1]
    return value.isEmpty ? nil : value
  }

  nonisolated private static func fetchLatestManifest() async -> GitHubRelease? {
    let url = URL(string: "https://github.com/\(repository)/releases/latest/download/latest.json")!
    guard let (data, response) = try? await URLSession.shared.data(for: githubRequest(url: url)),
      let http = response as? HTTPURLResponse, http.statusCode == 200,
      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
      !release.draft
    else { return nil }
    return release
  }

  nonisolated private static func fetchLatestViaWebRedirect() async -> GitHubRelease? {
    let latestURL = URL(string: "https://github.com/\(repository)/releases/latest")!
    var request = githubRequest(url: latestURL)
    request.httpMethod = "HEAD"
    guard let (_, response) = try? await URLSession.shared.data(for: request),
      let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode),
      let finalURL = http.url,
      let tag = tag(fromReleaseURL: finalURL),
      let version = UpdateVersion(tag)
    else { return nil }

    let candidateNames = [
      "VibeMic-\(version)-macOS-\(currentArch).zip",
      "Vibe-Mic-3-\(version)-macOS-\(currentArch).zip",
    ]
    var assets: [ReleaseAsset] = []
    for assetName in candidateNames {
      let assetURL = URL(
        string: "https://github.com/\(repository)/releases/download/\(tag)/\(assetName)")!
      var head = githubRequest(url: assetURL)
      head.httpMethod = "HEAD"
      if let (_, assetResp) = try? await URLSession.shared.data(for: head),
        let assetHTTP = assetResp as? HTTPURLResponse, (200..<300).contains(assetHTTP.statusCode)
      {
        let size = max(0, Int(assetHTTP.expectedContentLength))
        assets.append(ReleaseAsset(name: assetName, browserDownloadURL: assetURL, size: size))
        break
      }
    }

    return GitHubRelease(
      tagName: tag,
      name: "VibeMic \(tag)",
      body: nil,
      htmlURL: finalURL,
      draft: false,
      prerelease: false,
      assets: assets
    )
  }

  nonisolated private static func fetchLatestRelease() async throws -> GitHubRelease {
    if let manifest = await fetchLatestManifest() { return manifest }
    if let web = await fetchLatestViaWebRedirect() { return web }

    let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    let (data, response) = try await URLSession.shared.data(
      for: githubRequest(url: latestURL, api: true))
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 200 {
      return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }
    if status == 404 {
      let listURL = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=10")!
      let (listData, listResp) = try await URLSession.shared.data(
        for: githubRequest(url: listURL, api: true))
      let listStatus = (listResp as? HTTPURLResponse)?.statusCode ?? 0
      guard listStatus == 200 else { throw UpdateError.httpStatus(listStatus) }
      let releases = try JSONDecoder().decode([GitHubRelease].self, from: listData)
      if let first = releases.first(where: { !$0.draft }) { return first }
      throw UpdateError.noRelease
    }
    throw UpdateError.httpStatus(status)
  }

  nonisolated private static func downloadAndVerify(asset: ReleaseAsset) async throws
    -> (workDir: URL, appURL: URL)
  {
    let fm = FileManager.default
    let workDir = fm.temporaryDirectory.appendingPathComponent(
      "VibeMicUpdate-\(UUID().uuidString)", isDirectory: true)
    let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
    try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

    do {
      let request = githubRequest(url: asset.browserDownloadURL)
      let (tempZip, response) = try await URLSession.shared.download(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else { throw UpdateError.httpStatus(status) }

      let localZip = workDir.appendingPathComponent(asset.name)
      try fm.moveItem(at: tempZip, to: localZip)

      let unzip = Process()
      unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      unzip.arguments = ["-x", "-k", localZip.path, extractDir.path]
      try unzip.run()
      unzip.waitUntilExit()
      guard unzip.terminationStatus == 0 else { throw UpdateError.extractFailed }

      let items = try fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
      guard let appURL = items.first(where: { $0.pathExtension == "app" }) else {
        throw UpdateError.missingAppBundle
      }

      let expectedID = Bundle.main.bundleIdentifier ?? "io.github.dji-vibe-mic.mic3"
      let actualID = Bundle(url: appURL)?.bundleIdentifier ?? ""
      guard actualID == expectedID else {
        throw UpdateError.bundleIDMismatch(expected: expectedID, actual: actualID)
      }

      try verifySignature(of: appURL)
      return (workDir, appURL)
    } catch {
      try? fm.removeItem(at: workDir)
      throw error
    }
  }

  nonisolated static func teamIdentifier(of appURL: URL) -> String? {
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
      let code = staticCode
    else { return nil }
    var infoCF: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
      let info = infoCF as? [String: Any]
    else { return nil }
    return info[kSecCodeInfoTeamIdentifier as String] as? String
  }

  nonisolated private static func verifySignature(of appURL: URL) throws {
    let verify = Process()
    verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    verify.arguments = ["--verify", "--strict", "--deep", appURL.path]
    verify.standardOutput = Pipe()
    verify.standardError = Pipe()
    try verify.run()
    verify.waitUntilExit()
    guard verify.terminationStatus == 0 else { throw UpdateError.signatureInvalid }

    guard let actualTeam = teamIdentifier(of: appURL), !actualTeam.isEmpty else {
      throw UpdateError.missingTeamID
    }
    if let currentTeam = teamIdentifier(of: Bundle.main.bundleURL), !currentTeam.isEmpty,
      actualTeam != currentTeam
    {
      throw UpdateError.teamIDMismatch(expected: currentTeam, actual: actualTeam)
    }
  }

  nonisolated private static func launchSwapHelper(
    targetApp: URL, stagedApp: URL, workDir: URL
  ) throws {
    let script = """
      pid="$1"
      target="$2"
      staged="$3"
      workdir="$4"
      backup="${target}.updating-backup.$$"
      i=0
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      /usr/bin/xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true
      if mv "$target" "$backup"; then
        if mv "$staged" "$target"; then
          rm -rf "$backup"
          /usr/bin/open -n "$target"
        else
          mv "$backup" "$target" 2>/dev/null || true
        fi
      fi
      rm -rf "$workdir"
      """
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = [
      "-c", script, "vibe-mic-updater",
      String(ProcessInfo.processInfo.processIdentifier),
      targetApp.path,
      stagedApp.path,
      workDir.path,
    ]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
  }

  nonisolated private static func summarize(_ body: String?, lang: AppLanguage) -> String {
    let cleaned = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.isEmpty {
      return lang.text("点击「下载并安装」后会自动校验开发者签名并重启应用。", "Click Download & Install to verify signature and relaunch.")
    }
    if cleaned.count <= 400 { return cleaned }
    return String(cleaned.prefix(400)) + "…"
  }

  private func showProgress(_ text: String, lang: AppLanguage) {
    if progressPanel == nil {
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 84),
        styleMask: [.titled],
        backing: .buffered, defer: false
      )
      panel.title = lang.text("软件更新", "Software Update")
      panel.isReleasedWhenClosed = false
      panel.appearance = NSAppearance(named: .darkAqua)
      panel.center()

      let container = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
      let spinner = NSProgressIndicator(frame: NSRect(x: 20, y: 30, width: 20, height: 20))
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)

      let label = NSTextField(labelWithString: text)
      label.frame = NSRect(x: 50, y: 31, width: 250, height: 20)
      label.lineBreakMode = .byTruncatingTail

      container.addSubview(spinner)
      container.addSubview(label)
      panel.contentView = container
      progressPanel = panel
      progressLabel = label
    }
    progressPanel?.title = lang.text("软件更新", "Software Update")
    progressLabel?.stringValue = text
    NSApp.activate(ignoringOtherApps: true)
    progressPanel?.makeKeyAndOrderFront(nil)
  }

  private func hideProgress() {
    progressPanel?.orderOut(nil)
  }

  private func presentAlert(
    title: String,
    message: String,
    button: String,
    secondary: String? = nil,
    onPrimary: (() -> Void)? = nil,
    onSecondary: (() -> Void)? = nil
  ) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: button)
    if let secondary { alert.addButton(withTitle: secondary) }
    let response = alert.runModal()
    if response == .alertFirstButtonReturn {
      onPrimary?()
    } else {
      onSecondary?()
    }
  }
}
