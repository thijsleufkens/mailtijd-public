import Foundation

public enum SMTPError: Error, Equatable, Sendable {
    case unexpectedReply(code: Int, text: String)
    case authenticationFailed(String)
    case recipientRejected(String, String)
    /// De verbinding viel weg nadat de inhoud verstuurd was: misschien is het bericht aangekomen.
    case deliveryUncertain
}

/// Minimale SMTP-submission-client (RFC 5321/4954) over impliciete TLS.
public actor SMTPClient {
    private let stream: ByteStream
    private let reader: LineReader

    init(stream: ByteStream) {
        self.stream = stream
        self.reader = LineReader(stream)
    }

    /// Verstuurt één bericht: verbinden, EHLO, AUTH PLAIN, MAIL/RCPT/DATA, QUIT.
    public static func send(message: [UInt8], from: String, recipients: [String], endpoint: Endpoint, credentials: MailCredentials, connector: Connector, heloName: String = "mailtijd.local") async throws {
        let stream = try await connector.connect(to: endpoint)
        let client = SMTPClient(stream: stream)
        do {
            try await client.run(message: message, from: from, recipients: recipients, credentials: credentials, heloName: heloName)
        } catch {
            await stream.close()
            throw error
        }
        await stream.close()
    }

    func run(message: [UInt8], from: String, recipients: [String], credentials: MailCredentials, heloName: String) async throws {
        try await expect(220)
        try await command("EHLO \(heloName)", expect: 250)
        let plain = Data(([0] + Array(credentials.username.utf8) + [0] + Array(credentials.password.utf8))).base64EncodedString()
        let (code, text) = try await commandReply("AUTH PLAIN \(plain)")
        guard code == 235 else { throw SMTPError.authenticationFailed(text) }
        try await command("MAIL FROM:<\(from)>", expect: 250)
        for r in recipients {
            let (c, t) = try await commandReply("RCPT TO:<\(r)>")
            if (400..<500).contains(c) { throw SMTPError.unexpectedReply(code: c, text: t) } // tijdelijk (greylisting)
            guard c == 250 || c == 251 else { throw SMTPError.recipientRejected(r, t) }
        }
        try await command("DATA", expect: 354)
        let reply: (Int, String)
        do {
            try await stream.send(Self.dotStuff(message) + Array("\r\n.\r\n".utf8))
            reply = try await readReply()
        } catch {
            throw SMTPError.deliveryUncertain
        }
        guard reply.0 == 250 else { throw SMTPError.unexpectedReply(code: reply.0, text: reply.1) }
        _ = try? await commandReply("QUIT")
    }

    private func command(_ line: String, expect code: Int) async throws {
        let (c, t) = try await commandReply(line)
        guard c == code else { throw SMTPError.unexpectedReply(code: c, text: t) }
    }

    private func commandReply(_ line: String) async throws -> (Int, String) {
        try await stream.send(Array((line + "\r\n").utf8))
        return try await readReply()
    }

    private func expect(_ code: Int) async throws {
        let (c, t) = try await readReply()
        guard c == code else { throw SMTPError.unexpectedReply(code: c, text: t) }
    }

    /// Leest een (mogelijk meerregelig) antwoord: "250-..." gaat door, "250 ..." stopt.
    func readReply() async throws -> (Int, String) {
        var lines: [String] = []
        while true {
            let raw = String(decoding: try await reader.readLine(), as: UTF8.self)
            guard raw.count >= 3, let code = Int(raw.prefix(3)) else {
                throw SMTPError.unexpectedReply(code: 0, text: raw)
            }
            lines.append(String(raw.dropFirst(4)))
            let sep = raw.count > 3 ? raw[raw.index(raw.startIndex, offsetBy: 3)] : " "
            if sep != "-" { return (code, lines.joined(separator: "\n")) }
        }
    }

    /// Regels die met "." beginnen krijgen een extra punt; regeleinden worden CRLF;
    /// een afsluitend regeleinde wordt verwijderd (de afsluiter voegt CRLF toe).
    static func dotStuff(_ message: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(message.count + 64)
        var atLineStart = true
        var i = 0
        while i < message.count {
            let c = message[i]
            if atLineStart && c == UInt8(ascii: ".") { out.append(UInt8(ascii: ".")) }
            if c == 0x0A {
                if out.last != 0x0D { out.append(0x0D) }
                out.append(0x0A)
                atLineStart = true
            } else {
                out.append(c)
                atLineStart = false
            }
            i += 1
        }
        while out.suffix(2) == [0x0D, 0x0A] { out.removeLast(2) }
        return out
    }
}
