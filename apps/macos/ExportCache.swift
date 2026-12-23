import Foundation
import Darwin

/// Only explicitly temporary, verified exports get a marker. A copied marker
/// cannot authorize deleting a different file, even under the same name.
actor ExportCache {
    private let root: URL
    private let marker = "org.plims.temporary-export"

    init(root: URL = URL.cachesDirectory.appending(path: "org.plims.Plims/Exports", directoryHint: .isDirectory)) {
        self.root = root
    }

    func directory() throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return root
    }

    private func identity(_ fd: Int32) -> [UInt8]? {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { return nil }
        let modified = info.st_mtimespec
        return Array("\(info.st_dev):\(info.st_ino):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec)".utf8)
    }

    func mark(_ urls: [URL]) {
        for url in urls where url.path.hasPrefix(root.path + "/") {
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard let stamp = identity(fd) else { continue }
            _ = fsetxattr(fd, marker, stamp, stamp.count, 0, XATTR_CREATE)
        }
    }

    /// Retain unknown, edited, active and referenced files. Never recursively
    /// remove a directory or follow a replaced path through a symlink.
    func clean(protecting urls: Set<URL>) throws -> Int {
        let directory = try directory()
        let protected = Set(urls.map { $0.resolvingSymlinksInPath().path })
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil,
                                                          options: [.skipsPackageDescendants]) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var removed = 0
        for case let url as URL in entries where !url.hasDirectoryPath && !protected.contains(url.path) {
            let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { continue }
            defer { close(parent) }
            let name = url.lastPathComponent
            let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard let stamp = identity(fd) else { continue }
            var stored = [UInt8](repeating: 0, count: stamp.count)
            var current = stat()
            var handle = stat()
            guard fgetxattr(fd, marker, &stored, stamp.count, 0, 0) == stamp.count,
                  stored == stamp, fstat(fd, &handle) == 0,
                  fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == handle.st_dev, current.st_ino == handle.st_ino,
                  identity(fd) == stamp else { continue }
            if unlinkat(parent, name, 0) == 0 { removed += 1 }
        }
        return removed
    }
}
