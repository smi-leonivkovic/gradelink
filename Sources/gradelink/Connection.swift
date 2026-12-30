import Darwin
import Foundation
import GradeLinkCore

struct LinkError: Error, CustomStringConvertible {
    let description: String
    init(_ what: String, errno code: Int32? = nil) {
        description = code.map { "\(what): \(String(cString: strerror($0)))" } ?? what
    }
}

/// Which interface the stream runs on. Every socket is pinned to it, so nothing listens on or leaves by Wi-Fi or Ethernet.
struct Link: Sendable {
    let interface: String
    let port: UInt16
    /// Studio to MacBook over the cable.
    static let thunderbolt = Link(interface: "bridge0", port: 47800)
    /// Both ends on the same Mac (`gradelink local`). Never leaves the machine.
    static let loopback = Link(interface: "lo0", port: 47801)
    static let loopbackHost = "127.0.0.1"
}

enum ThunderboltBridge {
    static let interface = Link.thunderbolt.interface
    static let port = Link.thunderbolt.port

    static func address(on link: Link = .thunderbolt) -> in_addr? {
        let interface = link.interface
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard String(cString: entry.ifa_name) == interface, let addr = entry.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            return addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        }
        return nil
    }

    static func socketAddress(_ address: in_addr, port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr = address
        return a
    }

    static func makeSocket(on link: Link = .thunderbolt) throws -> Int32 {
        let interface = link.interface
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LinkError("socket", errno: errno) }
        var one: Int32 = 1
        var size: Int32 = 8 << 20
        var index = if_nametoindex(interface)
        let int = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, int)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, int)
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, int)
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, int)
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, int)
        guard index != 0, setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, int) == 0 else {
            close(fd)
            throw LinkError("No interface \(interface) on this Mac")
        }
        return fd
    }
}

/// Blocking message stream. Reads come from one thread; writes are safe from any.
final class Connection: @unchecked Sendable {
    private let fd: Int32
    private let writeLock = NSLock()

    init(fd: Int32) {
        self.fd = fd
        // A pulled cable gives no error by itself. Pings run once a second, so 5 s of silence means it's gone.
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close(fd) }

    func cancel() { shutdown(fd, SHUT_RDWR) }

    static func connect(to host: String, on link: Link = .thunderbolt) throws -> Connection {
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1 else { throw LinkError("Not an IPv4 address: \(host)") }
        let fd = try ThunderboltBridge.makeSocket(on: link)
        var timeout: Int32 = 3
        setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &timeout, socklen_t(MemoryLayout<Int32>.size))
        var a = ThunderboltBridge.socketAddress(target, port: link.port)
        let result = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw LinkError("connect \(host)", errno: code)
        }
        return Connection(fd: fd)
    }

    func send(_ header: Header, payload: UnsafeRawBufferPointer? = nil) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try header.encoded().withUnsafeBytes(writeAll)
        if let payload { try writeAll(payload) }
    }

    private func writeAll(_ buffer: UnsafeRawBufferPointer) throws {
        var done = 0, full = 0
        while done < buffer.count {
            let n = write(fd, buffer.baseAddress! + done, buffer.count - done)
            if n < 0, errno == EINTR { continue }
            // The loopback interface can run out of buffers for a moment. Not an error unless it lasts 2 s.
            if n < 0, errno == ENOBUFS, full < 2000 {
                full += 1
                usleep(1000)
                continue
            }
            guard n > 0 else { throw LinkError("send", errno: errno) }
            full = 0
            done += n
        }
    }

    func readHeader() throws -> Header {
        var bytes = [UInt8](repeating: 0, count: Header.size)
        try bytes.withUnsafeMutableBytes(read(into:))
        guard let header = Header(bytes) else { throw LinkError("Invalid header, are both Macs on the same version?") }
        return header
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let n = Darwin.read(fd, buffer.baseAddress! + done, buffer.count - done)
            if n < 0, errno == EINTR { continue }
            if n == 0 { throw LinkError("Connection closed") }
            guard n > 0 else { throw LinkError("receive", errno: errno) }
            done += n
        }
    }
}

final class Listener {
    private let fd: Int32

    init(on link: Link = .thunderbolt) throws {
        guard let address = ThunderboltBridge.address(on: link) else { throw LinkError("The Thunderbolt Bridge has no IPv4 address yet") }
        fd = try ThunderboltBridge.makeSocket(on: link)
        var a = ThunderboltBridge.socketAddress(address, port: link.port)
        let bound = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 1) == 0 else {
            let code = errno
            close(fd)
            throw LinkError("listen", errno: code)
        }
    }

    deinit { close(fd) }

    func accept() throws -> Connection {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client >= 0 {
                var one: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                return Connection(fd: client)
            }
            if errno != EINTR { throw LinkError("accept", errno: errno) }
        }
    }
}
