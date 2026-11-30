import Foundation

public struct HotkeyGesture: Sendable {
    public enum Action: Equatable, Sendable { case begin(RecordingMode), finish, cancel }
    private enum State: Sendable {
        case idle, firstTapHeld(TimeInterval), hold(TimeInterval)
        case waitingTap(TimeInterval), handsFreeActivationHeld, handsFree, stopHeld
    }
    private var state = State.idle
    public var mode: HotkeyMode
    public init(mode: HotkeyMode = .both) { self.mode = mode }
    public mutating func down(at time: TimeInterval, isRepeat: Bool = false) -> [Action] {
        guard !isRepeat else { return [] }
        switch state {
        case .idle:
            if mode == .handsFree { state = .firstTapHeld(time); return [] }
            state = .hold(time); return [.begin(.hold)]
        case .waitingTap(let firstDown):
            if mode != .hold, time - firstDown <= 0.3 {
                state = .handsFreeActivationHeld; return [.begin(.handsFree)]
            }
            state = .idle; return down(at: time)
        case .handsFree:
            state = .stopHeld; return [.finish]
        default: return []
        }
    }
    public mutating func up(at time: TimeInterval) -> [Action] {
        switch state {
        case .hold(let down):
            if time - down < 0.2 {
                state = mode == .both ? .waitingTap(down) : .idle; return [.cancel]
            }
            state = .idle; return [.finish]
        case .firstTapHeld(let down): state = time - down < 0.2 ? .waitingTap(down) : .idle; return []
        case .handsFreeActivationHeld: state = .handsFree; return []
        case .stopHeld: state = .idle; return []
        default: return []
        }
    }
    public mutating func escape() -> [Action] {
        let active: Bool
        switch state { case .hold, .handsFree, .handsFreeActivationHeld: active = true; default: active = false }
        state = .idle
        return active ? [.cancel] : []
    }
    public mutating func reset() { state = .idle }
    public static func isDown(key: Hotkey, flags: UInt64) -> Bool {
        switch key { case .rightOption: return flags & 0x40 != 0; case .fn: return flags & 0x800000 != 0 }
    }
}
