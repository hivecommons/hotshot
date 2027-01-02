import Foundation
import XCTest

@testable import HotshotCore

/// The issue forms under `.github/ISSUE_TEMPLATE/` and the prow `OWNERS`
/// file restate facts that live in code: which terminals macOS hotshot
/// recognises, which AI CLIs it classifies, the verbose-logging switch, the
/// shape of a diagnostic line, the screenshot formats the README documents,
/// and the repo paths the forms link to. Nothing
/// executes that prose, so a new terminal, a renamed env var or a moved
/// runbook leaves the forms quietly wrong. These tests pin the prose to the
/// constants it describes, the same way `DiagnosticEventTests` pins event
/// names to `Sources/`.
final class RepoMetadataDriftTests: XCTestCase {
    private static let issueFormDirectory = ".github/ISSUE_TEMPLATE"
    private static let bugReportForm = ".github/ISSUE_TEMPLATE/bug_report.yml"
    private static let targetRequestForm = ".github/ISSUE_TEMPLATE/target_request.yml"
    private static let classificationSource = "Sources/HotshotCore/TargetClassification.swift"

    /// Display name the bug form uses for each recognised terminal bundle.
    /// Adding a bundle to `TERMINAL_BUNDLE_IDS` without a row here (and a
    /// mention in the form) fails `testBugReportNamesEveryRecognisedTerminal`.
    private static let terminalDisplayNames: [String: String] = [
        "com.googlecode.iterm2": "iTerm2",
        "com.apple.Terminal": "Terminal.app",
        "net.kovidgoyal.kitty": "Kitty",
        "io.alacritty": "Alacritty",
        "dev.warp.Warp-Stable": "Warp",
        "com.mitchellh.ghostty": "Ghostty",
    ]

    /// GitHub login rule: alphanumerics and single hyphens, no leading or
    /// trailing hyphen, at most 39 characters.
    private static let githubLoginPattern = "^[A-Za-z0-9](?:-?[A-Za-z0-9]){0,38}$"

    private var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // HotshotCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // package root
    }

    private func repoText(_ relativePath: String) throws -> String {
        try String(contentsOf: packageRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func repoFileExists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: packageRoot.appendingPathComponent(relativePath).path)
    }

    private func issueForms() throws -> [(name: String, text: String)] {
        let dir = packageRoot.appendingPathComponent(Self.issueFormDirectory)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
            .sorted()
        return try names.map { name in
            (name: name, text: try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8))
        }
    }

    /// First capture group of every match of `pattern` in `text`.
    private func captures(
        _ pattern: String, in text: String, options: NSRegularExpression.Options = []
    ) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// The YAML block of the form element whose `id:` is `id`, up to the
    /// next element (`- type:`) or end of file. Text-level on purpose: the
    /// forms are small and Foundation has no YAML parser.
    private func formElement(id: String, in form: String) throws -> String {
        let start = try XCTUnwrap(form.range(of: "id: \(id)\n"), "form has no element with id \(id)")
        let rest = form[start.upperBound...]
        let end = rest.range(of: "- type:")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    // MARK: - issue forms: shape

    func testEveryIssueFormHasTheRequiredTopLevelKeys() throws {
        let forms = try issueForms()
        XCTAssertFalse(forms.isEmpty, "no issue forms found under \(Self.issueFormDirectory)")
        for form in forms {
            if form.name == "config.yml" {
                XCTAssertTrue(form.text.contains("blank_issues_enabled:"), "config.yml must set blank_issues_enabled")
                XCTAssertTrue(form.text.contains("contact_links:"), "config.yml must declare contact_links")
                continue
            }
            for key in ["name:", "description:", "title:", "labels:", "body:"] {
                XCTAssertTrue(
                    form.text.contains("\n\(key)") || form.text.hasPrefix(key),
                    "\(form.name) lacks top-level \(key)")
            }
            XCTAssertTrue(form.text.contains("\n  - type: "), "\(form.name) body has no elements")
        }
    }

    func testIssueFormElementIdsAreUniquePerForm() throws {
        for form in try issueForms() where form.name != "config.yml" {
            let ids = try captures("^    id: ([a-z][a-z0-9-]*)$", in: form.text, options: .anchorsMatchLines)
            XCTAssertEqual(ids.count, Set(ids).count, "\(form.name) repeats an element id: \(ids)")
        }
    }

    // MARK: - issue forms: facts pinned to code

    func testBugReportNamesEveryRecognisedTerminal() throws {
        XCTAssertEqual(
            Set(Self.terminalDisplayNames.keys), TERMINAL_BUNDLE_IDS,
            "TERMINAL_BUNDLE_IDS changed: update terminalDisplayNames and the Terminal field of bug_report.yml")
        let terminalField = try formElement(id: "terminal", in: try repoText(Self.bugReportForm))
        for (bundleID, name) in Self.terminalDisplayNames.sorted(by: { $0.key < $1.key }) {
            XCTAssertTrue(
                terminalField.contains(name),
                "bug_report.yml Terminal field does not mention \(name) (\(bundleID))")
        }
    }

    func testBugReportCLIDropdownMatchesTheClassifier() throws {
        let cliField = try formElement(id: "cli", in: try repoText(Self.bugReportForm))
        // Options read "Claude Code (claude)" or, when the product name is the
        // executable, just "aider"; the escape hatch "other / none" is skipped.
        let options = try captures("^ *- (.+)$", in: cliField, options: .anchorsMatchLines)
        let formNames = try options.filter { $0 != "other / none" }.map { option -> String in
            try captures("\\(([a-z0-9-]+)\\)", in: option).first ?? option
        }
        XCTAssertFalse(formNames.isEmpty, "bug_report.yml CLI dropdown lists no AI CLIs")

        let source = try repoText(Self.classificationSource)
        let classifiedNames = Set(try captures("name == \"([a-z0-9-]+)\"", in: source))
        XCTAssertEqual(
            Set(formNames), classifiedNames,
            "bug_report.yml CLI options must list exactly the executables classifyCommands recognises")

        for name in formNames {
            let cli = classifyCommands([name])
            XCTAssertNotNil(cli, "\(name) is offered in the form but classifyCommands ignores it")
            XCTAssertEqual(cli, classifyCommands(["/usr/local/bin/\(name) --flag"]), "\(name) must classify by basename")
        }
        XCTAssertTrue(cliField.contains("other / none"), "the dropdown needs an escape hatch for unrecognised CLIs")
    }

    /// `contract/ai-cli-targets.json` declares itself normative for the
    /// executable names every platform's classifier recognises, but the
    /// fixture replay only checks one direction: a contract name missing
    /// from `classifyCommands` fails the replay, while a name added to
    /// `classifyCommands` without a contract edit fails nothing — the Linux
    /// and Windows classifiers keep returning `unknown` for that executable,
    /// the exact cross-platform divergence the contract exists to prevent.
    /// This test pins the reverse direction: the names the classifier
    /// compares must be exactly the contract's `kinds[].names[]`.
    func testClassifierNamesMatchTheContractKinds() throws {
        struct ContractTargets: Decodable {
            struct Kind: Decodable { let names: [String] }
            let kinds: [String: Kind]
        }
        let contract = try JSONDecoder().decode(
            ContractTargets.self,
            from: Data(contentsOf: packageRoot.appendingPathComponent("contract/ai-cli-targets.json")))
        let contractNames = Set(contract.kinds.values.flatMap(\.names))
        XCTAssertFalse(contractNames.isEmpty, "contract/ai-cli-targets.json declares no kinds names")

        let source = try repoText(Self.classificationSource)
        let classifiedNames = Set(try captures("name == \"([a-z0-9-]+)\"", in: source))
        XCTAssertEqual(
            classifiedNames, contractNames,
            "classifyCommands and contract/ai-cli-targets.json disagree: a CLI name added to the classifier must be added to the contract's kinds and the fixtures first, and a contract name must not be dropped from the classifier")
    }

    func testTargetRequestFormDescribesTheInjectionFormats() throws {
        let form = try repoText(Self.targetRequestForm)
        XCTAssertTrue(form.contains("Claude Code gets `[path] `"), "target_request.yml must say Claude gets the bracketed form")
        XCTAssertEqual(classifyCommands(["claude"]), .claude)
        for name in ["copilot", "aider", "opencode"] {
            XCTAssertEqual(classifyCommands([name]), .plainPath, "\(name) is documented as a bare-path CLI")
        }
        XCTAssertEqual(classifyCommands(["gemini"]), .atPath)
        XCTAssertTrue(form.contains("Gemini CLI gets `@path `"), "target_request.yml must name the @path CLI")
        XCTAssertTrue(
            form.contains("GitHub Copilot CLI, aider and OpenCode get a bare escaped path"),
            "target_request.yml must name the bare-path CLIs")
        XCTAssertTrue(form.contains("`osascript -e 'id of app"), "the form must tell reporters how to find a bundle id")
    }

    func testBugReportDiagnosticGuidanceMatchesLogging() throws {
        let logsField = try formElement(id: "logs", in: try repoText(Self.bugReportForm))
        XCTAssertTrue(
            logsField.contains("`\(VERBOSE_LOGGING_ENV_VAR)=1`"),
            "bug_report.yml must name \(VERBOSE_LOGGING_ENV_VAR)=1 as the verbose switch")
        XCTAssertTrue(logsField.contains("`Hotshot [LEVEL] event.name`"), "bug_report.yml must show the diagnostic line shape")
        XCTAssertEqual(diagnosticLine(event: "event.name", severity: .warn), "Hotshot [WARN] event.name")
        XCTAssertTrue(logsField.contains("redact"), "the form must say the default output is redacted")
        XCTAssertTrue(repoFileExists("linux/hotshot-capture.sh"), "the form names `hotshot-capture`; its source moved")
        XCTAssertTrue(repoFileExists("windows/hotshot-capture.ps1"), "the form names `hotshot-capture.ps1`; it moved")
    }

    /// Every platform restates the GitHub repository identity while checking
    /// and downloading updates. Their own tests only pin those copies in
    /// isolation, so pin all of them here to one expected slug and URL shape.
    func testUpdateEndpointsMatchTheReleaseRepository() throws {
        let organization = "hivecommons"
        let repositoryName = "hotshot"
        let repository = "\(organization)/\(repositoryName)"
        let formula = "\(organization)/hive/\(repositoryName)"
        let github = "https://github.com/\(repository)"
        let api = "https://api.github.com/repos/\(repository)/releases/latest"
        let checks = [
            ("Sources/HotshotApp/UpdateChecker.swift", api, "latest-release API"),
            ("Sources/HotshotApp/Updater.swift", formula, "Homebrew formula"),
            ("Sources/HotshotApp/Updater.swift", "\(github).git", "source clone URL"),
            (
                "Sources/HotshotApp/Updater.swift",
                "\(github)/releases/download/\\(release.tag)/hotshot-\\(release)-macos.zip",
                "macOS app download URL"
            ),
            (
                "Sources/HotshotApp/UpdateController.swift",
                "\(github)/releases/tag/\\(release.tag)",
                "release page URL"
            ),
            ("linux/hotshot-capture.sh", api, "latest-release API"),
            ("linux/hotshot-capture.sh", "\(github)/archive/refs/tags", "release archive base URL"),
            ("windows/hotshot-capture.ps1", api, "latest-release API"),
            ("windows/HotshotCapture.psm1", api, "latest-release API"),
            (
                "windows/HotshotCapture.psm1",
                "\(github)/archive/refs/tags/v$Version.zip",
                "source archive URL"
            ),
        ]

        for (path, literal, endpoint) in checks {
            XCTAssertTrue(
                try repoText(path).contains(literal),
                "\(path) no longer uses the expected \(endpoint) for \(repository): \(literal)")
        }
    }

    func testRepoLinksInIssueFormsResolveToCheckedInFiles() throws {
        var linked = 0
        for form in try issueForms() {
            let paths = try captures("https://github\\.com/hivecommons/hotshot/blob/main/([^)\\s\"]+)", in: form.text)
            for path in paths {
                linked += 1
                XCTAssertTrue(repoFileExists(path), "\(form.name) links blob/main/\(path), which is not in the checkout")
            }
        }
        XCTAssertGreaterThan(linked, 0, "expected the forms to link SECURITY.md / ROADMAP.md / the runbook")
    }

    // MARK: - README: screenshot formats

    /// The README's FAQ answer "Which image formats does file mode pick up?"
    /// is the only user documentation of `SCREENSHOT_EXTENSIONS`, which gates
    /// both watch-mode injection and the latest-screenshot lookup. Adding a
    /// format to the constant without a README line ships it undocumented
    /// (the #376 class of "my screenshots stopped landing in the terminal"
    /// question), so the answer is pinned to the constant here.
    func testReadmeDocumentsEveryScreenshotFormat() throws {
        let readme = try repoText("README.md")
        let start = try XCTUnwrap(
            readme.range(of: "**Which image formats does file mode pick up?**"),
            "README.md has no FAQ answer naming the injected formats")
        let rest = readme[start.upperBound...]
        let end = rest.range(of: "\n\n**")?.lowerBound ?? rest.endIndex
        let answer = String(rest[..<end])
        // Bare `code` tokens in the answer are exactly the format list:
        // longer tokens (the defaults command, `SCREENSHOT_EXTENSIONS`, the
        // source path) contain spaces, dots, slashes or capitals and never
        // match `[a-z0-9]+` alone.
        let listed = Set(try captures("`([a-z0-9]+)`", in: answer))
        XCTAssertEqual(
            listed, SCREENSHOT_EXTENSIONS,
            "SCREENSHOT_EXTENSIONS changed: update the README's \"Which image formats does file mode pick up?\" answer")
    }

    // MARK: - community links

    /// Hive Commons community entry points, kept in step with the
    /// hivecommons/hive README Community line.
    private static let communityLinks: [(name: String, url: String)] = [
        ("Discord", "https://hivecommons.dev/discord"),
        ("Twitch live stream", "https://www.twitch.tv/hivecommons"),
        ("community meeting", "https://docs.hivecommons.dev/docs/community/meetings"),
    ]

    func testReadmeAndIssueChooserLinkEveryCommunityChannel() throws {
        let readme = try repoText("README.md")
        let chooserURLs = try captures(
            "^ +url:[ \\t]*(\\S+)$", in: try repoText(".github/ISSUE_TEMPLATE/config.yml"),
            options: .anchorsMatchLines)
        for link in Self.communityLinks {
            XCTAssertTrue(readme.contains("](\(link.url))"), "README.md does not link the \(link.name) (\(link.url))")
            XCTAssertTrue(
                chooserURLs.contains(link.url),
                ".github/ISSUE_TEMPLATE/config.yml does not link the \(link.name) (\(link.url))")
        }
    }

    /// CONTRIBUTING.md is where GitHub sends a would-be contributor, so it
    /// must say what to pick up and where to ask, not only how to build.
    func testContributingPointsAtStarterIssuesAndCommunityChannels() throws {
        let contributing = try repoText("CONTRIBUTING.md")
        for label in ["good+first+issue", "help+wanted"] {
            XCTAssertTrue(
                contributing.contains(
                    "](https://github.com/hivecommons/hotshot/issues?q=is%3Aissue+is%3Aopen+label%3A%22\(label)%22)"),
                "CONTRIBUTING.md does not link the open \(label.replacingOccurrences(of: "+", with: " ")) issues")
        }
        XCTAssertTrue(
            contributing.contains("](https://github.com/hivecommons/hotshot/issues/new?template=target_request.yml)"),
            "CONTRIBUTING.md does not link the terminal or AI CLI support request form")
        XCTAssertTrue(repoFileExists(Self.targetRequestForm), "CONTRIBUTING.md links target_request.yml; it moved")
        for link in Self.communityLinks where link.name != "Twitch live stream" {
            XCTAssertTrue(
                contributing.contains("](\(link.url))"), "CONTRIBUTING.md does not link the \(link.name) (\(link.url))")
        }
    }

    // MARK: - runbooks: release-rollback claims

    /// `runbooks/release-rollback.md` restates facts that live elsewhere:
    /// which artifacts a release publishes, which scripts and installers
    /// exist, what the release workflows are called, and which
    /// `scripts/release.sh` subcommands, flags and tokens the operator needs.
    /// `scripts/runbook-events.sh` already pins its event names and fatal
    /// messages; these tests pin the rest (the claims test accepted on
    /// hivecommons/docs#966). The runbook said "no published binary" for a
    /// release after v0.3.0 started attaching a Windows MSI; the artifact
    /// check below fails on that text.
    private static let rollbackRunbook = "runbooks/release-rollback.md"
    private static let releaseWorkflow = ".github/workflows/release.yml"
    private static let windowsReleaseWorkflow = ".github/workflows/release-windows.yml"
    private static let macosReleaseWorkflow = ".github/workflows/release-macos.yml"
    private static let releaseScript = "scripts/release.sh"
    private static let macosReleaseScript = "scripts/release-macos.sh"

    /// Wording that says a release has nothing to download.
    private static let noPublishedArtifactPattern =
        "\\bno (?:published|prebuilt|downloadable|released) (?:binary|binaries|installers?|artifacts?|packages?|builds?)\\b"

    /// The `.msi` asset name `release-windows.yml` uploads with
    /// `gh release upload`, with `$env:VERSION` written as the runbook's
    /// `X.Y.Z` placeholder; nil when the workflow uploads no MSI.
    private func uploadedMSIName(in workflow: String) throws -> String? {
        try captures("gh release upload \\S+ \"([^\"]+\\.msi)\"", in: workflow).first?
            .replacingOccurrences(of: "$env:VERSION", with: "X.Y.Z")
    }

    /// The `.zip` asset name `scripts/release-macos.sh` uploads with
    /// `gh release upload`, with the script's `$VERSION` written as the
    /// runbook's `X.Y.Z` placeholder; nil when the script uploads no zip.
    /// The macOS upload lives in the script, not the workflow, because it
    /// runs on a macOS runner (the same reason the MSI upload lives inline
    /// in its workflow).
    private func uploadedMacOSZipName(in script: String) throws -> String? {
        try captures("gh release upload \\S+ \"([^\"]+\\.zip)\"", in: script).first?
            .replacingOccurrences(of: "$VERSION", with: "X.Y.Z")
    }

    /// What `runbook` gets wrong about the published macOS app download,
    /// given the text of the macOS release script. Empty when it is right.
    private func rollbackMacOSArtifactClaimErrors(runbook: String, macosScript: String) throws -> [String] {
        guard let zip = try uploadedMacOSZipName(in: macosScript) else {
            return runbook.contains("macos.zip")
                ? ["the runbook names a macOS app zip, but \(Self.macosReleaseScript) uploads none"] : []
        }
        var errors: [String] = []
        if !runbook.contains(zip) {
            errors.append(
                "the runbook does not name the release asset \(zip) that \(Self.macosReleaseScript) uploads")
        }
        // The zip is only safe to download because its checksum is published
        // beside it; the runbook must tell the operator to verify with it.
        if !runbook.contains("\(zip).sha256") {
            errors.append(
                "the runbook does not name the checksum asset \(zip).sha256 the download is verified with")
        }
        return errors
    }

    /// What `runbook` gets wrong about the published release artifacts,
    /// given the text of the MSI release workflow. Empty when it is right.
    private func rollbackArtifactClaimErrors(runbook: String, windowsWorkflow: String) throws -> [String] {
        guard let msi = try uploadedMSIName(in: windowsWorkflow) else {
            return runbook.contains(".msi")
                ? ["the runbook names an MSI, but \(Self.windowsReleaseWorkflow) uploads none"] : []
        }
        var errors: [String] = []
        if let claim = runbook.range(
            of: Self.noPublishedArtifactPattern, options: [.regularExpression, .caseInsensitive])
        {
            errors.append(
                "the runbook says \"\(runbook[claim])\", but \(Self.windowsReleaseWorkflow) attaches \(msi) to each release")
        }
        if !runbook.contains(msi) {
            errors.append("the runbook does not name the release asset \(msi) that \(Self.windowsReleaseWorkflow) uploads")
        }
        return errors
    }

    func testRollbackRunbookMatchesThePublishedArtifacts() throws {
        let windowsWorkflow = try repoText(Self.windowsReleaseWorkflow)
        XCTAssertNotNil(try uploadedMSIName(in: windowsWorkflow), "release-windows.yml no longer uploads an MSI")
        XCTAssertTrue(
            try repoText(Self.releaseWorkflow).contains("uses: ./\(Self.windowsReleaseWorkflow)"),
            "release.yml no longer calls release-windows.yml, so a cut release may carry no MSI")
        let errors = try rollbackArtifactClaimErrors(
            runbook: try repoText(Self.rollbackRunbook), windowsWorkflow: windowsWorkflow)
        XCTAssertEqual(errors, [], "\(Self.rollbackRunbook) is out of step with the release artifacts")

        // The macOS app download is a release artifact the same way (issue
        // #544): the runbook must name the zip and its checksum, and the
        // release automation must build them, or a cut release can quietly
        // carry no app to download.
        let macosScript = try repoText(Self.macosReleaseScript)
        XCTAssertNotNil(try uploadedMacOSZipName(in: macosScript), "release-macos.sh no longer uploads an app zip")
        XCTAssertTrue(
            try repoText(Self.releaseWorkflow).contains("uses: ./\(Self.macosReleaseWorkflow)"),
            "release.yml no longer calls release-macos.yml, so a cut release may carry no macOS app zip")
        let macosErrors = try rollbackMacOSArtifactClaimErrors(
            runbook: try repoText(Self.rollbackRunbook), macosScript: macosScript)
        XCTAssertEqual(macosErrors, [], "\(Self.rollbackRunbook) is out of step with the macOS app download")
    }

    /// The runbook's "No macOS app zip" remediation dispatches
    /// `release-macos.yml`, which checks out the named tag and runs
    /// `scripts/release-macos.sh` from that tag's tree. The script entered
    /// the default branch on 2026-12-31 (#547), after every release tag cut
    /// before it, so for those tags the dispatch dead-ended: the checkout
    /// had no script and the job failed with
    /// `bash: scripts/release-macos.sh: No such file or directory` (issue
    /// #571). Two things keep that dead end from coming back: the workflow
    /// refuses a tag whose tree lacks the script with a message naming the
    /// runbook, and the runbook scopes the dispatch to releases from v0.4.0
    /// (the first cut after the script landed), sending older tags to
    /// Contain's build-from-source path.
    func testMacOSZipRemediationIsScopedToTagsThatCarryTheScript() throws {
        let workflow = try repoText(Self.macosReleaseWorkflow)
        // The guard must run before the step that invokes the script, so a
        // tag without it fails with the message, not `No such file or
        // directory`.
        let buildStep = try XCTUnwrap(
            workflow.range(of: "run: bash scripts/release-macos.sh"),
            "\(Self.macosReleaseWorkflow) no longer runs \(Self.macosReleaseScript)")
        let guardStep = try XCTUnwrap(
            workflow.range(of: "test -f scripts/release-macos.sh"),
            "\(Self.macosReleaseWorkflow) no longer refuses a tag whose tree lacks \(Self.macosReleaseScript)")
        XCTAssertTrue(
            guardStep.lowerBound < buildStep.lowerBound,
            "\(Self.macosReleaseWorkflow) must check for \(Self.macosReleaseScript) before running it")
        // The refusal must be actionable: it names the runbook section that
        // says how to get an app for a tag that predates the script.
        let afterGuard = workflow[guardStep.lowerBound...]
        XCTAssertTrue(
            afterGuard.contains("runbooks/release-rollback.md"),
            "the refusal must point at \(Self.rollbackRunbook), like the script's own failure messages do")

        // The runbook must scope the dispatch the same way: the remediation
        // names the first release it can serve and sends older tags to
        // Contain instead of a dispatch that cannot succeed.
        let runbook = try repoText(Self.rollbackRunbook)
        let bullet = try XCTUnwrap(
            runbook.range(of: "- No macOS app zip"),
            "\(Self.rollbackRunbook) no longer has a missing-macOS-zip remediation")
        let rest = runbook[bullet.lowerBound...]
        let end = rest.range(of: "\n- ")?.lowerBound ?? rest.endIndex
        let remediation = String(rest[..<end])
        XCTAssertTrue(
            remediation.contains("v0.4.0"),
            "the missing-zip remediation must say it serves releases from v0.4.0, the first whose tree carries \(Self.macosReleaseScript)")
        XCTAssertTrue(
            remediation.contains("[Contain](#contain)"),
            "the missing-zip remediation must send pre-v0.4.0 tags to Contain's build-from-source path")
    }

    /// The artifact check must catch the text that shipped before this test:
    /// "no published binary" while the MSI workflow attaches an installer.
    func testRollbackArtifactCheckRejectsANoPublishedBinaryClaim() throws {
        let windowsWorkflow = try repoText(Self.windowsReleaseWorkflow)
        let stale = "Releases are tagged on GitHub, but there is no auto-updater and no published binary, so a bad "
            + "change only reaches a machine when its user pulls and rebuilds.\n"
            + (try repoText(Self.rollbackRunbook))
        let errors = try rollbackArtifactClaimErrors(runbook: stale, windowsWorkflow: windowsWorkflow)
        XCTAssertEqual(errors.count, 1, "expected exactly the no-published-binary error, got \(errors)")
        XCTAssertTrue(errors.first?.contains("no published binary") == true, "\(errors)")

        XCTAssertEqual(
            try rollbackArtifactClaimErrors(runbook: "See hotshot-X.Y.Z-x64.msi.", windowsWorkflow: "jobs: {}\n"),
            ["the runbook names an MSI, but \(Self.windowsReleaseWorkflow) uploads none"])
        XCTAssertEqual(
            try rollbackArtifactClaimErrors(runbook: "No MSI here.", windowsWorkflow: windowsWorkflow).count, 1,
            "a runbook that never names the uploaded MSI must fail")
    }

    func testRollbackRunbookRepoPathsExist() throws {
        let runbook = try repoText(Self.rollbackRunbook)
        // Repo-relative paths written in prose or commands. The Windows
        // Compare-Object step writes `windows\hotshot-capture.ps1`.
        let paths = Set(
            try captures(
                "(?<=[\\s`(])((?:scripts|linux|windows|packaging|runbooks|\\.github/workflows)[/\\\\][A-Za-z0-9_./\\\\-]*[A-Za-z0-9_])",
                in: runbook
            ).map { $0.replacingOccurrences(of: "\\", with: "/") })
        for expected in [
            "scripts/build.sh", "scripts/bundle.sh", "scripts/release.sh", Self.macosReleaseScript,
            "linux/install.sh", "windows/install.ps1", Self.releaseWorkflow,
            Self.windowsReleaseWorkflow, Self.macosReleaseWorkflow,
        ] {
            XCTAssertTrue(paths.contains(expected), "expected the runbook to name \(expected); found \(paths.sorted())")
        }
        for path in paths.sorted() {
            XCTAssertTrue(repoFileExists(path), "\(Self.rollbackRunbook) names \(path), which is not in the checkout")
        }
        // Relative Markdown links resolve next to the runbook.
        for link in try captures("\\]\\(([^)#:\\s]+)(?:#[^)]*)?\\)", in: runbook) {
            XCTAssertTrue(repoFileExists("runbooks/\(link)"), "\(Self.rollbackRunbook) links \(link), which does not exist")
        }
    }

    func testRollbackRunbookNamesTheReleaseWorkflowsByTheirNames() throws {
        let runbook = try repoText(Self.rollbackRunbook)
        let workflowName = { (path: String) throws -> String in
            try XCTUnwrap(
                try self.captures("^name: *(.+?) *$", in: try self.repoText(path), options: .anchorsMatchLines).first,
                "\(path) has no top-level name")
        }
        let releaseName = try workflowName(Self.releaseWorkflow)
        let windowsName = try workflowName(Self.windowsReleaseWorkflow)
        XCTAssertTrue(
            runbook.contains("the \"\(releaseName)\" workflow defined in `\(Self.releaseWorkflow)`"),
            "the runbook must tell the operator to disable the \"\(releaseName)\" workflow by its Actions name")
        XCTAssertEqual(
            windowsName, releaseName,
            "the runbook says release-windows.yml shares the name \"\(releaseName)\"; update that sentence")
        XCTAssertTrue(runbook.contains("shares the name \"\(windowsName)\""), "the runbook no longer explains the shared name")

        // `gh run list --workflow X` and `gh workflow run X -f input=` name
        // checked-in workflow files, and each input is a dispatch input.
        let referenced = try captures("(?:--workflow|gh workflow run) ([A-Za-z0-9_.-]+\\.ya?ml)", in: runbook)
        XCTAssertFalse(referenced.isEmpty, "expected the runbook to reference release workflows by file")
        for file in referenced {
            XCTAssertTrue(repoFileExists(".github/workflows/\(file)"), "the runbook references missing workflow \(file)")
        }
        let dispatches = try NSRegularExpression(pattern: "gh workflow run ([A-Za-z0-9_.-]+\\.ya?ml)[^`\\n]*?-f ([a-z_]+)=")
        for match in dispatches.matches(in: runbook, range: NSRange(runbook.startIndex..., in: runbook)) {
            let file = String(runbook[Range(match.range(at: 1), in: runbook)!])
            let input = String(runbook[Range(match.range(at: 2), in: runbook)!])
            let workflow = try repoText(".github/workflows/\(file)")
            let start = try XCTUnwrap(workflow.range(of: "\n  workflow_dispatch:"), "\(file) has no workflow_dispatch trigger")
            let rest = workflow[start.upperBound...]
            let end = rest.range(of: "\n  [a-z_]+:", options: .regularExpression)?.lowerBound ?? rest.endIndex
            XCTAssertTrue(
                rest[..<end].contains("\n      \(input):"),
                "the runbook dispatches \(file) with -f \(input)=, which is not a workflow_dispatch input")
        }
    }

    func testRollbackRunbookCommandsMatchTheScripts() throws {
        let runbook = try repoText(Self.rollbackRunbook)
        let releaseScript = try repoText(Self.releaseScript)

        let subcommands = Set(try captures("scripts/release\\.sh ([a-z]+)", in: runbook))
        XCTAssertTrue(
            subcommands.isSuperset(of: ["cut", "tap"]), "the runbook must tell the operator to run release.sh cut and tap")
        let arms = Set(try captures("^ +([a-z]+)\\) cmd_", in: releaseScript, options: .anchorsMatchLines))
        XCTAssertTrue(
            subcommands.isSubset(of: arms), "the runbook runs release.sh \(subcommands.subtracting(arms).sorted()), which it lacks")

        // Tokens the runbook asks for are the ones the script and workflow read.
        let releaseWorkflow = try repoText(Self.releaseWorkflow)
        let tokens = Set(try captures("\\b([A-Z][A-Z0-9_]*_TOKEN)\\b", in: runbook))
        XCTAssertTrue(tokens.contains("HOTSHOT_TAP_TOKEN"), "the runbook must name HOTSHOT_TAP_TOKEN for a by-hand tap")
        for token in tokens.sorted() {
            XCTAssertTrue(
                releaseScript.contains(token) || releaseWorkflow.contains("secrets.\(token)"),
                "the runbook names \(token), which neither release.sh nor release.yml reads")
        }

        // A `--flag` the runbook passes to a repo script is one the script
        // parses: in the same code span (`scripts/bundle.sh --install`), or
        // as a bare `--flag` span on a line naming exactly one script.
        let scriptPattern = "((?:scripts|linux)/[a-z-]+\\.sh)"
        var checked = 0
        for line in runbook.split(separator: "\n").map(String.init) {
            var pairs: [(String, String)] = []
            for span in try captures("`([^`]+)`", in: line) {
                if let script = try captures("^(?:bash )?\(scriptPattern)", in: span).first {
                    pairs += try captures(" (--[a-z-]+)", in: span).map { (script, $0) }
                }
            }
            let scripts = Set(try captures(scriptPattern, in: line))
            if scripts.count == 1, let script = scripts.first {
                pairs += try captures("`(--[a-z-]+)`", in: line).map { (script, $0) }
            }
            for (script, flag) in pairs {
                checked += 1
                XCTAssertTrue(try repoText(script).contains(flag), "the runbook passes \(flag) to \(script), which does not parse it")
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 3, "expected the bundle.sh and linux/install.sh flags to be checked")
    }

    // MARK: - OWNERS

    func testOwnersListsValidApproversAndReviewers() throws {
        let owners = try repoText("OWNERS")
        var sections: [String: [String]] = [:]
        var current: String?
        for rawLine in owners.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if rawLine.first != " ", line.hasSuffix(":") {
                let key = String(line.dropLast())
                current = key
                sections[key] = []
            } else if line.hasPrefix("- "), let key = current {
                sections[key, default: []].append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else {
                XCTFail("OWNERS has a line prow will not parse: \(rawLine)")
            }
        }

        XCTAssertEqual(Set(sections.keys), ["approvers", "reviewers"], "OWNERS must declare exactly approvers and reviewers")
        for (key, handles) in sections {
            XCTAssertFalse(handles.isEmpty, "OWNERS \(key) is empty: nobody can /approve or /lgtm")
            XCTAssertEqual(handles.count, Set(handles).count, "OWNERS \(key) repeats a handle: \(handles)")
            for handle in handles {
                XCTAssertNotNil(
                    handle.range(of: Self.githubLoginPattern, options: .regularExpression),
                    "OWNERS \(key) entry \(handle) is not a GitHub login")
            }
        }
    }
}
