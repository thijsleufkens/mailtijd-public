import Foundation

/// Eén IMAP-verbinding die zichzelf herstelt. Alle commando's van een account lopen hierdoor.
public actor IMAPSession {
    private var client: IMAPClient?
    private var connecting: Task<IMAPClient, Error>?
    private let settings: @Sendable () -> (Endpoint, MailCredentials)
    private let connector: Connector

    public init(connector: Connector, settings: @escaping @Sendable () -> (Endpoint, MailCredentials)) {
        self.connector = connector
        self.settings = settings
    }

    /// Voert `work` uit; bij een netwerk- of protocolfout één keer opnieuw met een verse verbinding.
    public func run<T: Sendable>(_ work: @Sendable (IMAPClient) async throws -> T) async throws -> T {
        let c = try await connected()
        do {
            return try await work(c)
        } catch IMAPError.no(let text) {
            throw IMAPError.no(text) // inhoudelijke weigering: niet opnieuw proberen
        } catch {
            // Alleen de kapotte verbinding weggooien; een andere taak kan al een nieuwe hebben.
            if client === c { client = nil }
            return try await work(try await connected())
        }
    }

    /// Taken die tegelijk beginnen delen één verbinding.
    private func connected() async throws -> IMAPClient {
        if let client { return client }
        if let connecting { return try await connecting.value }
        let (endpoint, creds) = settings()
        let connector = connector
        let task = Task { try await IMAPClient.connect(endpoint: endpoint, credentials: creds, connector: connector) }
        connecting = task
        defer { connecting = nil }
        let c = try await task.value
        client = c
        return c
    }

    /// Gooit de verbinding weg zonder af te melden; het volgende commando maakt een nieuwe.
    public func drop() async {
        let c = client
        client = nil
        await c?.close()
    }

    public func disconnect() async {
        let c = client
        client = nil
        await c?.logout()
    }
}
