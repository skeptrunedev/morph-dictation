import Foundation
import Darwin

/// Observe actual process exit, not a quit request or an arbitrary delay.
/// Used only by the relaunch helper (wait() blocks its dedicated process).
public final class ProcessExitMonitor {
    private let descriptor: Int32
    private let alreadyExited: Bool
    public init(pid: pid_t) throws {
        guard pid > 1, pid != getpid() else { throw POSIXError(.EINVAL) }
        let descriptor = kqueue()
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        self.descriptor = descriptor
        var event = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        if kevent(descriptor, &event, 1, nil, 0, nil) == -1 {
            let failure = errno
            if failure == ESRCH { alreadyExited = true; return }
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        alreadyExited = false
    }
    deinit { close(descriptor) }
    public func wait() throws {
        if alreadyExited { return }
        var event = kevent()
        while true {
            let count = kevent(descriptor, nil, 0, &event, 1, nil)
            if count == -1, errno == EINTR { continue }
            guard count == 1 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard event.flags & UInt16(EV_ERROR) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: Int32(event.data)) ?? .EIO)
            }
            guard event.fflags & UInt32(NOTE_EXIT) != 0 else { continue }
            return
        }
    }
}
