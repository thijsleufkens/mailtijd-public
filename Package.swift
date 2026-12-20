// swift-tools-version: 6.0
// MailtijdKit: alles wat geen UI is (IMAP, SMTP, MIME, CalDAV, iCalendar).
// Zonder externe afhankelijkheden, zodat het op Linux te toetsen is en op
// iOS/macOS met alleen Foundation + Network.framework draait.
import PackageDescription

let package = Package(
    name: "MailtijdKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MailtijdKit", targets: ["MailtijdKit"]),
        // MCP-server voor Claude: Soverin-mail en -agenda (zie Sources/SoverinMCP).
        .executable(name: "soverin-mcp", targets: ["SoverinMCP"]),
    ],
    targets: [
        .target(name: "MailtijdKit"),
        .executableTarget(name: "SoverinMCP", dependencies: ["MailtijdKit"]),
        .testTarget(name: "MailtijdKitTests", dependencies: ["MailtijdKit"]),
    ]
)
