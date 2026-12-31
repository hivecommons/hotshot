import Foundation

/// How the running copy of hotshot was installed, which decides how it can be
/// updated.
public enum InstallMethod: Equatable {
    /// Installed by the Homebrew formula; `prefix` is that Homebrew's root.
    case homebrew(prefix: String)
    /// `Hotshot.app` in an Applications folder the user can write to.
    case appBundle(path: String)
    /// Anything hotshot must not replace by itself.
    case manual(ManualReason)
}

/// Why hotshot leaves an update to the user.
public enum ManualReason: Equatable {
    /// Running as root: an update must never run with elevated rights.
    case runningAsRoot
    /// `Hotshot.app` outside an Applications folder, or one the user cannot
    /// change without an administrator.
    case appNotReplaceable
    /// A bare binary copied somewhere by hand (`/usr/local/bin`, a checkout).
    case copiedBinary
}

/// A version of hotshot inside a Homebrew Cellar.
public struct HomebrewKeg: Equatable {
    public let prefix: String
    /// The formula version without Homebrew's `_N` rebuild suffix.
    public let version: String

    /// Reads `<prefix>/Cellar/hotshot/<version>/...`. `path` must have its
    /// symlinks resolved, since `<prefix>/bin/hotshot` is one.
    public init?(path: String) {
        let parts = path.components(separatedBy: "/Cellar/hotshot/")
        guard parts.count == 2, let directory = parts[1].split(separator: "/").first else { return nil }
        prefix = parts[0]
        version = String(directory.prefix { $0 != "_" })
    }
}

/// Tell how the binary at `executablePath` (symlinks resolved) was installed.
public func detectInstallMethod(
    executablePath: String,
    applicationsDirectories: [String],
    isRoot: Bool,
    isWritable: (String) -> Bool
) -> InstallMethod {
    if isRoot { return .manual(.runningAsRoot) }
    if let keg = HomebrewKeg(path: executablePath) { return .homebrew(prefix: keg.prefix) }
    let bundleSuffix = "/Contents/MacOS/hotshot"
    guard executablePath.hasSuffix(".app" + bundleSuffix) else { return .manual(.copiedBinary) }
    let bundle = String(executablePath.dropLast(bundleSuffix.count))
    let parent = (bundle as NSString).deletingLastPathComponent
    guard applicationsDirectories.contains(parent), isWritable(parent), isWritable(bundle) else {
        return .manual(.appNotReplaceable)
    }
    return .appBundle(path: bundle)
}

/// The version of the running build. The Homebrew formula builds with a plain
/// `swift build`, which stamps nothing, so for that install the version comes
/// from the folder Homebrew put the binary in.
public func runningVersion(stamped: String, executablePath: String) -> String {
    stamped == "dev" ? HomebrewKeg(path: executablePath)?.version ?? stamped : stamped
}
