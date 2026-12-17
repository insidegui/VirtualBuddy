import Foundation
import MacDebugProtocol

/// Pin the directory selected in Settings. Replacing it with another directory
/// or a link must not silently authorize the replacement.
public struct DebugProjectFolder: Codable, Equatable, Sendable {
    public let url: URL
    private let device: dev_t
    private let inode: ino_t

    public init(_ folder: URL) throws {
        let url = folder.resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard url.isFileURL, url.path != "/", lstat(url.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { throw Self.denied }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
    }

    static var denied: MacDebugError { MacDebugError("Choose a project in an approved folder without symbolic links.") }

    public func contains(_ item: URL) -> Bool {
        guard item.isFileURL, let current = try? Self(url), current == self,
              !item.pathComponents.contains(".."), !item.pathComponents.contains("."),
              !item.path.utf8.contains(0) else { return false }
        // Foundation enumerates /tmp and /var with their /private prefix.
        let item = item.standardizedFileURL
        guard item.path.hasPrefix(url.path + "/") else { return false }
        var path = url.path
        for component in item.pathComponents.dropFirst(url.pathComponents.count) {
            guard component != "..", component != "." else { return false }
            path += "/" + component
            var info = stat()
            if lstat(path, &info) != 0 { return errno == ENOENT }
            guard info.st_mode & S_IFMT != S_IFLNK else { return false }
        }
        return true
    }

    func check(_ item: URL) throws {
        guard contains(item) else { throw Self.denied }
    }

    /// Create only a new personal scheme. Anchor every write to directory
    /// descriptors so a concurrent symlink swap cannot redirect the write.
    func publish(_ data: Data, at output: URL, in container: URL) throws {
        try check(output)
        let name = output.lastPathComponent
        guard !name.contains("/"), name.hasSuffix(".xcscheme") else { throw Self.denied }
        var fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.denied }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode else { throw Self.denied }
        let personal = ["xcuserdata", "\(NSUserName()).xcuserdatad", "xcschemes"]
        let components = Array(container.standardizedFileURL.pathComponents.dropFirst(url.pathComponents.count))
        for (index, part) in (components + personal).enumerated() {
            guard !part.contains("/"), part != "..", part != "." else { throw Self.denied }
            if index >= components.count, mkdirat(fd, part, 0o700) != 0, errno != EEXIST { throw Self.denied }
            let child = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw Self.denied }
            close(fd)
            fd = child
        }
        let scratch = ".\(UUID().uuidString)"
        let file = openat(fd, scratch, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.denied }
        defer { unlinkat(fd, scratch, 0) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard renameatx_np(fd, scratch, fd, name, UInt32(RENAME_EXCL)) == 0 else { throw Self.denied }
    }
}
