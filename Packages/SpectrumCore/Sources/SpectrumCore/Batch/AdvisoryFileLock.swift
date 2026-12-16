import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An exclusive advisory lock on a small sidecar file (`flock`), held while a
/// block runs, so processes that share a file (the app and `spectrumkit`, or two
/// `spectrumkit` runs) change it one at a time. Advisory: it only orders writers
/// that also take it. The lock file is left in place; it holds nothing, and
/// removing it while another writer waits would let a third lock a new file.
/// The lock is per open file, so two threads of one process exclude each other too.
struct AdvisoryFileLock {
    let url: URL

    struct Failure: LocalizedError {
        let path: String
        let code: Int32

        var errorDescription: String? {
            "The lock file \(path) could not be used (\(String(cString: strerror(code))))."
        }
    }

    /// Runs `body` while holding the lock, waiting for any other holder to finish.
    func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Failure(path: url.path, code: errno) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Failure(path: url.path, code: errno) }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
