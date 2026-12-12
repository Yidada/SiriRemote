import XCTest
@testable import SiriRemoteCore

final class MediaKeySuppressionTests: XCTestCase {
    func testDuplicateRemoteMediaOwnsItsRepeatsAndRelease() {
        var policy = MediaKeySuppressionPolicy<String>()
        var calls = 0
        XCTAssertTrue(policy.shouldSuppress(
            "up", isDown: true, isRepeat: false,
            isDuplicateRemotePress: { calls += 1; return true }
        ))
        for down in [true, true, false] {
            XCTAssertTrue(policy.shouldSuppress(
                "up", isDown: down, isRepeat: down,
                isDuplicateRemotePress: { XCTFail("Already-owned edge"); return false }
            ))
        }
        XCTAssertEqual(calls, 1)
    }

    func testLostReleaseCannotDisableNextOrdinaryPress() {
        var policy = MediaKeySuppressionPolicy<String>()
        XCTAssertTrue(policy.shouldSuppress(
            "up", isDown: true, isRepeat: false, isDuplicateRemotePress: { true }
        ))
        // Missing up (e.g. HID seize) is self-healed by a fresh non-repeat down.
        for down in [true, false] {
            XCTAssertFalse(policy.shouldSuppress(
                "up", isDown: down, isRepeat: false, isDuplicateRemotePress: { false }
            ))
        }
    }

    func testOrdinaryMediaKeysPassThrough() {
        var policy = MediaKeySuppressionPolicy<String>()
        for key in ["play", "up", "down"] {
            for down in [true, false] {
                XCTAssertFalse(policy.shouldSuppress(
                    key, isDown: down, isRepeat: false, isDuplicateRemotePress: { false }
                ))
            }
        }
    }

    func testKeysAreTrackedIndependentlyAndResetOnStop() {
        var policy = MediaKeySuppressionPolicy<String>()
        for key in ["up", "down"] {
            XCTAssertTrue(policy.shouldSuppress(
                key, isDown: true, isRepeat: false, isDuplicateRemotePress: { true }
            ))
        }
        XCTAssertTrue(policy.shouldSuppress(
            "up", isDown: false, isRepeat: false, isDuplicateRemotePress: { false }
        ))
        XCTAssertTrue(policy.shouldSuppress(
            "down", isDown: true, isRepeat: true, isDuplicateRemotePress: { false }
        ))
        policy.reset()
        XCTAssertFalse(policy.shouldSuppress(
            "down", isDown: false, isRepeat: false, isDuplicateRemotePress: { false }
        ))
    }
}
