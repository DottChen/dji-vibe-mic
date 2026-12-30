import ServiceManagement

/// macOS owns this setting, so read it live instead of keeping a second copy.
enum LoginItem {
  static var status: SMAppService.Status { SMAppService.mainApp.status }

  static func toggle() throws {
    switch status {
    case .enabled: try SMAppService.mainApp.unregister()
    case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
    default:
      try SMAppService.mainApp.register()
      if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
  }
}
