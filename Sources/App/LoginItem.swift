import AppKit
import ServiceManagement

/// macOS owns this setting, so read it live instead of keeping a second copy.
enum LoginItem {
  static var status: SMAppService.Status { SMAppService.mainApp.status }

  static func title(_ l: AppLanguage) -> String {
    status == .requiresApproval
      ? l.text("登录时自动启动（需在系统设置中允许）", "Open at Login (allow in System Settings)")
      : l.text("登录时自动启动", "Open at Login")
  }

  static func toggle(_ l: AppLanguage) {
    do {
      switch status {
      case .enabled: try SMAppService.mainApp.unregister()
      case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
      default:
        try SMAppService.mainApp.register()
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      }
    } catch {
      let alert = NSAlert()
      alert.messageText = l.text("无法更改登录时启动", "Unable to Change Open at Login")
      alert.informativeText = error.localizedDescription
      alert.addButton(withTitle: l.text("好的", "OK"))
      NSApp.activate(ignoringOtherApps: true)
      alert.runModal()
    }
  }
}
