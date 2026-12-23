import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(Glibc)
import Glibc
#endif

#if canImport(Network)
/// TLS-verbinding via Network.framework (iOS/macOS). Certificaten worden door het systeem
/// gecontroleerd; er is bewust geen "onveilig accepteren"-knop.
public final class NWByteStream: ByteStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mailtijd.net")

    init(connection: NWConnection) {
        self.connection = connection
    }

    static func open(_ endpoint: Endpoint, timeout: TimeInterval = 20) async throws -> NWByteStream {
        let params: NWParameters = endpoint.tls ? NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options()) : .tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 120
            tcp.keepaliveInterval = 15
            tcp.keepaliveCount = 4
            // Bevestigt de andere kant een minuut lang niets, dan is de verbinding dood.
            tcp.connectionDropTime = 60
            tcp.connectionTimeout = Int(timeout)
        }
        guard let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { throw NetError.connectFailed("ongeldige poort") }
        let conn = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: params)
        let stream = NWByteStream(connection: conn)
        try await stream.start(timeout: timeout)
        return stream
    }

    private func start(timeout: TimeInterval) async throws {
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { c.resume() }
                case .failed(let e), .waiting(let e):
                    // Waiting: geen netwerk of host onbereikbaar. Niet eindeloos wachten.
                    if once.fire() {
                        self.connection.cancel()
                        c.resume(throwing: NetError.connectFailed(e.localizedDescription))
                    }
                case .cancelled:
                    if once.fire() { c.resume(throwing: NetError.connectionClosed) }
                default:
                    break
                }
            }
            // `connectionTimeout` geldt alleen voor TCP; dit ook voor DNS en TLS.
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    self.connection.cancel()
                    c.resume(throwing: NetError.timeout)
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error { c.resume(throwing: NetError.connectFailed(error.localizedDescription)) } else { c.resume() }
            })
        }
    }

    public func receive() async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                if let data, !data.isEmpty { c.resume(returning: Array(data)); return }
                if let error { c.resume(throwing: NetError.connectFailed(error.localizedDescription)); return }
                if isComplete { c.resume(returning: []); return }
                c.resume(returning: [])
            }
        }
    }

    public func close() async {
        connection.cancel()
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.withLock {
            if fired { return false }
            fired = true
            return true
        }
    }
}

public struct NetworkConnector: Connector {
    public init() {}
    public func connect(to endpoint: Endpoint) async throws -> ByteStream {
        try await NWByteStream.open(endpoint)
    }
}
#endif

#if os(Linux)
/// Kale TCP via POSIX-sockets. Alleen voor integratietests tegen lokale servers (geen TLS).
public final class POSIXByteStream: ByteStream, @unchecked Sendable {
    private let fd: Int32

    init(fd: Int32) { self.fd = fd }

    static func open(_ endpoint: Endpoint) throws -> POSIXByteStream {
        guard !endpoint.tls else { throw NetError.tlsNotAvailable }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(endpoint.host, String(endpoint.port), &hints, &res) == 0, let first = res else {
            throw NetError.connectFailed("host niet gevonden: \(endpoint.host)")
        }
        defer { freeaddrinfo(res) }
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if fd >= 0 {
                if connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 { return POSIXByteStream(fd: fd) }
                Glibc.close(fd)
            }
            ai = a.pointee.ai_next
        }
        throw NetError.connectFailed("verbinden mislukt: \(endpoint.host):\(endpoint.port)")
    }

    public func send(_ bytes: [UInt8]) async throws {
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { Glibc.send(fd, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
            if n <= 0 { throw NetError.connectionClosed }
            offset += n
        }
    }

    public func receive() async throws -> [UInt8] {
        let fd = self.fd
        return try await withCheckedThrowingContinuation { c in
            DispatchQueue.global().async {
                var buf = [UInt8](repeating: 0, count: 65536)
                let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                if n < 0 { c.resume(throwing: NetError.connectionClosed) } else { c.resume(returning: Array(buf.prefix(n))) }
            }
        }
    }

    public func close() async {
        shutdown(fd, Int32(SHUT_RDWR))
        Glibc.close(fd)
    }
}

public struct PlainTCPConnector: Connector {
    public init() {}
    public func connect(to endpoint: Endpoint) async throws -> ByteStream {
        try POSIXByteStream.open(endpoint)
    }
}
#endif
