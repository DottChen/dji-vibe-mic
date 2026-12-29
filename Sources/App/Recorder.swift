import AppKit
import RemoteCore
import SwiftUI

struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    let onChange: (Shortcut) -> Bool
    let onRecording: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(frame: .zero)
        button.bezelStyle = .rounded
        button.target = button
        button.action = #selector(RecorderButton.toggleRecording)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.config = self
        button.isEnabled = context.environment.isEnabled
        if !button.isEnabled { button.stop() }
        button.updateLabel()
    }

    static func dismantleNSView(_ button: RecorderButton, coordinator: ()) { button.stop() }

    final class RecorderButton: NSButton {
        var config: ShortcutRecorder?
        private var monitor: Any?
        private var candidate: UInt16?
        private var fnHeld = false
        private var issue: String?
        override var acceptsFirstResponder: Bool { true }

        func updateLabel() {
            guard let config else { return }
            let recording = monitor != nil
            title = recording ? issue ?? "按下快捷键…" : config.shortcut.keycaps.joined()
            setAccessibilityLabel(recording ? title : "修改快捷键，当前为" + config.shortcut.spoken)
            toolTip = recording ? "按 Esc 取消录制" : "点按后输入快捷键，也可单独按 Fn 等修饰键"
            setAccessibilityHelp(toolTip)
        }

        @objc func toggleRecording() {
            if monitor != nil { stop(); return }
            guard let window, window.isKeyWindow, window.makeFirstResponder(self) else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, self.monitor != nil else { return event }
                guard let window = self.window, window.isKeyWindow,
                    window.firstResponder === self, event.window === window
                else { self.stop(); return event }
                if event.type == .keyDown || event.type == .flagsChanged {
                    self.record(event)
                    return nil
                }
                if event.type != .leftMouseDown || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.stop()
                }
                return event
            }
            guard monitor != nil else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResigned(_:)), name: NSWindow.didResignKeyNotification, object: window)
            updateLabel()
            config?.onRecording(true)
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            stop()
            return true
        }

        @objc private func windowResigned(_ notification: Notification) { stop() }

        func stop() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            self.monitor = nil
            candidate = nil
            fnHeld = false
            issue = nil
            updateLabel()
            config?.onRecording(false)
        }

        private func record(_ event: NSEvent) {
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let key = event.keyCode
            if event.type == .keyDown {
                candidate = nil
                guard !event.isARepeat else { return }
                if key == 53 && flags.intersection(Shortcut.mask).isEmpty { stop(); return }
                if fnHeld {
                    issue = "Fn 只能单独使用"
                    updateLabel()
                    return
                }
                commit(Shortcut(key, flags))
            } else if let modifier = Shortcut(key).standalone {
                let active = flags.intersection(Shortcut.mask.union(.maskSecondaryFn))
                if modifier == .maskSecondaryFn { fnHeld = active.contains(modifier) }
                if active.contains(modifier) {
                    candidate = active == modifier ? key : nil
                } else if candidate == key && active.isEmpty {
                    candidate = nil
                    commit(Shortcut(key))
                } else {
                    candidate = nil
                }
            } else {
                candidate = nil
            }
        }

        private func commit(_ shortcut: Shortcut) {
            if !shortcut.valid {
                issue = "请加修饰键"
            } else if config?.onChange(shortcut) == true {
                stop()
                return
            } else {
                issue = "快捷键已占用"
            }
            updateLabel()
        }
    }
}
