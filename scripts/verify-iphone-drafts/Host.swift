import Foundation
import Network
import OmuxSessions

let fixtureDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let hub = SessionHub()
let workspace = UUID()
for title in ["Fixture Alpha", "Fixture Beta"] {
    hub.register(.init(id: UUID(), workspaceID: workspace, title: title, directory: "/fixture",
                       columns: 80, rows: 24, isRunning: true), screen: { ["Synthetic test terminal"] },
                 write: { _ in fatalError("Rejected sends must not reach the terminal") })
}

let host = RemoteSessionHost(hub: hub, invitationLifetime: .seconds(600))
host.accountPermitsAccess = { true }
host.approveMobileWrite = { _ in false }
host.start()
host.issueInvitation(access: .init(readOnly: false))
for _ in 0..<100 where host.starting {
    try await Task.sleep(for: .milliseconds(20))
}

let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let approval = try NWListener(using: parameters)
approval.newConnectionHandler = { connection in
    connection.start(queue: .main)
    connection.receive(minimumIncompleteLength: 6, maximumLength: 6) { data, _, _, _ in
        MainActor.assumeIsolated {
            if let data, let code = String(data: data, encoding: .ascii) {
                host.confirmPairing(code: code)
            }
            connection.cancel()
        }
    }
}
approval.start(queue: .main)
for _ in 0..<100 where approval.port == nil {
    try await Task.sleep(for: .milliseconds(20))
}
guard let invitation = host.pairing(for: "127.0.0.1"), let port = approval.port else {
    fatalError("Could not start the local verification fixture")
}
try "\(port.rawValue)\n\(invitation.link)\n".write(
    to: fixtureDirectory.appending(path: "fixture"), atomically: true, encoding: .utf8)
while !Task.isCancelled {
    try await Task.sleep(for: .seconds(1))
}
