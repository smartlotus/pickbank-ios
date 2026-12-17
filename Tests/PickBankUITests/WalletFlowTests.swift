import XCTest

final class WalletFlowTests: XCTestCase {
    @MainActor
    func testCardWalletEntryAndOfflineAnswer() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolatedUITest"]
        app.launch()
        func find(_ id: String) -> XCUIElement {
            let view = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(view.waitForExistence(timeout: 10), id)
            return view
        }
        func capture(_ title: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = title
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        if !app.buttons["tab.cardex"].waitForExistence(timeout: 3) {
            let sidebar = app.navigationBars.buttons.firstMatch
            if sidebar.exists { sidebar.tap() }
        }
        find("tab.cardex").tap()
        let stage = find("cards.stage")
        capture("Cardex")
        let original = find("cards.title").label
        stage.swipeUp(velocity: .slow)
        let title = find("cards.title").label
        XCTAssertNotEqual(original, title)
        stage.tap()
        _ = find("cards.close")
        XCTAssertEqual(find("cards.title").label, title)
        capture("Inspection")
        find("cards.flip").tap()
        _ = find("cards.reverse")
        XCTAssertEqual(find("cards.title").label, title)
        find("cards.flip").tap()
        find("cards.bind").tap()
        XCTAssertEqual(find("binding.title").label, title)
        find("binding.wallet-wechat").tap()
        find("cards.close").tap()
        capture("Linked wallet")
        let record = find("cards.record")
        if !record.isHittable { app.swipeUp() }
        record.tap()
        let amount = find("record.amount")
        amount.tap()
        amount.typeText("128")
        find("record.save").tap()
        find("cards.ask").tap()
        XCTAssertTrue(find("ai.wallet").label.contains("微信"))
        find("ai.month").tap()
        XCTAssertTrue(find("ai.answer").label.contains("128.00"))
        XCTAssertEqual(find("ai.source").label, "本机检索")
        capture("Offline answer")
        find("ai.settings").tap()
        _ = find("允许在线问账")
        capture("AI settings")
    }
}
