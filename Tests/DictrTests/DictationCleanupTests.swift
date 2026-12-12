import DictrCore
import XCTest

final class DictationCleanupTests: XCTestCase {
    func testWorthCleaningRequiresWords() {
        XCTAssertFalse(DictationCleanup.worthCleaning("ок"))
        XCTAssertFalse(DictationCleanup.worthCleaning("один два"))
        XCTAssertTrue(DictationCleanup.worthCleaning("один два три"))
    }

    func testAcceptKeepsLightEdits() {
        let original = "привет как дела сегодня вечером"
        let answer = "Привет, как дела сегодня вечером?"
        XCTAssertEqual(DictationCleanup.accept(original: original, answer: answer), answer)
    }

    func testAcceptRejectsTranslation() {
        let original = "привет как дела сегодня вечером"
        let answer = "hello how are you this evening tonight"
        XCTAssertNil(DictationCleanup.accept(original: original, answer: answer))
    }

    func testAcceptRejectsEmpty() {
        XCTAssertNil(DictationCleanup.accept(original: "один два три четыре", answer: "   "))
    }

    func testAcceptStripsTranscriptTags() {
        let original = "сегодня хорошая погода на улице"
        let answer = "<transcript>\nСегодня хорошая погода на улице.\n</transcript>"
        XCTAssertEqual(
            DictationCleanup.accept(original: original, answer: answer),
            "Сегодня хорошая погода на улице."
        )
    }
}
