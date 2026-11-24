import Foundation

// One immutable index per folder refresh, shared by every gallery presentation.
struct ImportedPhotoIndex {
    private struct Sizes {
        var known = Set<Int64>()
        var unavailable = false
    }
    private var files: [String: Sizes] = [:]

    mutating func insert(filename: String, size: Int64?) {
        if let size, size >= 0 { files[filename, default: Sizes()].known.insert(size) }
        else { files[filename, default: Sizes()].unavailable = true }
    }
    func contains(_ photo: CameraPhoto) -> Bool {
        guard let sizes = files[photo.file] else { return false }
        guard let size = photo.size, size >= 0 else { return true }
        return sizes.unavailable || sizes.known.contains(size)
    }
    static func scan(folder: URL?, cancellation: Progress) -> Self {
        var index = Self()
        guard let folder, !cancellation.isCancelled else { return index }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                options: [], errorHandler: { _, _ in !cancellation.isCancelled }) else { return index }
        for case let file as URL in entries {
            if cancellation.isCancelled { break }
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            index.insert(filename: file.lastPathComponent, size: values.fileSize.map(Int64.init))
        }
        return index
    }
}
