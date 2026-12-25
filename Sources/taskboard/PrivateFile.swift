import Foundation

/// Sign-in tokens live in files only this user can read, not in the Keychain. macOS
/// ties Keychain access to a build's signature, and every update of an app without a
/// paid Apple certificate has a new one, so it would ask for approval after each update.
struct PrivateFile: Sendable {
    let url: URL

    init(url: URL) { self.url = url }

    init(_ name: String) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        url = support.appendingPathComponent("taskboard", isDirectory: true).appendingPathComponent(name)
    }

    func load() -> Data? { try? Data(contentsOf: url) }

    func load<Value: Decodable>(_ type: Value.Type) -> Value? {
        load().flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// Replaces the file in one step, and it is never readable by others on the way.
    func save(_ data: Data) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let draft = url.appendingPathExtension(UUID().uuidString)
        guard files.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(draft.path, url.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? files.removeItem(at: draft)
            throw error
        }
    }

    func save(_ value: some Encodable) throws { try save(JSONEncoder().encode(value)) }

    func clear() { try? FileManager.default.removeItem(at: url) }
}
