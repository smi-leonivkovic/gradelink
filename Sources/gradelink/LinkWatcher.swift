import Darwin
import Foundation
import GradeLinkCore

/// Reports when the MacBook appears on or leaves the Thunderbolt cable.
final class LinkWatcher: @unchecked Sendable {
    private let host: String
    private let onChange: @MainActor (Bool) -> Void

    init(host: String, onChange: @escaping @MainActor (Bool) -> Void) {
        self.host = host
        self.onChange = onChange
    }

    func start() {
        Thread { [self] in
            var link = LinkState()
            while true {
                if let present = link.update(reachable: Self.isReachable(host)) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange(present) } }
                }
                Thread.sleep(forTimeInterval: 2)
            }
        }.start()
    }

    /// Any answer counts, also a refused connection: the Mac is there even when nothing listens.
    private static func isReachable(_ host: String) -> Bool {
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1, let fd = try? ThunderboltBridge.makeSocket() else { return false }
        defer { close(fd) }
        var timeout: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &timeout, socklen_t(MemoryLayout<Int32>.size))
        var address = ThunderboltBridge.socketAddress(target, port: 22)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0 || errno == ECONNREFUSED
    }
}
