import Foundation
import OmuxSessions

@main
struct MacPairingFixture {
    @MainActor
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let hub = SessionHub()
        let fixture = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Omux Pairing Fixture",
                                          directory: "/tmp/omux-pairing-fixture", columns: 80, rows: 24, isRunning: true)
        hub.register(fixture, screen: { ["omux fixture"] }, write: { _ in })
        let host = RemoteSessionHost(hub: hub)
        host.start()
        defer { host.stop() }

        for scenario in ["direct", "alternate"] {
            try await wait("start \(scenario)") {
                FileManager.default.fileExists(atPath: directory.appending(path: "start-\(scenario)").path) ? true : nil
            }
            host.issueInvitation(access: .init())
            let pairing = try await wait("issue \(scenario) invitation") { host.pairing(for: "127.0.0.1") }
            try pairing.link.write(to: directory.appending(path: "link-\(scenario)"), atomically: true, encoding: .utf8)

            let code = try await wait("receive \(scenario) approval") {
                guard host.waitingForApproval else { return nil as String? }
                let code = try? String(contentsOf: directory.appending(path: "code-\(scenario)"), encoding: .utf8)
                return code?.count == 6 ? code : nil
            }
            host.confirmPairing(code: code)
            try await wait("authenticate \(scenario)") {
                host.clientCount == 1 && host.devices.count == 1 ? true : nil
            }
            try "".write(to: directory.appending(path: "authenticated-\(scenario)"), atomically: true, encoding: .utf8)
            print("Mac host confirmed one authenticated client for \(scenario).")
            try await wait("check \(scenario) terminal list") {
                FileManager.default.fileExists(atPath: directory.appending(path: "done-\(scenario)").path) ? true : nil
            }
            for device in host.devices { host.revoke(device.id) }
        }
    }

    @MainActor
    private static func wait<Value>(_ step: String, _ value: () -> Value?) async throws -> Value {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        while clock.now < deadline {
            if let result = value() { return result }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw NSError(domain: "MacPairingFixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Timed out waiting to \(step)."])
    }
}
