import Foundation

/// Finds the `claude` executable. GUI apps do not inherit the shell PATH, so we check known install locations.
public enum ClaudeLocator {
    public static func candidates(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            home.appendingPathComponent(".local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            home.appendingPathComponent(".npm-global/bin/claude"),
        ]
    }

    /// Returns the override if it is an executable file, otherwise the first executable candidate.
    public static func locate(override: String? = nil,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let fm = FileManager.default
        if let override, !override.isEmpty {
            let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            return fm.isExecutableFile(atPath: url.path) ? url : nil
        }
        return candidates(home: home).first { fm.isExecutableFile(atPath: $0.path) }
    }
}
