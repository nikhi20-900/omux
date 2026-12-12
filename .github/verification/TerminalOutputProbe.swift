@main
struct OmuxMobileApp: App {
    init() {
        UserDefaults.standard.set(true, forKey: "followTerminalOutput")
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                TerminalOutputProbe()
            }
        }
    }
}

@MainActor
private struct TerminalOutputProbe: View {
    @ViewState private var terminalID = 0
    @ViewState private var lineCount = 140

    var body: some View {
        TerminalOutputView(output: (1...lineCount).map { "Terminal \(terminalID), line \($0)" }.joined(separator: "\n"))
            .id(terminalID)
            .navigationTitle("Terminal output probe")
            .task { await run() }
    }

    private func run() async {
        do {
            let first = try await expect("quiet first terminal opens at latest output") {
                $0.contentSize.height > 2_000 && distanceFromBottom($0) <= 24
            }
            let initialHeight = first.contentSize.height
            lineCount = 160
            _ = try await expect("new output follows the bottom") {
                $0.contentSize.height > initialHeight + 250 && distanceFromBottom($0) <= 24
            }

            first.setContentOffset(CGPoint(x: 0, y: 150), animated: false)
            // Let SwiftUI publish the geometry change caused by the scroll.
            try await Task.sleep(for: .milliseconds(250))
            let largerHeight = first.contentSize.height
            lineCount = 180
            _ = try await expect("new output preserves a position in scrollback") {
                $0.contentSize.height > largerHeight + 250 && abs($0.contentOffset.y - 150) <= 2
            }

            let priorHeight = first.contentSize.height
            terminalID = 1
            lineCount = 240
            let second = try await expect("switching terminals opens the new terminal at latest output") {
                $0.contentSize.height > priorHeight + 800 && distanceFromBottom($0) <= 24
            }

            let secondHeight = second.contentSize.height
            UserDefaults.standard.set(false, forKey: "followTerminalOutput")
            terminalID = 2
            lineCount = 120
            _ = try await expect("a quiet terminal opens at the top when follow is disabled") {
                $0.contentSize.height > 1_900 && $0.contentSize.height < secondHeight - 1_500
                    && abs($0.contentOffset.y + $0.adjustedContentInset.top) <= 2
            }
            writeResult("PASS")
        } catch {
            writeResult("FAIL \(error.localizedDescription)")
        }
    }

    private func expect(_ name: String, _ predicate: (UIScrollView) -> Bool) async throws -> UIScrollView {
        let deadline = ContinuousClock.now + .seconds(12)
        var observation = "scroll view unavailable"
        repeat {
            if let view = scrollView() {
                observation = "content height \(view.contentSize.height), offset \(view.contentOffset.y), distance from bottom \(distanceFromBottom(view))"
                if predicate(view) {
                    record("PASS \(name)")
                    return view
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "TerminalOutputProbe", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "\(name): \(observation)"])
    }

    private func scrollView() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.lazy.compactMap(findScrollView).first
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height > 100,
           scroll.contentSize.height > scroll.bounds.height + 500 { return scroll }
        return view.subviews.lazy.compactMap(findScrollView).first
    }

    private func distanceFromBottom(_ view: UIScrollView) -> CGFloat {
        view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height - view.contentOffset.y
    }

    private func record(_ message: String) {
        Self.observations.append(message)
    }

    private func writeResult(_ status: String) {
        let content = (Self.observations + [status]).joined(separator: "\n")
        let result = URL.documentsDirectory.appending(path: "terminal-output-probe.txt")
        try? content.write(to: result, atomically: true, encoding: .utf8)
    }

    private static var observations: [String] = []
}
