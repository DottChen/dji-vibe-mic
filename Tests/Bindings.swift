import CoreGraphics
import Foundation
import RemoteCore

@main
struct BindingChecks {
    static func main() throws {
        let domain = "bindings.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }

        var bindings = Bindings.load(from: defaults)
        precondition(bindings == Bindings())
        precondition(TapAction.allCases.allSatisfy(bindings.enabled))
        precondition(bindings[.dictate].strokes.map(\.key) == [63, 63])
        precondition(bindings[.send] == Shortcut(36))
        precondition(bindings[.undo] == Shortcut(6, .maskCommand))
        bindings.save(to: defaults)
        precondition(Bindings.load(from: defaults) == bindings)

        for (key, modifier) in Shortcut.modifierKeys {
            let strokes = Shortcut(key).strokes
            precondition(strokes.map(\.pressed) == [true, false])
            precondition(strokes.map(\.flags) == [modifier, []])
            precondition(strokes.allSatisfy(\.modifier))
        }
        bindings.setEnabled(false, for: .send)
        precondition(!bindings.assign(Shortcut(36), to: .dictate))
        precondition(!bindings.assign(Shortcut(0), to: .dictate))
        precondition(!bindings.assign(Shortcut(63, .maskCommand), to: .send))
        precondition(bindings[.dictate] == Shortcut(63))
        precondition(bindings.assign(Shortcut(2, [.maskControl, .maskAlternate]), to: .dictate))
        precondition(bindings[.dictate].strokes.map(\.key) == [59, 58, 2, 2, 58, 59])
        let ctrlOpt = Shortcut.modifierChord([.maskControl, .maskAlternate])
        precondition(ctrlOpt.valid && ctrlOpt.isModifierChord)
        precondition(!Shortcut.modifierChord([]).valid)
        precondition(!Shortcut.modifierChord([.maskControl]).valid)
        precondition(!Shortcut.modifierChord([.maskControl, .maskSecondaryFn]).valid)
        precondition(ctrlOpt.strokes.map(\.key) == [59, 58, 58, 59])
        precondition(ctrlOpt.strokes.map(\.pressed) == [true, true, false, false])
        precondition(ctrlOpt.strokes.map(\.flags) == [
            .maskControl, [.maskControl, .maskAlternate], .maskControl, [],
        ])
        precondition(ctrlOpt.strokes.allSatisfy(\.modifier))
        precondition(bindings.assign(ctrlOpt, to: .dictate))
        precondition(!bindings.assign(ctrlOpt, to: .send))
        precondition(bindings.assign(Shortcut(61), to: .send))
        precondition(!bindings.enabled(.send))

        // Full left/right modifier distinction, F-keys, numbers, numpad, and Fn combos.
        let leftCmdZ = Shortcut(6, sided: .leftCommand)
        let rightCmdZ = Shortcut(6, sided: .rightCommand)
        precondition(leftCmdZ.valid && rightCmdZ.valid && leftCmdZ != rightCmdZ)
        precondition(leftCmdZ.strokes.map(\.key) == [55, 6, 6, 55])
        precondition(rightCmdZ.strokes.map(\.key) == [54, 6, 6, 54])
        precondition(rightCmdZ.strokes[0].deviceBits == 0x0010)
        precondition(leftCmdZ.strokes[0].deviceBits == 0x0008)

        let lrChord = Shortcut.modifierChord(sided: [.leftControl, .rightOption])
        precondition(lrChord.valid && lrChord.isModifierChord)
        precondition(lrChord.strokes.map(\.key) == [59, 61, 61, 59])
        precondition(lrChord.strokes[1].deviceBits == (0x0001 | 0x0040))

        let bothShifts = Shortcut.modifierChord(sided: [.leftShift, .rightShift])
        precondition(bothShifts.valid && bothShifts.strokes.map(\.key) == [56, 60, 60, 56])
        precondition(bothShifts.strokes[2].flags == .maskShift && bothShifts.strokes[2].deviceBits == 0x0002)
        precondition(bothShifts.strokes[3].flags.isEmpty && bothShifts.strokes[3].deviceBits == 0)

        let fnSpace = Shortcut(49, sided: .fn)
        let rightCtrl1 = Shortcut(18, sided: .rightControl)
        let f5Key = Shortcut(96)
        let numpad1 = Shortcut(83)
        precondition(fnSpace.valid && rightCtrl1.valid && f5Key.valid && numpad1.valid)
        precondition(bindings.assign(rightCmdZ, to: .undo))
        precondition(bindings.assign(leftCmdZ, to: .send))
        precondition(bindings.assign(lrChord, to: .dictate))

        bindings.save(to: defaults)
        precondition(Bindings.load(from: defaults) == bindings)

        let key = "bindings.v1"
        let data = defaults.data(forKey: key)!
        let saved = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var duplicate = saved
        duplicate["dictate"] = saved["send"]
        var missing = saved
        missing.removeValue(forKey: "undo")
        var invalid = saved
        invalid["undo"] = ["enabled": true, "shortcut": ["key": 2, "modifiers": 1]]
        for bad in [duplicate, missing, invalid] {
            defaults.set(try JSONSerialization.data(withJSONObject: bad), forKey: key)
            checkSafeFallback(defaults)
        }
        defaults.set(Data([0xff]), forKey: key)
        checkSafeFallback(defaults)
        defaults.set("wrong type", forKey: key)
        checkSafeFallback(defaults)
        print("Bindings passed: defaults, chords, toggles, conflicts, persistence, corrupt preferences")
    }

    static func checkSafeFallback(_ defaults: UserDefaults) {
        let safe = Bindings.load(from: defaults)
        for action in TapAction.allCases {
            precondition(!safe.enabled(action) && safe[action] == .standard(action))
        }
    }
}
