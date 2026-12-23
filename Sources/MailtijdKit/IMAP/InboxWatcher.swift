import Foundation

/// Houdt een map in de gaten via een eigen verbinding (IDLE) en begint vanzelf opnieuw als die
/// wegvalt. Loopt tot de taak geannuleerd wordt.
public enum InboxWatcher {
    /// `onChange` komt bij elke wijziging, en ook na elke (nieuwe) verbinding: dan kan er
    /// intussen iets binnengekomen zijn.
    public static func run(mailbox: String = "INBOX", idleTimeout: Duration = .seconds(600),
                           firstRetry: Duration = .seconds(2), maxRetry: Duration = .seconds(120),
                           connect: @Sendable () async throws -> IMAPClient,
                           onChange: @Sendable () async -> Void) async {
        var retry = firstRetry
        while !Task.isCancelled {
            let started = ContinuousClock.now
            var client: IMAPClient?
            do {
                let c = try await connect()
                client = c
                // Eerst de map openen, dan pas bijwerken: wat daartussen binnenkomt, meldt de
                // server alsnog zodra IDLE begint.
                _ = try await c.select(mailbox)
                if !Task.isCancelled { await onChange() }
                while !Task.isCancelled {
                    if try await c.waitForChanges(mailbox: mailbox, timeout: idleTimeout), !Task.isCancelled { await onChange() }
                }
                await c.logout()
            } catch {
                await client?.close()
                // Hield de verbinding het een tijd vol, dan meteen weer proberen; anders steeds rustiger.
                if ContinuousClock.now - started > .seconds(60) { retry = firstRetry }
                try? await Task.sleep(for: retry)
                retry = min(retry * 2, maxRetry)
            }
        }
    }
}
