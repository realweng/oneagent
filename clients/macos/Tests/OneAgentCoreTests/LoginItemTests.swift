import XCTest
@testable import OneAgentCore

final class LoginItemTests: XCTestCase {
    func testLoginItemStatusRawValuesAreStable() {
        XCTAssertEqual(LoginItemStatus.enabled.rawValue, "enabled")
        XCTAssertEqual(LoginItemStatus.requiresApproval.rawValue, "requiresApproval")
        XCTAssertEqual(LoginItemStatus.notRegistered.rawValue, "notRegistered")
        XCTAssertEqual(LoginItemStatus.notFound.rawValue, "notFound")
        XCTAssertEqual(LoginItemStatus.unavailable.rawValue, "unavailable")
    }

    func testLoginItemLocalizationBundlesSupportEnglishAndChinese() {
        XCTAssertEqual(
            OneAgentL10n.string("settings.login.toggle", localeIdentifier: "en-US"),
            "Launch OneAgent at login"
        )
        XCTAssertEqual(
            OneAgentL10n.string("settings.login.toggle", localeIdentifier: "zh-CN"),
            "登录时启动 OneAgent"
        )
        XCTAssertEqual(
            OneAgentL10n.string("settings.login.requires_approval_hint", localeIdentifier: "en-US"),
            "macOS requires approval in System Settings > General > Login Items."
        )
        XCTAssertEqual(
            OneAgentL10n.string("settings.login.requires_approval_hint", localeIdentifier: "zh-CN"),
            "macOS 需要在“系统设置 > 通用 > 登录项”中批准。"
        )
    }
}
