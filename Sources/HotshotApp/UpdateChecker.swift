import Foundation
import HotshotCore

/// The one address the update check talks to: the project's latest published
/// release (drafts and pre-releases are never returned here).
public let LATEST_RELEASE_URL = URL(
    string: "https://api.github.com/repos/hivecommons/hotshot/releases/latest")!
public let UPDATE_CHECK_TIMEOUT_SECONDS: TimeInterval = 10

public enum UpdateCheckError: Error, Equatable {
    case badResponse
}

/// Read the version out of the releases endpoint's answer.
public func parseLatestRelease(_ data: Data) throws -> ReleaseVersion {
    struct Release: Decodable { let tag_name: String }
    guard let release = try? JSONDecoder().decode(Release.self, from: data),
        let version = ReleaseVersion(tag: release.tag_name)
    else { throw UpdateCheckError.badResponse }
    return version
}

/// Ask for the latest release. Sends no cookies, no identifiers, and fixed
/// header values in place of the ones that would name the Mac's system
/// version and language. `completion` runs on a background queue.
public func fetchLatestRelease(
    configuration: URLSessionConfiguration = .ephemeral,
    completion: @escaping (Result<ReleaseVersion, Error>) -> Void
) {
    configuration.timeoutIntervalForRequest = UPDATE_CHECK_TIMEOUT_SECONDS
    configuration.timeoutIntervalForResource = UPDATE_CHECK_TIMEOUT_SECONDS
    configuration.httpShouldSetCookies = false
    configuration.httpAdditionalHeaders = [
        "Accept": "application/vnd.github+json",
        "Accept-Language": "en",
        "User-Agent": "hotshot",
    ]
    let session = URLSession(configuration: configuration)
    session.dataTask(with: LATEST_RELEASE_URL) { data, response, error in
        completion(
            Result {
                if let error { throw error }
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data else {
                    throw UpdateCheckError.badResponse
                }
                return try parseLatestRelease(data)
            })
    }.resume()
    session.finishTasksAndInvalidate()
}

/// Decides when to look for a newer release and remembers the answer, so the
/// menu still offers it after a restart without asking again the same day.
/// Use from the main thread; `fetch` must call back on it too.
public final class UpdateChecker {
    public typealias Fetch = (@escaping (Result<ReleaseVersion, Error>) -> Void) -> Void

    private let build: String
    private let defaults: UserDefaults
    private let isEnabled: () -> Bool
    private let now: () -> Date
    private let fetch: Fetch
    private let diagnostic: (DiagnosticEvent, DiagnosticSeverity, String?) -> Void
    private let onChange: () -> Void

    public init(
        build: String,
        defaults: UserDefaults = .standard,
        isEnabled: @escaping () -> Bool,
        now: @escaping () -> Date = Date.init,
        fetch: @escaping Fetch,
        diagnostic: @escaping (DiagnosticEvent, DiagnosticSeverity, String?) -> Void,
        onChange: @escaping () -> Void
    ) {
        self.build = build
        self.defaults = defaults
        self.isEnabled = isEnabled
        self.now = now
        self.fetch = fetch
        self.diagnostic = diagnostic
        self.onChange = onChange
    }

    /// The release to offer: newer than the running build, and only while
    /// checking is on.
    public var available: ReleaseVersion? {
        guard isEnabled(),
            let release = defaults.string(forKey: PREF_LATEST_RELEASE).flatMap(ReleaseVersion.init(tag:)),
            isNewer(release, thanBuild: build)
        else { return nil }
        return release
    }

    /// Look for a newer release, unless checking is off, this is a
    /// development build, or the last attempt was less than a day ago. The
    /// attempt is recorded first, so a failed one also counts for the day.
    public func checkIfDue() {
        let lastAttempt = defaults.object(forKey: PREF_LAST_UPDATE_CHECK) as? Date
        guard buildCanBeUpdated(build),
            updateCheckIsDue(enabled: isEnabled(), lastAttempt: lastAttempt, now: now())
        else { return }
        defaults.set(now(), forKey: PREF_LAST_UPDATE_CHECK)
        fetch { [weak self] result in self?.finish(result) }
    }

    private func finish(_ result: Result<ReleaseVersion, Error>) {
        switch result {
        case .success(let release):
            defaults.set(release.tag, forKey: PREF_LATEST_RELEASE)
            if let available { diagnostic(.updateAvailable, .info, available.tag) }
            onChange()
        case .failure(let error):
            diagnostic(.updateCheckFailed, .warn, "code=\((error as NSError).code)")
        }
    }
}
