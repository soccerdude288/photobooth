import Foundation

/// Path comparisons that don't depend on whether a file exists yet.
///
/// On a device the container sits under `/var`, a symlink to `/private/var`, and `NSTemporaryDirectory()`
/// says `/private/var/…`. Foundation's `standardizedFileURL` and `resolvingSymlinksInPath()` drop a leading
/// `/private` only when the shorter path exists, so an existing folder and a file not written yet (or already
/// deleted) can disagree about their prefix, and a containment check refuses a file that is inside its root.
/// These helpers take that prefix out on both sides. The simulator's
/// paths start with `/Users`, so it never showed.
enum StoragePath {
    /// `url`'s path components, standardized (and with symlinks resolved when asked), without a leading
    /// `/private` before `var`, `tmp` or `etc`.
    static func components(_ url: URL, resolvingSymlinks: Bool = false) -> [String] {
        var standardized = url.standardizedFileURL
        if resolvingSymlinks { standardized = resolvedThroughExistingAncestor(standardized) }
        var parts = standardized.pathComponents
        if parts.count >= 3, parts[0] == "/", parts[1] == "private", ["var", "tmp", "etc"].contains(parts[2]) {
            parts.remove(at: 1)
        }
        return parts
    }

    /// `resolvingSymlinksInPath()` leaves a path alone when its last component doesn't exist, so a symlinked
    /// folder above a file not written yet went unresolved. Resolve the deepest ancestor that exists, then put
    /// the rest back.
    private static func resolvedThroughExistingAncestor(_ url: URL) -> URL {
        var ancestor = url
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            ancestor = parent
        }
        return suffix.reduce(ancestor.resolvingSymlinksInPath().standardizedFileURL) { $0.appendingPathComponent($1) }
    }

    /// Whether `url` is `root` itself or inside it.
    static func isWithin(_ url: URL, _ root: URL, resolvingSymlinks: Bool = false) -> Bool {
        components(url, resolvingSymlinks: resolvingSymlinks).starts(with: components(root, resolvingSymlinks: resolvingSymlinks))
    }

    /// `url` relative to `root` ("Events/…/x.jpg"), or nil when it isn't strictly inside it.
    static func relative(_ url: URL, to root: URL, resolvingSymlinks: Bool = false) -> String? {
        let base = components(root, resolvingSymlinks: resolvingSymlinks)
        let path = components(url, resolvingSymlinks: resolvingSymlinks)
        guard path.starts(with: base), path.count > base.count else { return nil }
        return path.dropFirst(base.count).joined(separator: "/")
    }

    /// A key that names the same file whatever its prefix, for caches keyed by path.
    static func key(_ url: URL) -> String {
        let parts = components(url)
        return parts.first == "/" ? "/" + parts.dropFirst().joined(separator: "/") : parts.joined(separator: "/")
    }
}
