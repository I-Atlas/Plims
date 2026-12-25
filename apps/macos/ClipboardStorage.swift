import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ClipboardPayload: Sendable {
    case image(Data, String)
    case file(URL)
}

struct ClipboardInput: Sendable {
    let directory: URL
    fileprivate let lease: FileHandle
    fileprivate let storage: ClipboardStorage
    fileprivate(set) var urls: [URL] = []

    func remove() async { await storage.remove(self) }
}

/// Serialize the extra ImageIO work for copied TIFF rasters and WebP paste
/// compatibility. The original PNG, JPEG and WebP bytes go straight to Plims.
actor ClipboardStorage {
    static let shared = ClipboardStorage()
    private static let inputLimit = 32 * 1024 * 1024
    private static let extensions = [UTType.png.identifier: "png", UTType.jpeg.identifier: "jpg",
                                     UTType.webP.identifier: "webp"]
    private static let ownership = "org.plims.clipboard"
    private let root: URL?

    init(baseDirectory: URL = FileManager.default.temporaryDirectory) {
        // Darwin's temporaryDirectory usually starts with the /var symlink.
        guard baseDirectory.isFileURL, let path = realpath(baseDirectory.path, nil) else {
            root = nil
            return
        }
        defer { free(path) }
        root = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("org.plims.Plims.Clipboard", isDirectory: true)
    }

    private func localData(_ url: URL, maxBytes: Int) throws -> Data {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.path.hasPrefix("/"), !url.path.contains("\0"),
              ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased())
        else { throw ClipboardError.noImage }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw ClipboardError.noImage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var file = stat()
        var volume = statfs()
        guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_flags & UInt32(SF_DATALESS) == 0,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0
        else { throw ClipboardError.noImage }
        guard file.st_size <= maxBytes else { throw ClipboardError.tooLarge }
        guard file.st_size > 0, let data = try? handle.read(upToCount: Int(file.st_size) + 1), data.count == file.st_size
        else { throw ClipboardError.noImage }
        return data
    }

    private func inspect(_ data: Data, copiedTIFF: Bool = false) throws -> (CGImageSource, String) {
        // Only give ImageIO supported signatures. Do not invoke arbitrary
        // image importers on a pasted URL, document or executable.
        let header = data.prefix(12)
        guard header.starts(with: [0x89, 0x50, 0x4e, 0x47]) || header.starts(with: [0xff, 0xd8, 0xff]) ||
            (header.starts(with: "RIFF".utf8) && header.suffix(4).elementsEqual("WEBP".utf8)) ||
            (copiedTIFF && (header.starts(with: [73, 73, 42, 0]) || header.starts(with: [77, 77, 0, 42]))),
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let type = CGImageSourceGetType(source) as String?,
            Self.extensions[type] != nil || (copiedTIFF && type == UTType.tiff.identifier),
            CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { throw ClipboardError.noImage }
        guard width <= 24_000_000 / height, width <= 524_288 else { throw ClipboardError.tooLarge }
        return (source, type)
    }

    private func png(_ source: CGImageSource) throws -> Data {
        // Accept a single, upright 8-bit RGB(A) raster only. Leave other
        // representations untouched rather than losing pages, depth or rotation.
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              (properties[kCGImagePropertyDepth] as? Int ?? 8) == 8,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.bitsPerComponent == 8, image.colorSpace?.model == .rgb,
              let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ClipboardError.noImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ClipboardError.noImage }
        return data as Data
    }

    func add(_ payload: ClipboardPayload, to input: ClipboardInput) throws -> ClipboardInput {
        var data: Data
        var declared: String?
        switch payload {
        case .file(let url): data = try localData(url, maxBytes: Self.inputLimit)
        case .image(let bytes, let type): data = bytes; declared = type
        }
        let tiff = declared == UTType.tiff.identifier
        guard data.count <= Self.inputLimit * (tiff ? 3 : 1) else { throw ClipboardError.tooLarge }
        let (source, type) = try inspect(data, copiedTIFF: tiff)
        guard declared == nil || declared == type else { throw ClipboardError.noImage }
        if tiff { data = try png(source) }
        guard data.count <= Self.inputLimit else { throw ClipboardError.tooLarge }
        guard let ext = tiff ? "png" : Self.extensions[type] else { throw ClipboardError.noImage }
        let name = "Clipboard \(input.urls.count + 1).\(ext)"
        let dir = input.lease.fileDescriptor
        let fd = openat(dir, name, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ClipboardError.storage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard mark(fd), (try? handle.write(contentsOf: data)) != nil else {
            unlinkat(dir, name, 0)
            throw ClipboardError.storage
        }
        var updated = input
        updated.urls.append(input.directory.appendingPathComponent(name))
        return updated
    }

    func output(_ url: URL) throws -> (data: Data, type: String, png: Data?) {
        let data = try localData(url, maxBytes: 64 * 1024 * 1024)
        let (source, type) = try inspect(data)
        let fallback = type == UTType.webP.identifier ? try png(source) : nil
        return (data, type, fallback)
    }

    // Private leases survive until all consumers release a copy. Identity
    // markers and a nonblocking lock separate abandoned stages from live jobs.
    private func mark(_ fd: Int32, verifying: Bool = false) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { return false }
        let stamp = Array("\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_nsec)".utf8)
        if verifying {
            var stored = [UInt8](repeating: 0, count: stamp.count)
            return fgetxattr(fd, Self.ownership, &stored, stamp.count, 0, 0) == stamp.count && stored == stamp
        }
        return fsetxattr(fd, Self.ownership, stamp, stamp.count, 0, XATTR_CREATE) == 0
    }

    private func privateDirectory(_ url: URL) -> FileHandle? {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func create() throws -> ClipboardInput {
        guard let root, mkdir(root.path, 0o700) == 0 || errno == EEXIST,
              let parent = privateDirectory(root) else { throw ClipboardError.storage }
        let name = UUID().uuidString
        let directory = root.appendingPathComponent(name, isDirectory: true)
        guard mkdirat(parent.fileDescriptor, name, 0o700) == 0, let lease = privateDirectory(directory),
              flock(lease.fileDescriptor, LOCK_EX | LOCK_NB) == 0, mark(lease.fileDescriptor)
        else { throw ClipboardError.storage }
        return ClipboardInput(directory: directory, lease: lease, storage: self)
    }

    func recover() {
        guard let root, privateDirectory(root) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where UUID(uuidString: name) != nil {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            guard let lease = privateDirectory(directory), flock(lease.fileDescriptor, LOCK_EX | LOCK_NB) == 0
            else { continue }
            remove(ClipboardInput(directory: directory, lease: lease, storage: self))
        }
    }

    func remove(_ input: ClipboardInput) {
        let dir = input.lease.fileDescriptor
        guard mark(dir, verifying: true) else { return }
        // Never descend into subdirectories or remove an unfamiliar file.
        // Automatic jobs use the engine's default sibling names in this lease.
        for index in 1...8 {
            for ext in Self.extensions.values {
                for suffix in ["", ".plims"] {
                    let name = "Clipboard \(index)\(suffix).\(ext)"
                    let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
                    guard fd >= 0 else { continue }
                    defer { close(fd) }
                    var file = stat()
                    var current = stat()
                    var marker: UInt8 = 0
                    guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
                          file.st_nlink == 1, file.st_uid == geteuid(),
                          suffix.isEmpty ? mark(fd, verifying: true) :
                            (fgetxattr(fd, "org.plims.generated", &marker, 1, 0, 0) == 1 && marker == UInt8(ascii: "1")),
                          fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                          current.st_ino == file.st_ino, current.st_dev == file.st_dev else { continue }
                    unlinkat(dir, name, 0)
                }
            }
        }
        var original = stat()
        var current = stat()
        if fstat(dir, &original) == 0, lstat(input.directory.path, &current) == 0,
           original.st_dev == current.st_dev, original.st_ino == current.st_ino {
            rmdir(input.directory.path)
        }
    }
}
