import XCTest
@testable import R1ReceiverCore
import R1Protocol

final class KeyboardControllerTests: XCTestCase {
    func testNextIsRightArrowAndPreviousIsLeftArrow() {
        XCTAssertEqual(KeyboardController.keyCode(for: .next), 124)
        XCTAssertEqual(KeyboardController.keyCode(for: .prev), 123)
    }

    func testEachCommandPressesExactlyOneKey() {
        let keyboard = KeyboardController()
        var pressed: [CGKeyCode] = []
        keyboard.isAllowed = { true }
        keyboard.post = { pressed.append($0); return true }
        XCTAssertEqual(keyboard.perform(.next), .executed)
        XCTAssertEqual(keyboard.perform(.prev), .executed)
        XCTAssertEqual(pressed, [124, 123])
        XCTAssertEqual(keyboard.showStatus(), .ready)
    }

    func testNothingIsPressedWithoutPermission() {
        let keyboard = KeyboardController()
        var pressed: [CGKeyCode] = []
        keyboard.isAllowed = { false }
        keyboard.post = { pressed.append($0); return true }
        XCTAssertEqual(keyboard.perform(.next), .rejected(Reason.permission))
        XCTAssertTrue(pressed.isEmpty)
        XCTAssertEqual(keyboard.showStatus(), .permission)
    }
}
