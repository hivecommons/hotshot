import XCTest

@testable import HotshotCore

/// Comparing the running build with the latest release, and the once-a-day
/// rule for asking (#541).
final class ReleaseVersionTests: XCTestCase {
    private func release(_ tag: String) throws -> ReleaseVersion {
        try XCTUnwrap(ReleaseVersion(tag: tag), tag)
    }

    func testParsesReleaseTagsOnly() throws {
        XCTAssertEqual(try release("v0.3.1").description, "0.3.1")
        XCTAssertEqual(try release("v10.20.30").tag, "v10.20.30")
        for bad in [
            "", "v", "0.3.1", "v0.3", "v0.3.1.2", "v0.3.x", "v0..1", "v0.3.1-rc1", "v0.3.1 ", "v-1.0.0",
            "v0.3.1;rm", "--upload-pack=x", "v٣.0.0", "v99999999999999999999.0.0",
        ] {
            XCTAssertNil(ReleaseVersion(tag: bad), bad)
        }
    }

    func testOrdersByNumberNotByText() throws {
        XCTAssertLessThan(try release("v0.9.0"), try release("v0.10.0"))
        XCTAssertLessThan(try release("v0.3.9"), try release("v0.3.10"))
        XCTAssertLessThan(try release("v0.99.99"), try release("v1.0.0"))
    }

    func testOffersOnlyANewerRelease() throws {
        let latest = try release("v0.4.0")
        let expected: [(build: String, isNewer: Bool)] = [
            ("0.3.1", true),
            ("0.3.1-dirty", true),
            ("0.3.1-30-gbfeae15", true),
            ("0.4.0", false),
            ("0.4.0-dirty", false),
            ("0.4.0-1-gbfeae15", false),
            ("0.4.0-1-gbfeae15-dirty", false),
            ("0.5.0", false),
            ("1.0.0", false),
            // Before 0.4.0, not after it.
            ("0.4.0-rc1", true),
            ("0.4.0-rc1-3-gbfeae15", true),
            ("0.5.0-rc1", false),
        ]
        for (build, isNewer) in expected {
            XCTAssertEqual(HotshotCore.isNewer(latest, thanBuild: build), isNewer, build)
            XCTAssertTrue(buildCanBeUpdated(build), build)
        }
    }

    func testBuildAheadOfTheLatestReleaseIsNotOfferedADowngrade() throws {
        XCTAssertFalse(isNewer(try release("v0.3.1"), thanBuild: "0.3.1-30-gbfeae15"))
    }

    func testBuildsWithoutAReleaseAreNeverUpdated() throws {
        let latest = try release("v9.9.9")
        for build in ["dev", "", "bfeae15", "1234567", "bfeae15-dirty", "0.0.0"] {
            XCTAssertFalse(buildCanBeUpdated(build), build)
            XCTAssertFalse(isNewer(latest, thanBuild: build), build)
        }
    }

    func testDisplayVersion() {
        XCTAssertEqual(displayVersion("0.3.1-30-gbfeae15"), "v0.3.1-30-gbfeae15")
        XCTAssertEqual(displayVersion("dev"), "dev")
        XCTAssertEqual(displayVersion("1234567"), "1234567")
    }

    func testChecksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func due(_ secondsAgo: TimeInterval?, enabled: Bool = true) -> Bool {
            updateCheckIsDue(
                enabled: enabled, lastAttempt: secondsAgo.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertTrue(due(nil))
        XCTAssertFalse(due(0))
        XCTAssertFalse(due(UPDATE_CHECK_INTERVAL_SECONDS - 1))
        XCTAssertTrue(due(UPDATE_CHECK_INTERVAL_SECONDS))
        XCTAssertTrue(due(-60), "a clock that was moved back must not block checking")
        XCTAssertFalse(due(nil, enabled: false))
        XCTAssertFalse(due(UPDATE_CHECK_INTERVAL_SECONDS * 2, enabled: false))
    }
}
