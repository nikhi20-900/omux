import Foundation
import Network
import XCTest

final class ComposerTests: XCTestCase {
    @MainActor
    func testDraftsSurviveNavigationAndRejectionUntilDisconnect() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["Add Device"].tap()
        let pairing = app.secureTextFields["Pairing link"]
        XCTAssertTrue(pairing.waitForExistence(timeout: 15))
        pairing.tap()
        pairing.typeText(fixtureInvitation)
        app.buttons["Connect"].tap()

        let codeLabel = app.staticTexts.containing(NSPredicate(format: "label MATCHES %@",
            "Enter [0-9]{6} in Mobile Access on your Mac\\.")).firstMatch
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 25))
        let code = try XCTUnwrap(codeLabel.label.split(separator: " ").dropFirst().first)
        approve(String(code))

        func open(_ name: String) -> XCUIElement {
            let row = app.staticTexts[name]
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            let composer = app.textFields["Command or reply"]
            XCTAssertTrue(composer.waitForExistence(timeout: 20))
            return composer
        }

        func back() { app.navigationBars.buttons["Terminals"].tap() }

        let alpha = open("Fixture Alpha")
        alpha.tap()
        alpha.typeText("draft alpha")
        back()
        let beta = open("Fixture Beta")
        beta.tap()
        beta.typeText("draft beta")
        back()

        XCTAssertEqual(open("Fixture Alpha").value as? String, "draft alpha")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Desktop approval denied or expired."].waitForExistence(timeout: 20))
        XCTAssertEqual(alpha.value as? String, "draft alpha")
        back()
        XCTAssertEqual(open("Fixture Beta").value as? String, "draft beta")
        back()

        app.buttons["Devices"].tap()
        let saved = app.buttons["Saved Device"]
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        saved.tap()
        for terminal in ["Fixture Alpha", "Fixture Beta"] {
            let value = open(terminal).value as? String ?? ""
            XCTAssertTrue(value.isEmpty || value == "Command or reply")
            back()
        }
    }

    private func approve(_ code: String) {
        let sent = expectation(description: "Send simulator's pairing code to local fixture")
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: fixtureApprovalPort)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "omux-simulator-fixture"))
        connection.send(content: Data(code.utf8), completion: .contentProcessed { error in
            XCTAssertNil(error)
            sent.fulfill()
        })
        wait(for: [sent], timeout: 10)
        connection.cancel()
    }
}
