import Foundation

/// Bewaakt een verbinding: komt er binnen `limit` niets binnen, dan gaat hij dicht. Een Mac die
/// geslapen heeft kan een verbinding overhouden die open lijkt maar nooit meer antwoordt.
final class TimeLimitedStream: ByteStream, @unchecked Sendable {
    private let base: ByteStream
    private let lock = NSLock()
    private var _limit: Duration?
    private var expired = false

    init(_ base: ByteStream, limit: Duration?) {
        self.base = base
        _limit = limit
    }

    /// Nil = onbeperkt wachten (tijdens IDLE). Geldt vanaf de volgende `receive`.
    var limit: Duration? {
        get { lock.withLock { _limit } }
        set { lock.withLock { _limit = newValue } }
    }

    func send(_ bytes: [UInt8]) async throws { try await base.send(bytes) }

    func receive() async throws -> [UInt8] {
        guard let limit else { return try await base.receive() }
        let timer = Task {
            try await Task.sleep(for: limit)
            await self.expire()
        }
        defer { timer.cancel() }
        do {
            let bytes = try await base.receive()
            if bytes.isEmpty, hasExpired { throw NetError.timeout }
            return bytes
        } catch {
            throw hasExpired ? NetError.timeout : error
        }
    }

    /// Sluit de verbinding omdat de server niet meer antwoordt.
    func expire() async {
        lock.withLock { expired = true }
        await base.close()
    }

    func close() async { await base.close() }

    private var hasExpired: Bool { lock.withLock { expired } }
}
