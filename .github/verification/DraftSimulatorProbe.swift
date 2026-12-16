@main
struct OmuxMobileApp: App {
    init() {
        UserDefaults.standard.set(true, forKey: "followTerminalOutput")
    }

    var body: some Scene {
        WindowGroup { DraftSimulatorProbe() }
    }
}

@MainActor
private struct DraftSimulatorProbe: View {
    @ViewState private var connection = MobileConnection()
    @ViewState private var path: [UUID] = []
    private var documents: URL { .documentsDirectory }

    var body: some View {
        NavigationStack(path: $path) {
            List(connection.terminals) { terminal in
                NavigationLink(terminal.title, value: terminal.id)
            }
            .navigationTitle("Terminals")
            .navigationDestination(for: UUID.self) { id in
                if let terminal = connection.terminals.first(where: { $0.id == id }) {
                    TerminalDetail(connection: connection, terminalID: id, title: terminal.title)
                }
            }
        }
        .task { await runProbe() }
    }

    private func runProbe() async {
        do {
            try await verify()
            try "PASS".write(to: documents.appending(path: "draft-result"), atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL \(error.localizedDescription)".write(to: documents.appending(path: "draft-result"),
                                                           atomically: true, encoding: .utf8)
        }
    }

    private func verify() async throws {
        record("Pair with the Mac fixture.")
        connection.pairingLink = try String(contentsOf: documents.appending(path: "draft-invitation"), encoding: .utf8)
        connection.connect()
        try await wait("show the pairing code") { connection.confirmationCode != nil }
        guard let code = connection.confirmationCode else { throw failure("read the pairing code") }
        try code.write(to: documents.appending(path: "draft-code"), atomically: true, encoding: .utf8)
        try await wait("list both writable terminals") {
            connection.state == .connected && !connection.isViewOnly && connection.terminals.count == 2
        }
        guard let first = connection.terminals.first(where: { $0.title == "Draft Fixture A" }),
              let second = connection.terminals.first(where: { $0.title == "Draft Fixture B" }) else {
            throw failure("identify both fixture terminals")
        }

        try await open(first)
        try await wait("first terminal scrolls to its latest quiet output") { atLatest(minimumHeight: 2_200) }
        try await type("draft for A", into: first.id)
        try await open(second)
        try await wait("second terminal scrolls to its latest quiet output") { atLatest(minimumHeight: 3_800) }
        try await wait("new composer is empty on the second terminal") { composer().map { ($0.text ?? "").isEmpty } == true }
        try await type("draft for B", into: second.id)
        try await open(first)
        try await wait("restore the first terminal's visible draft") { composer()?.text == "draft for A" }
        try await open(second)
        try await wait("restore the second terminal's visible draft") { composer()?.text == "draft for B" }
        record("PASS switching terminals restores each composer draft and shows the latest quiet output.")

        try await open(first)
        let rejectedDraft = "rejected draft"
        connection.updateDraft(rejectedDraft, for: first.id)
        connection.submitDraft(to: first.id)
        try await wait("show the Mac's rejection and keep the draft") {
            connection.state == .connected && !connection.sending && connection.inputError == "Desktop approval denied or expired."
                && connection.draft(for: first.id) == rejectedDraft && composer()?.text == rejectedDraft
        }
        record("PASS a failed send shows the host error and preserves the visible draft.")

        connection.updateDraft("accepted retry", for: first.id)
        connection.submitDraft(to: first.id)
        try await wait("clear only the acknowledged retry") {
            exists("accepted-retry") && !connection.sending && composer().map { ($0.text ?? "").isEmpty } == true
                && connection.draft(for: second.id) == "draft for B"
        }
        record("PASS an acknowledged retry clears only that terminal's submitted draft.")

        connection.updateDraft("held draft", for: first.id)
        connection.submitDraft(to: first.id)
        try await wait("hold a send open at the Mac") { exists("held-send") && connection.sending }
        connection.updateDraft("newer edit", for: first.id)
        try Data().write(to: documents.appending(path: "release-send"), options: .atomic)
        try await wait("acknowledge the send without clearing newer text") {
            !connection.sending && connection.inputError == nil && !exists("hold-expired") && composer()?.text == "newer edit"
        }
        record("PASS an acknowledgement leaves newer edits intact while a send is pending.")

        connection.disconnect()
        path.removeAll()
        try await wait("clear both drafts on disconnect") {
            connection.state == .disconnected && connection.terminals.isEmpty
                && connection.draft(for: first.id).isEmpty && connection.draft(for: second.id).isEmpty
        }
        connection.connect()
        try await wait("reconnect to the same Mac") { connection.state == .connected && connection.terminals.count == 2 }
        try await open(first)
        try await wait("show an empty first composer after reconnecting") { composer().map { ($0.text ?? "").isEmpty } == true }
        try await open(second)
        try await wait("show an empty second composer after reconnecting") { composer().map { ($0.text ?? "").isEmpty } == true }
        guard !exists("unexpected-input") else { throw failure("avoid writing rejected input to the terminal") }
        record("PASS disconnect clears both drafts and reconnecting shows empty composers.")
    }

    private func open(_ terminal: TerminalSessionInfo) async throws {
        if !path.isEmpty {
            path.removeAll()
            try await wait("return to the terminal list") { connection.screen == nil && composer() == nil }
        }
        path.append(terminal.id)
        try await wait("load \(terminal.title) and its composer") {
            connection.screen?.session.id == terminal.id && composer() != nil
        }
    }

    private func type(_ text: String, into terminalID: UUID) async throws {
        guard let field = composer(), field.becomeFirstResponder() else { throw failure("focus the composer") }
        field.insertText(text)
        field.sendActions(for: .editingChanged)
        field.resignFirstResponder()
        try await wait("bind an edit in the composer") { connection.draft(for: terminalID) == text && composer()?.text == text }
    }

    private func composer() -> UITextField? {
        windows().lazy.compactMap { findComposer(in: $0) }.first
    }

    private func findComposer(in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.window != nil, !field.isHidden { return field }
        return view.subviews.lazy.compactMap { findComposer(in: $0) }.first
    }

    private func atLatest(minimumHeight: CGFloat) -> Bool {
        guard let scroll = windows().lazy.compactMap({ findOutputScroll(in: $0) }).first,
              scroll.contentSize.height > minimumHeight else { return false }
        return scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height - scroll.contentOffset.y <= 24
    }

    private func findOutputScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height > 100,
           scroll.contentSize.height > scroll.bounds.height + 500 { return scroll }
        return view.subviews.lazy.compactMap { findOutputScroll(in: $0) }.first
    }

    private func windows() -> [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: documents.appending(path: name).path)
    }

    private func wait(_ stage: String, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(14)
        while ContinuousClock.now < deadline {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw failure(stage)
    }

    private func failure(_ stage: String) -> NSError {
        var description = "Could not \(stage)."
        if stage.contains("pair") || stage.contains("list both"), let error = connection.connectionError {
            description += " Client reported \(error)"
        }
        return NSError(domain: "DraftSimulatorProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }

    private func record(_ message: String) {
        let log = documents.appending(path: "draft-progress")
        let prior = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try? (prior + message + "\n").write(to: log, atomically: true, encoding: .utf8)
    }
}
