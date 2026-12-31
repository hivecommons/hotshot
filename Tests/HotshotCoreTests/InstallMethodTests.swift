import XCTest

@testable import HotshotCore

final class InstallMethodTests: XCTestCase {
    private func detect(
        _ path: String, isRoot: Bool = false, writable: @escaping (String) -> Bool = { _ in true }
    ) -> InstallMethod {
        detectInstallMethod(
            executablePath: path, applicationsDirectories: ["/Applications", "/Users/me/Applications"],
            isRoot: isRoot, isWritable: writable)
    }

    func testHomebrewOnAppleSiliconAndIntel() {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            XCTAssertEqual(
                detect("\(prefix)/Cellar/hotshot/0.3.1/bin/hotshot"), .homebrew(prefix: prefix))
        }
    }

    func testAppInAnApplicationsFolder() {
        for app in ["/Applications/Hotshot.app", "/Users/me/Applications/Hotshot.app"] {
            XCTAssertEqual(detect("\(app)/Contents/MacOS/hotshot"), .appBundle(path: app))
        }
    }

    func testAppElsewhereIsLeftToTheUser() {
        XCTAssertEqual(
            detect("/Users/me/src/hotshot/Hotshot.app/Contents/MacOS/hotshot"), .manual(.appNotReplaceable))
    }

    func testAppThatNeedsAnAdministratorIsLeftToTheUser() {
        let path = "/Applications/Hotshot.app/Contents/MacOS/hotshot"
        for locked in ["/Applications", "/Applications/Hotshot.app"] {
            XCTAssertEqual(detect(path, writable: { $0 != locked }), .manual(.appNotReplaceable), locked)
        }
    }

    func testCopiedOrCheckoutBinaryIsLeftToTheUser() {
        for path in ["/usr/local/bin/hotshot", "/Users/me/src/hotshot/.build/release/hotshot", ""] {
            XCTAssertEqual(detect(path), .manual(.copiedBinary), path)
        }
    }

    func testNothingUpdatesItselfAsRoot() {
        for path in [
            "/opt/homebrew/Cellar/hotshot/0.3.1/bin/hotshot", "/Applications/Hotshot.app/Contents/MacOS/hotshot",
        ] {
            XCTAssertEqual(detect(path, isRoot: true), .manual(.runningAsRoot), path)
        }
    }

    func testRunningVersionPrefersTheStampThenTheHomebrewFolder() {
        let keg = "/opt/homebrew/Cellar/hotshot/0.3.1_2/bin/hotshot"
        XCTAssertEqual(runningVersion(stamped: "dev", executablePath: keg), "0.3.1")
        XCTAssertEqual(runningVersion(stamped: "0.4.0", executablePath: keg), "0.4.0")
        XCTAssertEqual(runningVersion(stamped: "dev", executablePath: "/usr/local/bin/hotshot"), "dev")
        XCTAssertNil(HomebrewKeg(path: "/opt/homebrew/Cellar/hotshot/"))
    }
}
