import Foundation

public struct ExportedFile: Equatable, Sendable {
    public let filename: String
    public let data: Data
    public let contentTypeIdentifier: String

    public init(filename: String, data: Data, contentTypeIdentifier: String) {
        self.filename = filename
        self.data = data
        self.contentTypeIdentifier = contentTypeIdentifier
    }

    /// Writes `data` to `<baseDirectory>/taps-export/<uuid>/<filename>` so the
    /// sanitized filename is preserved for share sheets without collisions.
    public func writeToTemporaryURL(baseDirectory: URL? = nil) throws -> URL {
        let base = baseDirectory ?? FileManager.default.temporaryDirectory
        let directory = base
            .appendingPathComponent("taps-export", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }
}
