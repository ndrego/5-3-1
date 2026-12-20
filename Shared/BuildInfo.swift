import Foundation

/// Version info stamped into Info.plist at build time by scripts/stamp-build.sh.
enum BuildInfo {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Number of commits in the build's git history.
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    /// Short git hash; ends in "+" if built with uncommitted changes.
    static var commit: String {
        Bundle.main.infoDictionary?["GitCommit"] as? String ?? "unknown"
    }

    /// e.g. "1.0 (71 · 50c7963)"
    static var display: String {
        "\(version) (\(build) · \(commit))"
    }
}
