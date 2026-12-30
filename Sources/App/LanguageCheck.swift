import Foundation
import RemoteCore

extension MenuApp {
  static func checkLanguage() {
    precondition(AppLanguage.preferred(["zh-Hans-CN", "en"]) == .chinese)
    precondition(AppLanguage.preferred(["ja-JP", "zh-HK"]) == .chinese)
    precondition(AppLanguage.preferred(["en-GB", "zh-Hans"]) == .english)
    precondition(AppLanguage.preferred(["ja-JP"]) == .english)
    precondition(AppLanguage.preferred([]) == .english)

    func hasHan(_ text: String) -> Bool {
      text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }
    func checkPair(_ zh: String, _ en: String) {
      precondition(hasHan(zh) && !hasHan(en) && !en.isEmpty)
    }
    for code: UInt16 in [49, 54, 55, 71, 114] {
      let shortcut = Shortcut(code)
      checkPair(shortcut.keycaps(in: .chinese).joined(), shortcut.keycaps(in: .english).joined())
      checkPair(shortcut.spoken(in: .chinese), shortcut.spoken(in: .english))
    }
    for code: UInt16 in [36, 48, 51, 76, 117, 123, 124, 125, 126] {
      let shortcut = Shortcut(code)
      checkPair(shortcut.spoken(in: .chinese), shortcut.spoken(in: .english))
    }

    for issue in DeviceIssue.allCases {
      checkPair(issue.title(.chinese), issue.title(.english))
      checkPair(issue.advice(.chinese), issue.advice(.english))
    }

    let suite = "VibeMic3.LanguageCheck.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    // Persist the opposite of the system choice to detect accidental fallback.
    let preferred = AppLanguage.preferred()
    let saved: AppLanguage = preferred == .chinese ? .english : .chinese
    let model = AppModel(defaults: defaults)
    precondition(!model.listensOnLaunch && !model.selectsMic && model.telemetry == nil)
    model.startOnLaunch()
    precondition(!model.running)
    model.setListensOnLaunch(true)
    precondition(!model.running && model.language == preferred)
    let space = Shortcut(49)
    precondition(model.assign(space, to: .dictate))
    model.setEnabled(false, for: .send)
    let bindings = model.bindings
    model.setLanguage(saved)
    precondition(defaults.string(forKey: AppLanguage.defaultsKey) == saved.rawValue)
    let reopened = AppModel(defaults: defaults)
    precondition(!reopened.running && reopened.language == saved && reopened.bindings == bindings)

    precondition(reopened.listensOnLaunch)

    let stored = defaults.persistentDomain(forName: suite)! as NSDictionary
    func checkIsolation() {
      precondition(stored.isEqual(to: defaults.persistentDomain(forName: suite)!))
    }
    let preview = AppModel(preview: true, defaults: defaults)
    precondition(preview.language == preferred && preview.bindings == Bindings())
    precondition(!preview.receiverConnected && !preview.powerConnected)
    precondition(preview.triggerCount == 0 && preview.lastTrigger == nil)
    precondition(!preview.listensOnLaunch)
    preview.setListensOnLaunch(true)
    preview.startOnLaunch()
    precondition(!preview.running)
    precondition(preview.assign(space, to: .dictate))
    preview.setEnabled(false, for: .send)
    preview.didSend(.dictate, key: space)

    // Change language after each simulated report without replaying the report or the press.
    for code in [Ready, Busy, Unsafe, NoSpace, WrongDevice, Interrupted, HardwareError] {
      preview.setLanguage(.chinese)
      preview.updatePower(Int32(code))
      let chinese = [preview.receiver, preview.power, preview.lastEvent]
      for _ in 0..<2 {
        preview.setLanguage(.english)
        checkIsolation()
        let english = [preview.receiver, preview.power, preview.lastEvent]
        for (zh, en) in zip(chinese, english) { checkPair(zh, en) }
        precondition(preview.powerConnected == (code == Ready) && !preview.receiverConnected)
        if code == Ready {
          precondition(preview.lastEvent.contains(space.keycaps(in: .english).joined()))
        }
        preview.setLanguage(.chinese)
        checkIsolation()
        precondition([preview.receiver, preview.power, preview.lastEvent] == chinese)
        precondition(preview.powerConnected == (code == Ready) && !preview.receiverConnected)
        precondition(preview.bindings == bindings && !preview.running)
        precondition(preview.triggerCount == 1 && preview.lastTrigger == .dictate)
      }
    }
    preview.reset()
    precondition(preview.language == .chinese && preview.bindings == Bindings())
    checkIsolation()

    reopened.reset()
    precondition(!reopened.running && reopened.language == saved && reopened.bindings == Bindings())
    precondition(defaults.string(forKey: AppLanguage.defaultsKey) == saved.rawValue)
    precondition(Bindings.load(from: defaults) == Bindings())
    precondition(reopened.listensOnLaunch)
    // With every button off, launch must stay paused even when the preference is on.
    for action in TapAction.allCases { reopened.setEnabled(false, for: action) }
    reopened.startOnLaunch()
    precondition(!reopened.running)
    print("PASS language preference, preview isolation, live status, shortcut labels and reset")
  }
}
