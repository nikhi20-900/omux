import Foundation
import OmuxSessions

@main
struct MacDraftFixture {
    @MainActor static func main() async throws {
        let documents = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let hub = SessionHub()
        for (name, lineCount) in [("Draft Fixture A", 140), ("Draft Fixture B", 240)] {
            let info = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: name, directory: "/tmp/omux-draft",
                                           columns: 80, rows: 24, isRunning: true)
            hub.register(info, screen: { ["\(name) latest line"] },
                         scrollback: { (1...lineCount).map { "\(name) line \($0)" } },
                         write: { bytes in
                switch String(decoding: bytes, as: UTF8.self) {
                case "accepted retry\r":
                    try? Data().write(to: documents.appending(path: "accepted-retry"), options: .atomic)
                case "held draft\r":
                    try? Data().write(to: documents.appending(path: "held-send"), options: .atomic)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while ContinuousClock.now < deadline {
                        if FileManager.default.fileExists(atPath: documents.appending(path: "release-send").path) {
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    try? Data().write(to: documents.appending(path: "hold-expired"), options: .atomic)
                default:
                    try? Data().write(to: documents.appending(path: "unexpected-input"), options: .atomic)
                }
            })
        }

        let host = RemoteSessionHost(hub: hub)
        host.approveMobileWrite = { description in
            ["accepted retry", "held draft"].contains { command in
                description.hasSuffix(String(reflecting: command + "\r"))
            }
        }
        host.start()
        defer { host.stop() }
        host.issueInvitation(access: .init(readOnly: false))
        let invitation = try await wait("issue the invitation") { host.pairing(for: "127.0.0.1") }
        try invitation.link.write(to: documents.appending(path: "draft-invitation"), atomically: true, encoding: .utf8)
        let code = try await wait("receive the simulator's confirmation code") {
            guard host.waitingForApproval else { return nil as String? }
            let code = try? String(contentsOf: documents.appending(path: "draft-code"), encoding: .utf8)
            return code?.count == 6 ? code : nil
        }
        host.confirmPairing(code: code)
        _ = try await wait("authenticate the iPhone simulator") { host.clientCount == 1 ? true : nil }

        let deadline = ContinuousClock.now + .seconds(250)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: documents.appending(path: "draft-result").path) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw failure("receive the simulator result")
    }

    @MainActor private static func wait<Value>(_ stage: String, _ check: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(85)
        while ContinuousClock.now < deadline {
            if let value = check() { return value }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw failure(stage)
    }

    private static func failure(_ stage: String) -> NSError {
        NSError(domain: "MacDraftFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting to \(stage)."])
    }
}
