import Foundation
import XCTest
@testable import OneAgentCore

final class SingleInstanceTests: XCTestCase {
    func testSecondGuardFailsUntilFirstReleases() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oa-single-instance-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let lockURL = dir.appendingPathComponent("run/oneagent-gui.lock")
        guard let first = SingleInstanceGuard(lockURL: lockURL) else {
            XCTFail("first guard should acquire fresh lock")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
        // A competing guard must fail fast (non-blocking flock).
        let second = SingleInstanceGuard(lockURL: lockURL)
        XCTAssertNil(second, "second instance must not acquire the GUI lock")
        first.release()
        // Once released, a fresh guard can acquire the lock.
        let third = SingleInstanceGuard(lockURL: lockURL)
        XCTAssertNotNil(third)
        third?.release()
        try? FileManager.default.removeItem(at: dir)
    }

    func testActivationNotificationNameIsStable() {
        XCTAssertEqual(SingleInstanceGuard.distributedActivationName, "ai.oneagent.client.activate")
        XCTAssertEqual(SingleInstanceGuard.activationNotificationName.rawValue, "ai.oneagent.client.activate")
    }
}
