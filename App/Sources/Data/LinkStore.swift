import Foundation
import Observation
import OmsProtocol
import Security

/// The Keychain could not store a link.
struct LinkStoreError: Error {
    let status: OSStatus
}

/**
 * Saved hosts (port of LinkStore.kt). Metadata is persisted as JSON in Application Support
 * (excluded from backups); raw links are stored in the Keychain as generic passwords that never
 * leave this device (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), replacing Android's
 * Keystore + LinkCipher. Raw links are never logged.
 */
@MainActor
@Observable
final class LinkStore {
    private(set) var hosts: [SavedHost]

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let keychain: LinkKeychain

    init(fileURL: URL? = LinkStore.defaultFileURL(), keychain: LinkKeychain = LinkKeychain(service: "dev.oms.remote.links")) {
        let loaded = LinkStore.load(from: fileURL)
        self.fileURL = fileURL
        self.keychain = keychain
        self.hosts = loaded
        purgeOrphanSecrets()
    }

    func host(id: String) -> SavedHost? { hosts.first { $0.id == id } }

    /**
     * Saves `link`. A host with the same room keeps its id (and its name unless `name` is set) but
     * takes the new link. A blank `name` defaults to the relay host. The entry moves to the top.
     * - Throws: `LinkStoreError` when the Keychain refuses the link.
     */
    @discardableResult
    func upsert(_ link: CollabLink, name: String) throws -> SavedHost {
        let existing = hosts.first { $0.roomId == link.roomId }
        let id = existing?.id ?? UUID().uuidString
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = SavedHost(
            id: id,
            name: trimmed.isEmpty ? (existing?.name ?? link.relayHost) : trimmed,
            relayHost: link.relayHost,
            roomId: link.roomId,
            canWrite: link.canWrite,
            lastConnectedMs: existing?.lastConnectedMs,
            lastTitle: existing?.lastTitle
        )
        try keychain.save(link.raw, account: id)
        commit([host] + hosts.filter { $0.id != id })
        return host
    }

    func rename(_ id: String, to name: String) {
        update(id) { host in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            host.name = trimmed.isEmpty ? host.relayHost : trimmed
        }
    }

    func markConnected(_ id: String, atMs: Int64) {
        update(id) { $0.lastConnectedMs = atMs }
    }

    /// Remembers the session title; writes only when it changed.
    func setTitle(_ id: String, title: String) {
        guard let host = host(id: id), host.lastTitle != title else { return }
        update(id) { $0.lastTitle = title }
    }

    func delete(_ id: String) {
        keychain.delete(account: id)
        commit(hosts.filter { $0.id != id })
    }

    /// The raw link of `host`, or nil when the Keychain no longer has it (e.g. restored on another device).
    func rawLink(for host: SavedHost) -> String? {
        keychain.read(account: host.id)
    }

    // MARK: Internals

    private func update(_ id: String, _ change: (inout SavedHost) -> Void) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        var next = hosts
        change(&next[index])
        commit(next)
    }

    private func commit(_ next: [SavedHost]) {
        hosts = next
        guard let fileURL else { return }
        do {
            let data = try JSONEncoder().encode(next)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // The links can't follow a backup to another device, so their metadata shouldn't either.
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            print("LinkStore: saving hosts failed (\(type(of: error)))")
        }
    }

    /// Keychain items outlive the app (and a corrupt hosts file); drop links no host refers to.
    private func purgeOrphanSecrets() {
        let ids = Set(hosts.map(\.id))
        for account in keychain.accounts() where !ids.contains(account) {
            keychain.delete(account: account)
        }
    }

    nonisolated static func defaultFileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base.appendingPathComponent("hosts.json", isDirectory: false)
    }

    private nonisolated static func load(from url: URL?) -> [SavedHost] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([SavedHost].self, from: data)
        } catch {
            print("LinkStore: saved hosts are unreadable; starting empty (\(type(of: error)))")
            return []
        }
    }
}

/// Raw collab links in the Keychain: one generic password per host id.
struct LinkKeychain: Sendable {
    let service: String

    private func baseQuery(account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    func save(_ secret: String, account: String) throws {
        let data = Data(secret.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account: account)
            add.merge(attributes) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LinkStoreError(status: status) }
    }

    func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    func accounts() -> [String] {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}
