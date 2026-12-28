import Darwin

/// Looks for ASCII markers in a path. A scan asks these questions for every file, and
/// comparing bytes is much faster than comparing characters.
enum PathMatcher {
    /// Both sides must already be in lower case when the case does not matter.
    static func contains(_ path: String, anyOf markers: [StaticString]) -> Bool {
        var path = path
        return path.withUTF8 { bytes in
            guard let base = bytes.baseAddress else { return false }
            return markers.contains { memmem(base, bytes.count, $0.utf8Start, $0.utf8CodeUnitCount) != nil }
        }
    }
}
