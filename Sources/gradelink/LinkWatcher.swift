import Darwin
import Foundation
import GradeLinkCore

/// Reports when the MacBook appears on or leaves the Thunderbolt cable, and whether GradeLink is open there.
final class LinkWatcher: @unchecked Sendable {
    private let host: String
    private let onChange: @MainActor (Bool) -> Void
    private let onReceiver: @MainActor (Bool) -> Void
    private let lock = NSLock()
    private var looksForReceiver = true

    /// Off while streaming: the receiver takes one connection, and a probe would be the next in line.
    func setLooksForReceiver(_ on: Bool) { lock.withLock { looksForReceiver = on } }

    init(host: String, onChange: @escaping @MainActor (Bool) -> Void, onReceiver: @escaping @MainActor (Bool) -> Void) {
        self.onReceiver = onReceiver
        self.host = host
        self.onChange = onChange
    }

    func start() {
        Thread { [self] in
            var link = LinkState()
            while true {
                // Before the presence event, so an open receiver starts the stream instead of the question.
                let looks = lock.withLock { looksForReceiver }
                let answer = Self.probe(host, port: 22)
                let receiver = answer != .none && looks ? Self.probe(host, port: ThunderboltBridge.port) == .open : nil
                let change = link.update(reachable: answer != .none)
                // Performed in every run loop mode, because the question is a modal loop.
                RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                    MainActor.assumeIsolated {
                        if let receiver { self.onReceiver(receiver) }
                        if let change { self.onChange(change) }
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
                Thread.sleep(forTimeInterval: 1.5)
            }
        }.start()
    }

    private enum Answer { case none, refused, open }

    /// A refused connection is an answer too: the Mac is there even when nothing listens.
    private static func probe(_ host: String, port: UInt16) -> Answer {
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1, let fd = try? ThunderboltBridge.makeSocket() else { return .none }
        defer { close(fd) }
        var timeout: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &timeout, socklen_t(MemoryLayout<Int32>.size))
        var address = ThunderboltBridge.socketAddress(target, port: port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result == 0 { return .open }
        return errno == ECONNREFUSED ? .refused : .none
    }
}
