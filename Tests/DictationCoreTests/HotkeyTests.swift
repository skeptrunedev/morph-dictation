import Testing
@testable import DictationCore

@Test func accidentalTapAndHold() {
    var gesture = HotkeyGesture(mode: .hold)
    #expect(gesture.down(at: 0) == [.begin(.hold)])
    #expect(gesture.down(at: 0.1, isRepeat: true).isEmpty)
    #expect(gesture.up(at: 0.199) == [.cancel])
    #expect(gesture.down(at: 1) == [.begin(.hold)])
    #expect(gesture.up(at: 1.2001) == [.finish])
    #expect(gesture.down(at: 2) == [.begin(.hold)])
    #expect(gesture.up(at: 2.21) == [.finish])
}
@Test func doubleTapStartsHandsFreeAndNextTapStops() {
    var gesture = HotkeyGesture()
    #expect(gesture.down(at: 0) == [.begin(.hold)])
    #expect(gesture.up(at: 0.08) == [.cancel])
    #expect(gesture.down(at: 0.2) == [.begin(.handsFree)])
    #expect(gesture.up(at: 0.25).isEmpty)
    #expect(gesture.down(at: 3) == [.finish])
    #expect(gesture.up(at: 3.1).isEmpty)
}
@Test func handsFreeOnlyAndEscape() {
    var gesture = HotkeyGesture(mode: .handsFree)
    #expect(gesture.down(at: 0).isEmpty)
    #expect(gesture.up(at: 0.05).isEmpty)
    #expect(gesture.down(at: 0.3) == [.begin(.handsFree)])
    #expect(gesture.escape() == [.cancel])
    #expect(gesture.up(at: 0.4).isEmpty)
    #expect(gesture.escape().isEmpty)
}
@Test func lateSecondTapAndModifierSides() {
    var gesture = HotkeyGesture()
    _ = gesture.down(at: 0); _ = gesture.up(at: 0.08)
    #expect(gesture.down(at: 0.301) == [.begin(.hold)])
    #expect(HotkeyGesture.isDown(key: .rightOption, flags: 0x80040))
    #expect(!HotkeyGesture.isDown(key: .rightOption, flags: 0x80020))
    #expect(HotkeyGesture.isDown(key: .fn, flags: 0x800000))
}
