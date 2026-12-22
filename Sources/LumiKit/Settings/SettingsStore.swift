import Foundation

/// The device-scope settings store, keyed by registry ids and backed by
/// `~/.config/lumi/settings.yaml` (SPEC-SETTINGS §6), the file the TUI
/// writes with the same bytes.
///
/// Writes are read-modify-write under `flock` on `settings.yaml.lock`
/// (so the TUI's changes are never overwritten), atomic (temp file in the
/// same directory, `fsync`, `rename`) and mode 0600. A file that does not
/// parse is left untouched: values fall back to the defaults and
/// `warning` says why (shown in About, S2).
public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore(fileURL: ConfigPaths.settings)

    public let fileURL: URL
    public let registry: SettingsRegistry
    private let mutex = NSLock()
    private var file = SettingsFile()
    private var unreadable = false
    private var _warning: String?

    public init(fileURL: URL, registry: SettingsRegistry = .shared) {
        self.fileURL = fileURL
        self.registry = registry
        reload()
    }

    /// Why the file could not be read, if it could not.
    public var warning: String? { mutex.withLock { _warning } }

    public var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    public var modificationDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    /// The stored content (unset ids absent).
    public var snapshot: SettingsFile { mutex.withLock { file } }

    /// The device value of `id`, else the registry default (`.null` for an
    /// id the registry does not know).
    public func value(_ id: String) -> SettingValue {
        mutex.withLock { file.settings[id] } ?? registry.byID[id]?.defaultValue ?? .null
    }

    /// True when the id has an explicit device value.
    public func isSet(_ id: String) -> Bool { mutex.withLock { file.settings[id] != nil } }

    public func reload() {
        mutex.withLock {
            let r = Self.read(fileURL, registry)
            file = r.file
            unreadable = r.unreadable
            _warning = r.warning
        }
    }

    /// Rejects (returns false) an unknown id or a value outside the row's
    /// type, enum or range (§3.4).
    @discardableResult
    public func set(_ id: String, _ value: SettingValue) -> Bool {
        guard let row = registry.byID[id], row.hasScope("device"), row.isValid(value) else { return false }
        return (try? update { $0.settings[id] = value }) != nil
    }

    @discardableResult
    public func unset(_ id: String) -> Bool {
        (try? update { $0.settings[id] = nil }) != nil
    }

    /// Read-modify-write of the whole file under the cross-process lock.
    /// Throws (and writes nothing) when the file on disk is unreadable.
    public func update(createIfEmpty: Bool = false, _ mutate: (inout SettingsFile) -> Void) throws {
        try mutex.withLock {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let lockFD = open(fileURL.path + ".lock", O_CREAT | O_RDWR, 0o600)
            if lockFD >= 0 { flock(lockFD, LOCK_EX) }
            defer { if lockFD >= 0 { flock(lockFD, LOCK_UN); close(lockFD) } }

            let disk = Self.read(fileURL, registry)
            if disk.unreadable {
                file = disk.file
                unreadable = true
                _warning = disk.warning
                throw SettingsFileError.unreadable(disk.warning ?? "")
            }
            var next = disk.file
            mutate(&next)
            let existedBefore = FileManager.default.fileExists(atPath: fileURL.path)
            let empty = next.settings.isEmpty && next.unknown.isEmpty && next.legacy.isEmpty
            // The store holds what the file holds: a write that fails must
            // not look saved, nor stop the next try.
            file = disk.file
            unreadable = false
            _warning = nil
            if empty && !existedBefore && !createIfEmpty { file = next; return }
            let text = try SettingsFileCodec.serialize(next, registry: registry)
            if existedBefore, let cur = try? String(contentsOf: fileURL, encoding: .utf8), cur.utf8.elementsEqual(text.utf8) { file = next; return }
            try Self.writeAtomically(text, to: fileURL)
            file = next
        }
    }

    static func read(_ url: URL, _ reg: SettingsRegistry) -> (file: SettingsFile, unreadable: Bool, warning: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (SettingsFile(), false, nil) }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            return (SettingsFile(), true, "unreadable")
        }
        do { return (try SettingsFileCodec.parse(text, registry: reg), false, nil) }
        catch { return (SettingsFile(), true, "\(error)") }
    }

    static func writeAtomically(_ text: String, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let h = try FileHandle(forWritingTo: tmp)
            try h.write(contentsOf: Data(text.utf8))
            try h.synchronize()
            try h.close()
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}
