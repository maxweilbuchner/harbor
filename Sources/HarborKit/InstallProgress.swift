import Foundation

/// How far an installer that shows nothing itself has come, judged by what it has written: the environment's
/// growth since the installer started against the size its pilot states.
public enum InstallProgress {
    /// Never 1 while the installer runs: the stated size is an estimate, and a full bar that still waits looks
    /// stuck.
    public static let most = 0.97

    public static func fraction(start: Int, now: Int, expected: Int) -> Double {
        guard expected > 0 else { return 0 }
        return min(most, max(0, Double(now - start) / Double(expected)))
    }

    /// The bytes the files below `folder` take on disk. Links are not followed (a prefix links to the Mac's
    /// folders). Walks every file: about a second for an installed Office, so not for the main thread.
    public static func bytes(below folder: URL) -> Int {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? 0
        }
        return total
    }
}
