import Foundation

enum LogFile {
    /// Empties a log in place. The file must keep its inode: a running job holds it open,
    /// so replacing the file would leave the job writing to a deleted one.
    static func truncate(atPath path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
    }
}
