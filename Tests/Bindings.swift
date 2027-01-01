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

            let double = Shortcut.doubleTap(key)
            precondition(double.valid && double.isDoubleTap && double != Shortcut(key))
            let dStrokes = double.strokes
            precondition(dStrokes.map(\.key) == [key, key, key, key])
            precondition(dStrokes.map(\.pressed) == [true, false, true, false])
            precondition(dStrokes.map(\.flags) == [modifier, [], modifier, []])
            precondition(dStrokes.allSatisfy(\.modifier))
            let expectedBit = SidedModifiers.spec(forKeyCode: key)?.deviceBit ?? 0
            precondition(dStrokes.map(\.deviceBits) == [expectedBit, 0, expectedBit, 0])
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
        let doubleF5 = Shortcut.doubleTap(96)
        let numpad1 = Shortcut(83)
        precondition(fnSpace.valid && rightCtrl1.valid && f5Key.valid && doubleF5.valid && numpad1.valid)
        precondition(doubleF5.strokes.map(\.key) == [96, 96, 96, 96])
        precondition(doubleF5.strokes.map(\.pressed) == [true, false, true, false])
        precondition(doubleF5.strokes.allSatisfy { !$0.modifier && $0.flags.isEmpty })

        // Double-tap validation guards & coexistence with single-tap of the same key.
        precondition(!Shortcut(6, .maskCommand, tapCount: 2).valid)
        precondition(!Shortcut(0, tapCount: 2).valid)
        precondition(!Shortcut(36, tapCount: 2).valid)
        precondition(!Shortcut(59, tapCount: 0).valid)
        precondition(!Shortcut(59, tapCount: 3).valid)
        precondition(!Shortcut(Shortcut.modifierChordKey, sided: [.leftControl, .leftOption], tapCount: 2).valid)
        let singleLeftCtrl = Shortcut(59)
        let doubleLeftCtrl = Shortcut.doubleTap(59)
        let doubleRightOpt = Shortcut.doubleTap(61)
        precondition(bindings.assign(doubleLeftCtrl, to: .dictate))
        precondition(bindings.assign(singleLeftCtrl, to: .send))
        precondition(bindings.assign(doubleRightOpt, to: .undo))
        precondition(!bindings.assign(doubleLeftCtrl, to: .send))

        bindings.save(to: defaults)
        let reloadedDouble = Bindings.load(from: defaults)
        precondition(reloadedDouble == bindings)
        precondition(reloadedDouble[.dictate].isDoubleTap && reloadedDouble[.dictate].key == 59)
        precondition(!reloadedDouble[.send].isDoubleTap && reloadedDouble[.send].key == 59)
        precondition(reloadedDouble[.undo].isDoubleTap && reloadedDouble[.undo].key == 61)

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
        var badTapCount = saved
        badTapCount["dictate"] = ["enabled": true, "shortcut": ["key": 59, "modifiers": 0, "tapCount": 3]]
        for bad in [duplicate, missing, invalid, badTapCount] {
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
