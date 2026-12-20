import Foundation

/// Een bidirectionele bytestroom: TLS-socket in de app, kale TCP of nep-stroom in tests.
public protocol ByteStream: AnyObject, Sendable {
    func send(_ bytes: [UInt8]) async throws
    /// Geeft de volgende beschikbare brok bytes. Lege array betekent: verbinding dicht.
    func receive() async throws -> [UInt8]
    func close() async
}

public struct Endpoint: Sendable, Hashable, Codable {
    public var host: String
    public var port: Int
    /// true = TLS vanaf de eerste byte (IMAP 993, SMTP 465). STARTTLS ondersteunen we bewust niet.
    public var tls: Bool

    public init(host: String, port: Int, tls: Bool = true) {
        self.host = host
        self.port = port
        self.tls = tls
    }
}

public protocol Connector: Sendable {
    func connect(to endpoint: Endpoint) async throws -> ByteStream
}

public enum NetError: Error, Equatable, Sendable {
    case connectionClosed
    case timeout
    case tlsNotAvailable
    case connectFailed(String)
}

/// Gebufferde lezer bovenop een ByteStream: regels (CRLF) en exacte aantallen bytes.
public actor LineReader {
    private let stream: ByteStream
    private var buffer: [UInt8] = []
    private var start = 0

    public init(_ stream: ByteStream) {
        self.stream = stream
    }

    private var available: Int { buffer.count - start }

    private func fill() async throws {
        let chunk = try await stream.receive()
        if chunk.isEmpty { throw NetError.connectionClosed }
        if start > 0 && start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 65_536 {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: chunk)
    }

    /// Leest tot en met CRLF (of kale LF) en geeft de regel zonder regeleinde.
    public func readLine() async throws -> [UInt8] {
        // `scanned` is relatief aan `start`, want fill() kan de buffer naar voren schuiven.
        var scanned = 0
        while true {
            if let idx = buffer[(start + scanned)...].firstIndex(of: 0x0A) {
                var end = idx
                if end > start && buffer[end - 1] == 0x0D { end -= 1 }
                let line = Array(buffer[start..<end])
                start = idx + 1
                return line
            }
            scanned = available
            try await fill()
        }
    }

    public func readExactly(_ count: Int) async throws -> [UInt8] {
        while available < count { try await fill() }
        let out = Array(buffer[start..<(start + count)])
        start += count
        return out
    }
}
