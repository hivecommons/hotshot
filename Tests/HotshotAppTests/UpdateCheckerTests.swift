import HotshotCore
import XCTest

@testable import HotshotApp

/// Answers every request of a session with a canned response, so the real
/// request can be inspected without a network.
private final class StubProtocol: URLProtocol {
    static var status = 200
    static var body = Data()
    static var failure: Error?
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests.append(request)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class UpdateCheckerTests: XCTestCase {
    private let suite = "hotshot-update-checker-tests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private var enabled = true
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private var fetches = 0
    private var changes = 0
    private var events: [String] = []
    private var answer: Result<ReleaseVersion, Error> = .success(ReleaseVersion(tag: "v0.4.0")!)

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func checker(_ build: String = "0.3.1") -> UpdateChecker {
        UpdateChecker(
            build: build, defaults: defaults, isEnabled: { [unowned self] in self.enabled },
            now: { [unowned self] in self.now },
            fetch: { [unowned self] completion in
                self.fetches += 1
                completion(self.answer)
            },
            diagnostic: { [unowned self] event, severity, detail in
                self.events.append("\(severity.rawValue) \(event.rawValue) \(detail ?? "")")
            },
            onChange: { [unowned self] in self.changes += 1 })
    }

    func testANewerReleaseIsOfferedAndRemembered() {
        let first = checker()
        XCTAssertNil(first.available)
        first.checkIfDue()
        XCTAssertEqual(first.available?.tag, "v0.4.0")
        XCTAssertEqual(events, ["INFO update.available v0.4.0"])
        XCTAssertEqual(changes, 1)

        let afterRestart = checker()
        afterRestart.checkIfDue()
        XCTAssertEqual(afterRestart.available?.tag, "v0.4.0")
        XCTAssertEqual(fetches, 1, "a restart on the same day must not ask again")
        XCTAssertNil(checker("0.4.0").available, "gone once the update is installed")
    }

    func testChecksAgainOnlyAfterADay() {
        let checker = checker()
        checker.checkIfDue()
        now += UPDATE_CHECK_INTERVAL_SECONDS - 1
        checker.checkIfDue()
        XCTAssertEqual(fetches, 1)
        now += 1
        checker.checkIfDue()
        XCTAssertEqual(fetches, 2)
    }

    func testNoCheckAndNoOfferWhileTurnedOff() {
        let checker = checker()
        checker.checkIfDue()
        enabled = false
        now += UPDATE_CHECK_INTERVAL_SECONDS * 10
        checker.checkIfDue()
        XCTAssertEqual(fetches, 1)
        XCTAssertNil(checker.available)
    }

    func testADevelopmentBuildNeverChecks() {
        let checker = checker("dev")
        checker.checkIfDue()
        XCTAssertEqual(fetches, 0)
        XCTAssertNil(checker.available)
    }

    func testABuildAheadOfTheReleaseIsOfferedNothing() {
        let checker = checker("0.4.0-3-gbfeae15")
        checker.checkIfDue()
        XCTAssertNil(checker.available)
        XCTAssertEqual(events, [])
    }

    func testAFailedCheckIsLoggedAndCountsForTheDay() {
        answer = .failure(URLError(.timedOut))
        let checker = checker()
        checker.checkIfDue()
        checker.checkIfDue()
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(events, ["WARN update.check_failed code=-1001"])
        XCTAssertNil(checker.available)
    }

    // MARK: - The request

    private func fetch() -> Result<ReleaseVersion, Error>? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let done = expectation(description: "answer")
        var result: Result<ReleaseVersion, Error>?
        fetchLatestRelease(configuration: configuration) {
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return result
    }

    func testRequestGoesToTheProjectsReleasesAndNamesNobody() throws {
        StubProtocol.requests = []
        (StubProtocol.status, StubProtocol.failure) = (200, nil)
        StubProtocol.body = Data(#"{"tag_name": "v0.4.0", "name": "ignored"}"#.utf8)
        XCTAssertEqual(try fetch()?.get().tag, "v0.4.0")

        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertEqual(
            request.url?.absoluteString, "https://api.github.com/repos/hivecommons/hotshot/releases/latest")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "hotshot")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testBadAnswersAreFailures() {
        StubProtocol.failure = nil
        for (status, body) in [
            (403, #"{"tag_name": "v0.4.0"}"#), (200, "not json"), (200, #"{"tag_name": "nightly"}"#),
        ] {
            (StubProtocol.status, StubProtocol.body) = (status, Data(body.utf8))
            XCTAssertThrowsError(try fetch()?.get(), body) {
                XCTAssertEqual($0 as? UpdateCheckError, .badResponse)
            }
        }
        StubProtocol.failure = URLError(.notConnectedToInternet)
        XCTAssertThrowsError(try fetch()?.get())
    }

    /// Replays the shared release-version fixtures every platform's suite
    /// loads (contract/version-fixtures.json): which `tag_name` strings name
    /// a release, which bare version strings the guards accept, and how two
    /// versions compare. A tag this port accepts but the Linux or Windows
    /// updater rejects splits the fleet — two ports update while the third
    /// logs a failed check — so a contract edit must fail every platform's
    /// CI, not only the one that drifted (#565).
    func testMatchesSharedVersionContractFixtures() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("contract/version-fixtures.json")
        struct TagCase: Decodable { let name: String; let tag: String; let version: String? }
        struct NumberCase: Decodable { let name: String; let number: String; let accept: Bool }
        struct CompareCase: Decodable { let name: String; let left: String; let right: String; let expect: String }
        struct Fixtures: Decodable {
            let endpoint: String
            let tags: [TagCase]
            let numbers: [NumberCase]
            let compare: [CompareCase]
        }
        let fixtures = try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: url))
        XCTAssertEqual(LATEST_RELEASE_URL.absoluteString, fixtures.endpoint)
        XCTAssertFalse(fixtures.tags.isEmpty)
        XCTAssertFalse(fixtures.numbers.isEmpty)
        XCTAssertFalse(fixtures.compare.isEmpty)
        for c in fixtures.tags {
            // Through parseLatestRelease, the same path the daily check takes.
            let data = try JSONEncoder().encode(["tag_name": c.tag])
            let got = (try? parseLatestRelease(data)).map(\.description)
            XCTAssertEqual(got, c.version, c.name)
        }
        for c in fixtures.numbers {
            XCTAssertEqual(ReleaseVersion(number: c.number) != nil, c.accept, c.name)
        }
        for c in fixtures.compare {
            let lhs = try XCTUnwrap(ReleaseVersion(number: c.left), c.left)
            let rhs = try XCTUnwrap(ReleaseVersion(number: c.right), c.right)
            XCTAssertEqual(lhs < rhs ? "<" : lhs == rhs ? "=" : ">", c.expect, c.name)
        }
    }
}
