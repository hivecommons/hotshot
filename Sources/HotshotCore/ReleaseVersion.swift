import Foundation

/// A published hotshot release, `vX.Y.Z`. Parsing is strict (three plain
/// numbers and nothing else) because the tag comes from the network and ends
/// up in URLs and command arguments.
public struct ReleaseVersion: Comparable, Hashable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// Parses `X.Y.Z`; nil for anything else.
    public init?(number: String) {
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { part -> Int? in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard parts.count == 3, values.count == 3 else { return nil }
        (major, minor, patch) = (values[0], values[1], values[2])
    }

    /// Parses a release tag, `vX.Y.Z`; nil for anything else.
    public init?(tag: String) {
        guard tag.hasPrefix("v") else { return nil }
        self.init(number: String(tag.dropFirst()))
    }

    /// `X.Y.Z`, the form `scripts/build.sh` stamps into a build of the tag.
    public var description: String { "\(major).\(minor).\(patch)" }

    /// `vX.Y.Z`
    public var tag: String { "v\(self)" }

    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Where a build sits relative to the releases, read from the `git describe`
/// string `scripts/build.sh` stamps into it.
private struct BuildPosition {
    let base: ReleaseVersion
    /// True for a build of something before `base`, such as `0.4.0-rc1`.
    let isPrerelease: Bool

    /// nil when the string names no release: `dev` (plain `swift build`), a
    /// bare commit (a clone without tags), or `0.0.0` (no git checkout).
    init?(_ build: String) {
        let parts = build.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let base = ReleaseVersion(number: String(parts[0])), base != ReleaseVersion(number: "0.0.0")
        else { return nil }
        self.base = base
        let suffix = parts.count == 2 ? String(parts[1]) : ""
        // `git describe` suffixes: commits after the tag, uncommitted changes.
        isPrerelease =
            !suffix.isEmpty
            && suffix.range(
                of: "^([0-9]+-g[0-9a-f]+(-dirty)?|dirty)$", options: .regularExpression) == nil
    }
}

/// True when `build` can be compared with a release at all. A development
/// build cannot, so it is never offered one.
public func buildCanBeUpdated(_ build: String) -> Bool {
    BuildPosition(build) != nil
}

/// True only when `release` is newer than the running `build`. A build with
/// commits on top of a tag (`0.3.1-30-gbfeae15`) is newer than that tag.
public func isNewer(_ release: ReleaseVersion, thanBuild build: String) -> Bool {
    guard let position = BuildPosition(build) else { return false }
    return position.isPrerelease ? release >= position.base : release > position.base
}

/// How a build is named in the menu: `v0.3.1`, or `dev` as it is.
public func displayVersion(_ build: String) -> String {
    build.first?.isNumber == true && build.contains(".") ? "v\(build)" : build
}

/// Shortest time between two checks for a newer release.
public let UPDATE_CHECK_INTERVAL_SECONDS: TimeInterval = 24 * 60 * 60

/// True when the app may look for a newer release now: checking is on and the
/// last attempt was at least a day ago. A last attempt in the future (the
/// clock was moved back) does not block checking.
public func updateCheckIsDue(enabled: Bool, lastAttempt: Date?, now: Date) -> Bool {
    guard enabled else { return false }
    guard let lastAttempt else { return true }
    let elapsed = now.timeIntervalSince(lastAttempt)
    return elapsed < 0 || elapsed >= UPDATE_CHECK_INTERVAL_SECONDS
}
