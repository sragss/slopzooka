import CryptoKit
import Foundation

/// Local, text-only recovery for a single native Codex composer. The web page
/// never chooses the storage path, host or thread.
nonisolated struct ThreadComposerDraftStore: Sendable {
    struct Draft: Codable, Equatable, Sendable {
        let id: UUID
        let text: String
        let hasImages: Bool
        var attempted = false
    }

    private static let queue = DispatchQueue(label: "SlopZooka.composer-drafts")
    private let threadID: String
    private let directory: URL
    private let file: URL

    @MainActor init?(target: ThreadWindowTarget, directory: URL = URL.applicationSupportDirectory.appending(path: "ComposerDrafts")) {
        guard target.provider == .codex, !target.hostID.isEmpty, !target.threadID.isEmpty else { return nil }
        let key = "\(target.hostID.utf8.count):\(target.hostID)\(target.threadID)"
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        self.threadID = target.threadID
        self.directory = directory
        file = directory.appendingPathComponent(name + ".json")
    }

    @MainActor func receive(_ body: [String: String], replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard body["threadId"] == threadID else {
            replyHandler(nil, "Invalid composer target.")
            return
        }
        if let text = body["text"] {
            guard let id = UUID(uuidString: body["id"] ?? ""), text.utf16.count <= 16_000 else {
                replyHandler(nil, "Invalid composer draft.")
                return
            }
            save(.init(id: id, text: text, hasImages: body["hasImages"] == "true")) { saved in
                Task { @MainActor in
                    if saved { replyHandler("{}", nil) }
                    else { replyHandler(nil, "Couldn’t save the draft on this device.") }
                }
            }
        } else {
            do {
                let data = try JSONEncoder().encode(load())
                replyHandler(String(decoding: data, as: UTF8.self), nil)
            } catch { replyHandler(nil, "Couldn’t recover the draft on this device.") }
        }
    }

    // Enqueue directly from the bridge, before jumping to any async tasks.
    // A new viewer's read drains edits from its predecessor in arrival order.
    private func save(_ draft: Draft, completion: @escaping @Sendable (Bool) -> Void) {
        Self.queue.async {
            do {
                try write(draft.text.isEmpty ? nil : draft)
                completion(true)
            } catch { completion(false) }
        }
    }

    func load() throws -> Draft? { try Self.queue.sync { try read() } }

    /// A later edit, even with identical text, belongs to a different send.
    func sending(_ id: UUID, confirmed: Bool) throws {
        try Self.queue.sync {
            guard var draft = try read(), draft.id == id else { return }
            draft.attempted = true
            try write(confirmed ? nil : draft)
        }
    }

    private func read() throws -> Draft? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Draft.self, from: Data(contentsOf: file))
    }

    private func write(_ draft: Draft?) throws {
        let manager = FileManager.default
        guard let draft else {
            if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
            return
        }
        if !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        #if os(visionOS)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #endif
        try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    }
}
