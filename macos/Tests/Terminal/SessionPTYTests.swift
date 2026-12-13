import Darwin
import Testing
@testable import Ghostty

struct SessionPTYTests {
    @Test func failedReflowRestoresGeometryBeforeRetryAndStopsOnIOFailure() throws {
        let device = SessionPTY()
        let pair = try #require(device.open(rows: 2, columns: 10, width: 100, height: 40))
        defer { Darwin.close(pair.child); device.close() }
        let original = winsize(ws_row: 2, ws_col: 10, ws_xpixel: 100, ws_ypixel: 40)
        let target = winsize(ws_row: 3, ws_col: 1000, ws_xpixel: 10000, ws_ypixel: 60)
        func observed(_ size: winsize) -> Bool {
            var current = winsize()
            return ioctl(pair.child, TIOCGWINSZ, &current) == 0 && current.ws_row == size.ws_row &&
                current.ws_col == size.ws_col && current.ws_xpixel == size.ws_xpixel && current.ws_ypixel == size.ws_ypixel
        }
        for failure in [SessionPTY.ResizeResult.outOfMemory, .invalid, .inconsistent] {
            let result = device.resize(from: original, to: target, retry: true) {
                #expect(observed(target))
                return failure
            }
            #expect(result == (failure == .outOfMemory ? .retry : failure))
            #expect(observed(original))
        }
        let exhausted = device.resize(from: original, to: target, retry: false) { .outOfMemory }
        #expect(exhausted == .outOfMemory && observed(original))
        let success = device.resize(from: original, to: target, retry: true) { .committed }
        #expect(success == .committed && observed(target))
        let file = Darwin.open("/dev/null", O_RDONLY)
        defer { Darwin.close(file) }
        try #require(dup2(file, pair.control) >= 0)
        let rejected = device.resize(from: target, to: original, retry: true) {
            Issue.record("Invalid PTY must not change the grid")
            return .committed
        }
        #expect(rejected == .ioctlFailed)
    }

    @Test func nativeOwnerConfiguresAndClosesOnlyItsEndpoint() throws {
        let device = SessionPTY()
        #expect(device.name == nil)
        let pair = try #require(device.open(rows: 25, columns: 97, width: 970, height: 450))
        defer { Darwin.close(pair.child) }
        #expect(device.open(rows: 1, columns: 1, width: 1, height: 1) == nil)
        let name = try #require(device.name)
        #expect(name.hasPrefix("/dev/"))
        var size = winsize()
        #expect(ioctl(pair.child, TIOCGWINSZ, &size) == 0)
        #expect(size.ws_row == 25 && size.ws_col == 97)
        #expect(size.ws_xpixel == 970 && size.ws_ypixel == 450)
        var attributes = termios()
        #expect(tcgetattr(pair.child, &attributes) == 0)
        #expect(attributes.c_iflag & tcflag_t(IUTF8) != 0)
        #expect(fcntl(pair.child, F_GETFD) & FD_CLOEXEC != 0)
        #expect(fcntl(pair.control, F_GETFD) & FD_CLOEXEC != 0)

        device.close()
        device.close()
        #expect(device.name == nil)
        #expect(device.foregroundPID == nil)
        #expect(fcntl(pair.child, F_GETFD) >= 0)
    }
}
