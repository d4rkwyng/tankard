import Foundation

// v0.4: the extra reads behind the vulnerability scan, the Size column and
// "Include self-updating apps". All read-only; none goes through the
// command queue.

public enum InsightError: Error, CustomStringConvertible, Equatable {
    /// This brew has no such command (older than brew 7 for `vulns`).
    case unsupported(String)

    public var description: String {
        switch self {
        case .unsupported(let s): return s
        }
    }
}

extension BrewClient {
    /// `brew vulns --json`: every installed formula, checked against
    /// OSV.dev by brew (brew makes the network request, not Tankard).
    public static let vulnsArguments = ["vulns", "--json"]
    /// `brew info --sizes`: every installed formula and cask.
    public static let sizesArguments = ["info", "--sizes"]
    /// `brew outdated --greedy --cask --json=v2`: casks, including ones
    /// that update themselves (`auto_updates true`) and `version :latest`.
    public static let greedyOutdatedArguments = ["outdated", "--greedy", "--cask", "--json=v2"]

    /// Runs `brew vulns --json` and reads stdout only. brew exits 1 whenever
    /// it finds anything or skips an untrusted tap, so the exit code alone
    /// means little: JSON that decodes wins.
    public func vulnerabilityScan(env: [String: String], now: Date = Date()) async throws -> VulnerabilityScan {
        let command = "brew " + Self.vulnsArguments.joined(separator: " ")
        let r = try await runner.run(installation.brewPath, Self.vulnsArguments, environment: env)
        if let json = try? BrewVulnsJSON.decode(stdout: r.stdout) {
            return VulnerabilityScan(json: json, scannedAt: now, stderr: r.stderrString)
        }
        let err = r.stderrString
        if err.contains("Unknown command") || err.contains("Invalid usage") && err.contains("vulns") {
            throw InsightError.unsupported(String(localized: "This brew has no `brew vulns` (it is new in Homebrew 7). Run `brew update` to get it."))
        }
        if r.exitCode != 0 {
            throw BrewClientError.commandFailed(command: command, exitCode: r.exitCode, stderr: err)
        }
        throw BrewClientError.badJSON(command: command, underlying: "no JSON on stdout")
    }

    /// Runs `brew info --sizes` and parses its table.
    public func diskSizes(env: [String: String], now: Date = Date()) async throws -> DiskSizes {
        let r = try await runner.run(installation.brewPath, Self.sizesArguments, environment: env)
        let sizes = DiskSizes.parse(r.stdoutString, measuredAt: now)
        if r.exitCode != 0 && sizes.formulae.isEmpty && sizes.casks.isEmpty {
            throw BrewClientError.commandFailed(command: "brew info --sizes", exitCode: r.exitCode, stderr: r.stderrString)
        }
        return sizes
    }

    /// Casks `brew outdated --greedy` reports.
    public func greedyOutdatedCasks(env: [String: String]) async throws -> BrewOutdatedJSON {
        try await brewJSON(BrewOutdatedJSON.self, Self.greedyOutdatedArguments, env: env).0
    }

    /// As `greedyOutdatedCasks`, with brew's exit status (valid JSON from a
    /// failing command still decodes).
    public func greedyOutdatedCasksChecked(env: [String: String]) async throws -> (BrewOutdatedJSON, exitCode: Int32) {
        let r = try await brewJSONChecked(BrewOutdatedJSON.self, Self.greedyOutdatedArguments, env: env)
        return (r.0, r.2)
    }
}

/// "Include self-updating apps": casks only `--greedy` calls outdated.
public enum SelfUpdatingCasks {
    /// Marks casks in `greedy` that brew's normal `outdated` flag skipped as
    /// upgradable (`selfUpdatingUpgrade`), with the version brew would
    /// upgrade to. Names in `brew outdated` are cask tokens.
    public static func mark(_ report: StatusReport, greedy: BrewOutdatedJSON) -> StatusReport {
        let byToken = Dictionary(greedy.casks.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var r = report
        // A cask whose version is past the tap's (`newer`) is left alone:
        // that is not an upgrade.
        for i in r.packages.indices where r.packages[i].kind == .cask && !r.packages[i].upgradeAvailable
            && r.packages[i].status != .newer {
            let p = r.packages[i]
            guard let e = byToken[p.name] ?? byToken[p.fullName] else { continue }
            r.packages[i].upgradeAvailable = true
            r.packages[i].selfUpdatingUpgrade = true
            r.packages[i].currentVersion = e.currentVersion
        }
        r.summary = StatusSummary(packages: r.packages)
        return r
    }

    /// Undoes `mark` (the setting was turned off): back to brew's own flag.
    /// 0.8: `keeping` keeps the casks the user chose "Homebrew updates it" for.
    public static func unmark(_ report: StatusReport, keeping: (Package) -> Bool = { _ in false }) -> StatusReport {
        guard report.packages.contains(where: { $0.selfUpdatingUpgrade == true && !keeping($0) }) else { return report }
        var r = report
        for i in r.packages.indices where r.packages[i].selfUpdatingUpgrade == true && !keeping(r.packages[i]) {
            r.packages[i].upgradeAvailable = false
            r.packages[i].selfUpdatingUpgrade = nil
        }
        r.summary = StatusSummary(packages: r.packages)
        return r
    }

    /// Restores auto-updating casks that brew's regular outdated flag
    /// omitted although the app itself is older than the tap's version.
    /// This also covers the initial status read before `outdated --greedy`
    /// has returned.
    ///
    /// A receipt older than the tap is not enough: the app may have updated
    /// itself, which leaves the receipt behind. brew then calls the cask
    /// current, and `brew upgrade --cask` warns "no newer app version was
    /// detected", changes nothing and exits 0. So the app bundle must be
    /// clearly older too (`CaskBundleVersion.isOlder`). With no bundle
    /// version, or one that can't be compared, brew's answer stands.
    public static func recoverFromInfoVersions(_ report: StatusReport) -> StatusReport {
        var r = report
        for i in r.packages.indices {
            let p = r.packages[i]
            guard p.kind == .cask, p.autoUpdates == true, p.status != .newer,
                  !p.upgradeAvailable,
                  let current = p.currentVersion,
                  !p.installedVersion.isEmpty,
                  p.installedVersion != "latest", current != "latest",
                  BrewVersion(p.installedVersion).compare(to: BrewVersion(current)) == -1,
                  CaskBundleVersion.isOlder(short: p.bundleShortVersion, build: p.bundleVersion, than: current)
            else { continue }
            r.packages[i].upgradeAvailable = true
            r.packages[i].selfUpdatingUpgrade = true
        }
        r.summary = StatusSummary(packages: r.packages)
        return r
    }
}

/// Compares an app bundle's versions with a cask version string. A cask
/// version is often not written the way the app writes its own
/// ("1.100.59.0,200.59" against a short version "1.100.59" and a build
/// "200.59"), so only like is compared with like, and anything unclear
/// gives no answer.
public enum CaskBundleVersion {
    /// Whether the app bundle is clearly older than cask version `cask`:
    /// the short version against the part before the first comma, the build
    /// against the part after it. False when either says the app is current
    /// or newer, when the versions can't be compared, when brew gave none,
    /// and when only the build can be compared.
    public static func isOlder(short: String?, build: String?, than cask: String) -> Bool {
        let parts = cask.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let primary = parts.first ?? cask
        let secondary = parts.count > 1 ? parts[1] : nil
        // Written exactly as the cask has it: current.
        if short == primary || build == primary || (secondary != nil && build == secondary) { return false }
        let byShort = short.flatMap { compare($0, primary) }
        // A build is compared only with a second part of the same dotted
        // shape: that part can also be a download id, and a build alone
        // says nothing about the part before the comma.
        var byBuild: Int?
        if let build, let secondary {
            let a = components(build), b = components(secondary)
            if let a, let b, a.count == b.count, a.count > 1 { byBuild = compare(build, secondary) }
        }
        if let byShort { return byShort == -1 && (byBuild ?? -1) == -1 }
        // No comparable short version: a build against the part after the
        // comma is no evidence, since that part may be a download id that
        // only happens to look like a build.
        return false
    }

    /// -1, 0 or 1 for two dotted numbers ("1.100.59"). nil when either is
    /// anything else, when only one of them is a single number (a build
    /// count or a date against a dotted version), or when they differ only
    /// because one stops early ("1.104" against "1.104.7").
    static func compare(_ a: String, _ b: String) -> Int? {
        guard let x = components(a), let y = components(b), (x.count == 1) == (y.count == 1),
              let c = BrewVersion(a).compare(to: BrewVersion(b)) else { return nil }
        if c != 0, zip(x, y).allSatisfy({ BrewVersion($0) == BrewVersion($1) }) { return nil }
        return c
    }

    fileprivate static func components(_ s: String) -> [String]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let numeric = parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
        return numeric ? parts : nil
    }
}

public extension Package {
    /// A self-updating cask's app version, when it is clearly not the one
    /// in Homebrew's receipt (`installedVersion`): the short version when it
    /// differs from the receipt's part before the first comma, or the short
    /// version and build ("4.2,421") when only the build differs from the
    /// part after it. Parts are compared exactly, never by substring. nil
    /// when the app and the receipt agree, when they can't be compared,
    /// when brew gave no short version, and for every other package.
    var appVersionBeyondReceipt: String? {
        guard kind == .cask, autoUpdates == true, let short = bundleShortVersion else { return nil }
        let parts = installedVersion.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let primary = parts.first ?? installedVersion
        let secondary = parts.count > 1 ? parts[1] : nil
        // A build-numbered cask ("4180") records the build, not the short version.
        if secondary == nil, bundleVersion == installedVersion { return nil }
        if short != primary {
            guard let c = CaskBundleVersion.compare(short, primary) else { return nil }
            if c != 0 { return short }
        }
        // The short version agrees; tell whether the build moved on. Only a
        // build of the same dotted shape as the recorded one is compared.
        guard let secondary, let build = bundleVersion, build != secondary,
              let a = CaskBundleVersion.components(build), let b = CaskBundleVersion.components(secondary),
              a.count == b.count else { return nil }
        return "\(short),\(build)"
    }
}
