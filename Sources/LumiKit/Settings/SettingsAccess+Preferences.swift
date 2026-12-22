import Foundation
import Dispatch

/// The screen's view of the settings: reads come from `settings.yaml`
/// (through `SettingsStore`), writes go through `PreferencesStore` (the
/// dual write to `apple.yaml` that older builds still read) and refresh the
/// live `LumiPreferences` so every editor and view follows at once.
@MainActor
public final class PreferencesSettingsAccess: SettingsAccess {
    private let prefs: LumiPreferences
    private let store: PreferencesStore

    public init(prefs: LumiPreferences, store: PreferencesStore = .shared) {
        self.prefs = prefs
        self.store = store
    }

    public func value(_ id: String) -> SettingValue { store.settings.value(id) }

    public func isChanged(_ row: SettingRow) -> Bool {
        // A theme chosen on purpose counts even when it is the default.
        if SettingsScreenModel.resetRemoves.contains(row.id) { return store.settings.isSet(row.id) }
        return value(row.id) != row.defaultValue
    }

    @discardableResult
    public func set(_ id: String, _ value: SettingValue) -> Bool {
        if value == .null {
            guard SettingsScreenModel.resetRemoves.contains(id) else { return false }
            store.settings.unset(id)
            prefs.reloadFromStore()
            return true
        }
        guard let row = SettingsRegistry.shared.byID[id], row.hasScope("device"), row.isValid(value) else { return false }
        // The `.vimrc` text lives in its own file and editor.
        guard id != "editor.vimrc" else { return false }
        if let key = row.legacy["apple"] {
            store.set(key, AppleSettingsBridge.appleString(value, row: row))
        } else if !store.settings.set(id, value) {
            return false
        }
        prefs.reloadFromStore()
        return true
    }
}

/// Watches `settings.yaml` (the TUI writes it) and calls back on the main
/// actor, debounced, after any change by another process or by us.
/// Atomic renames replace the inode, so the parent directory is watched.
public final class SettingsFileWatcher: @unchecked Sendable {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.vinizap.lumi.settings-watch")
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var lastStamp: Date?
    private let onChange: @MainActor @Sendable () -> Void

    public init(fileURL: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.fileURL = fileURL
        self.onChange = onChange
    }

    public func start() {
        queue.async { [self] in
            guard source == nil else { return }
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { return }
            lastStamp = stamp()
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: queue)
            s.setEventHandler { [weak self] in self?.schedule() }
            s.setCancelHandler { close(fd) }
            source = s
            s.resume()
        }
    }

    public func stop() {
        queue.async { [self] in
            pending?.cancel()
            source?.cancel()
            source = nil
        }
    }

    deinit { source?.cancel() }

    private func stamp() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Other files in the directory change too (the lock file, temp
            // files): only a new modification time of settings.yaml counts.
            let now = self.stamp()
            guard now != self.lastStamp else { return }
            self.lastStamp = now
            let cb = self.onChange
            Task { @MainActor in cb() }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
