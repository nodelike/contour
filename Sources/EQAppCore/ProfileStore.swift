import Combine
import Darwin
import Foundation

/// On-disk layout of `profiles.json`.
private struct ProfileDocument: Codable {
    static let currentVersion = 1

    var version: Int
    var profiles: [EQProfile]
    var deviceBindings: [String: String]
    var deviceNameBindings: [String: String]

    init(
        version: Int = currentVersion,
        profiles: [EQProfile] = [],
        deviceBindings: [String: String] = [:],
        deviceNameBindings: [String: String] = [:]
    ) {
        self.version = version
        self.profiles = profiles
        self.deviceBindings = deviceBindings
        self.deviceNameBindings = deviceNameBindings
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        profiles = try container.decodeIfPresent([EQProfile].self, forKey: .profiles) ?? []
        deviceBindings = try container.decodeIfPresent([String: String].self, forKey: .deviceBindings) ?? [:]
        deviceNameBindings = try container.decodeIfPresent([String: String].self, forKey: .deviceNameBindings) ?? [:]
    }
}

/// Thread-safe immutable snapshot used for both UI lookups and synchronous C device-switch resolution.
public struct ProfileResolverSnapshot: Equatable, Sendable {
    public let profilesByID: [String: EQProfile]
    public let deviceBindings: [String: String]
    public let deviceNameBindings: [String: String]
    public let flatProfile: EQProfile

    public init(
        profiles: [EQProfile] = EQProfile.builtIns,
        deviceBindings: [String: String] = [:],
        deviceNameBindings: [String: String] = [:]
    ) {
        self.profilesByID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        self.deviceBindings = deviceBindings
        self.deviceNameBindings = deviceNameBindings
        self.flatProfile = self.profilesByID[EQProfile.flatID] ?? .flat
    }

    /// Resolves the active profile for a device:
    /// 1. Exact CoreAudio `DeviceUID` binding (`deviceBindings`)
    /// 2. Case-insensitive exact device name match (`deviceNameBindings`)
    /// 3. Longest case-insensitive substring match (`deviceNameBindings`)
    /// 4. Neutral **Flat** preset
    public func profileForDevice(uid: String, name: String = "") -> EQProfile {
        if !uid.isEmpty,
           let boundID = deviceBindings[uid],
           let bound = profilesByID[boundID] {
            return bound
        }

        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            let exactMatch = deviceNameBindings
                .compactMap { key, profileID -> (key: String, profile: EQProfile)? in
                    guard key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle,
                          let profile = profilesByID[profileID]
                    else { return nil }
                    return (key, profile)
                }
                .sorted { $0.key < $1.key }
                .first
            if let exactMatch {
                return exactMatch.profile
            }

            let bestMatch = deviceNameBindings
                .compactMap { pattern, profileID -> (pattern: String, profile: EQProfile)? in
                    let normalized = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !normalized.isEmpty,
                          needle.contains(normalized),
                          let profile = profilesByID[profileID]
                    else { return nil }
                    return (normalized, profile)
                }
                .sorted { lhs, rhs in
                    if lhs.pattern.count != rhs.pattern.count { return lhs.pattern.count > rhs.pattern.count }
                    return lhs.pattern < rhs.pattern
                }
                .first

            if let bestMatch {
                return bestMatch.profile
            }
        }

        return flatProfile
    }
}

/// Watches the config directory (catching atomic write-renames & file creation), any external
/// symlink target directory, and the file itself (catching in-place edits), delivering events on a
/// serial utility queue with zero leaked file descriptors.
private final class ConfigFileWatcher: @unchecked Sendable {
    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.nodelike.contoureq.config-watcher", qos: .utility)
    private let onEvent: @Sendable () -> Void

    private var directorySource: (any DispatchSourceFileSystemObject)?
    private var targetDirectorySource: (any DispatchSourceFileSystemObject)?
    private var watchedTargetDirectoryPath: String?
    private var fileSource: (any DispatchSourceFileSystemObject)?
    private var watchedFileID: FileIdentity?

    init(fileURL: URL, onEvent: @escaping @Sendable () -> Void) {
        self.fileURL = fileURL
        self.onEvent = onEvent
        queue.sync {
            let dirURL = self.fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            self.attachDirectorySource()
            self.syncFileWatchers()
        }
    }

    deinit {
        directorySource?.cancel()
        targetDirectorySource?.cancel()
        fileSource?.cancel()
    }

    private func attachDirectorySource(allowRetry: Bool = false) {
        directorySource?.cancel()
        directorySource = nil

        let dirPath = fileURL.deletingLastPathComponent().path(percentEncoded: false)
        let dirFD = open(dirPath, O_EVTONLY)
        guard dirFD >= 0 else {
            if allowRetry {
                queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                    guard let self, self.directorySource == nil else { return }
                    self.attachDirectorySource(allowRetry: false)
                    self.syncFileWatchers()
                    self.onEvent()
                }
            }
            return
        }

        let dirSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write, .rename, .delete, .link],
            queue: queue
        )
        dirSource.setEventHandler { [weak self, weak dirSource] in
            guard let self else { return }
            let flags = dirSource?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.attachDirectorySource(allowRetry: true)
            }
            self.syncFileWatchers()
            self.onEvent()
        }
        dirSource.setCancelHandler {
            close(dirFD)
        }
        dirSource.resume()
        directorySource = dirSource
    }

    private func syncFileWatchers() {
        syncTargetDirectorySource()

        let filePath = fileURL.path(percentEncoded: false)
        guard let currentID = Self.fileIdentity(atPath: filePath) else {
            fileSource?.cancel()
            fileSource = nil
            watchedFileID = nil
            return
        }
        if fileSource != nil, watchedFileID == currentID {
            return
        }

        fileSource?.cancel()
        fileSource = nil
        watchedFileID = nil

        let fd = open(filePath, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let flags = source?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.watchedFileID = nil
                self.syncFileWatchers()
            }
            self.onEvent()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        fileSource = source
        watchedFileID = Self.fileIdentity(forDescriptor: fd) ?? currentID
    }

    /// If `profiles.json` is a symlink pointing into another directory (e.g. a dotfiles repo),
    /// watch that target directory too so atomic renames on the target fire hot-reload.
    private func syncTargetDirectorySource() {
        let externalDirPath = resolvedExternalTargetDirectoryPath()
        guard externalDirPath != watchedTargetDirectoryPath else { return }

        targetDirectorySource?.cancel()
        targetDirectorySource = nil
        watchedTargetDirectoryPath = nil

        guard let externalDirPath else { return }
        let fd = open(externalDirPath, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .link],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let flags = source?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.watchedTargetDirectoryPath = nil
            }
            self.syncFileWatchers()
            self.onEvent()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        targetDirectorySource = source
        watchedTargetDirectoryPath = externalDirPath
    }

    private func resolvedExternalTargetDirectoryPath() -> String? {
        let filePath = fileURL.path(percentEncoded: false)
        guard let linkDestination = try? FileManager.default.destinationOfSymbolicLink(atPath: filePath) else {
            return nil
        }
        let parentDir = fileURL.deletingLastPathComponent()
        let destinationURL: URL = linkDestination.hasPrefix("/")
            ? URL(filePath: linkDestination, directoryHint: .notDirectory)
            : parentDir.appending(path: linkDestination, directoryHint: .notDirectory)
        let targetDirPath = destinationURL.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .standardizedFileURL
            .path(percentEncoded: false)
        let configDirPath = parentDir.resolvingSymlinksInPath()
            .standardizedFileURL
            .path(percentEncoded: false)
        return targetDirPath == configDirPath ? nil : targetDirPath
    }

    private static func fileIdentity(atPath path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private static func fileIdentity(forDescriptor fd: Int32) -> FileIdentity? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }
}

/// Owns every EQ profile and per-output-device binding, persisting them atomically as JSON at
/// `~/.config/contoureq/profiles.json` (honoring `XDG_CONFIG_HOME`) with live hot-reload.
///
/// Automatically migrates legacy `~/.config/contour/profiles.json` on first launch when no
/// ContourEQ config exists yet.
/// Bindings resolve by exact CoreAudio `DeviceUID` (`deviceBindings`) first, then case-insensitive
/// device name / substring (`deviceNameBindings`), defaulting unseen outputs to **Flat**.
/// Structural edits persist immediately; continuous fader drags are debounced. Call `flush()` before exit.
@MainActor
public final class ProfileStore: ObservableObject {
    @Published public private(set) var profiles: [EQProfile]
    @Published public private(set) var deviceBindings: [String: String]
    @Published public private(set) var deviceNameBindings: [String: String]
    /// Latest load or save error, if any.
    @Published public private(set) var persistenceError: String?

    /// Fires whenever valid external edits to `profiles.json` are hot-reloaded from disk.
    public let externalReloadPublisher = PassthroughSubject<Void, Never>()

    public let fileURL: URL

    private let saveDelay: Duration
    private let reloadDebounce: Duration
    private var pendingSave: Task<Void, Never>?
    private var pendingReload: Task<Void, Never>?
    private var hasUnsavedChanges = false
    /// Prevents overwriting an existing file that couldn't be read or backed up on startup.
    private var isWritingBlocked = false
    /// Tracks the last JSON bytes written or loaded so ContourEQ's own saves never trigger reload loops.
    private var lastSyncedData: Data?
    private var watcher: ConfigFileWatcher?

    public nonisolated static var defaultFileURL: URL {
        defaultFileURL()
    }

    public nonisolated static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        configBaseURL(environment: environment, homeDirectory: homeDirectory)
            .appending(path: "contoureq", directoryHint: .isDirectory)
            .appending(path: "profiles.json", directoryHint: .notDirectory)
    }

    public nonisolated static func legacyFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        configBaseURL(environment: environment, homeDirectory: homeDirectory)
            .appending(path: "contour", directoryHint: .isDirectory)
            .appending(path: "profiles.json", directoryHint: .notDirectory)
    }

    private nonisolated static func configBaseURL(
        environment: [String: String],
        homeDirectory: URL
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !xdg.isEmpty {
            return URL(filePath: xdg, directoryHint: .isDirectory)
        }
        return homeDirectory.appending(path: ".config", directoryHint: .isDirectory)
    }

    public init(
        fileURL: URL = ProfileStore.defaultFileURL,
        legacyFileURL: URL? = nil,
        saveDelay: Duration = .milliseconds(400),
        reloadDebounce: Duration = .milliseconds(100),
        watchForChanges: Bool = true
    ) {
        self.fileURL = fileURL
        self.saveDelay = saveDelay
        self.reloadDebounce = reloadDebounce
        profiles = EQProfile.builtIns
        deviceBindings = [:]
        deviceNameBindings = [:]

        let effectiveLegacyURL: URL? = if let legacyFileURL {
            legacyFileURL
        } else if fileURL.standardizedFileURL == Self.defaultFileURL.standardizedFileURL {
            Self.legacyFileURL()
        } else {
            nil
        }
        migrateLegacyFileIfNeeded(from: effectiveLegacyURL)
        loadInitial()

        if watchForChanges {
            startWatching()
        }
    }

    // MARK: - Lookup & snapshots

    public func resolverSnapshot() -> ProfileResolverSnapshot {
        ProfileResolverSnapshot(
            profiles: profiles,
            deviceBindings: deviceBindings,
            deviceNameBindings: deviceNameBindings
        )
    }

    public func profile(id: String) -> EQProfile? {
        profiles.first { $0.id == id }
    }

    public var builtInProfiles: [EQProfile] {
        profiles.filter(\.isBuiltIn)
    }

    public var customProfiles: [EQProfile] {
        profiles.filter { !$0.isBuiltIn }
    }

    public var flatProfile: EQProfile {
        profile(id: EQProfile.flatID) ?? .flat
    }

    // MARK: - Device bindings

    /// Returns the profile bound to `uid` (exact) or `name` (case-insensitive / substring), else Flat.
    public func profileForDevice(uid: String, name: String = "") -> EQProfile {
        resolverSnapshot().profileForDevice(uid: uid, name: name)
    }

    /// Assigns an existing profile to an exact output device UID.
    public func bindProfile(_ profileId: String, toDeviceUID uid: String) {
        guard !uid.isEmpty, profile(id: profileId) != nil, deviceBindings[uid] != profileId else { return }
        deviceBindings[uid] = profileId
        saveNow()
    }

    // MARK: - CRUD

    /// Saves edits to an existing custom profile. Returns `false` for unknown or protected presets.
    @discardableResult
    public func updateProfile(_ profile: EQProfile) -> Bool {
        guard !profile.isProtected,
              let index = profiles.firstIndex(where: { $0.id == profile.id })
        else { return false }

        var updated = profile
        updated.isBuiltIn = false
        guard updated != profiles[index] else { return true }
        profiles[index] = updated
        scheduleSave()
        return true
    }

    /// Creates a custom profile, copying `source` or starting flat, with a clean unique slug ID.
    @discardableResult
    public func createProfile(name: String, from source: EQProfile? = nil) -> EQProfile {
        var created = source ?? .flat
        let uniqueDisplayName = uniqueName(for: name, fallback: "New Profile")
        created.id = uniqueID(from: uniqueDisplayName)
        created.name = uniqueDisplayName
        created.isBuiltIn = false
        profiles.append(created)
        saveNow()
        return created
    }

    @discardableResult
    public func duplicateProfile(_ profile: EQProfile) -> EQProfile {
        createProfile(name: "\(profile.name) copy", from: profile)
    }

    @discardableResult
    public func renameProfile(id: String, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !EQProfile.builtInIDs.contains(id), !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id })
        else { return false }

        profiles[index].name = uniqueName(for: trimmed, fallback: trimmed, excluding: id)
        saveNow()
        return true
    }

    /// Deletes a custom profile and drops any device UID or name bindings pointing to it.
    @discardableResult
    public func deleteProfile(id: String) -> Bool {
        guard !EQProfile.builtInIDs.contains(id), profiles.contains(where: { $0.id == id }) else { return false }
        profiles.removeAll { $0.id == id }
        deviceBindings = deviceBindings.filter { $0.value != id }
        deviceNameBindings = deviceNameBindings.filter { $0.value != id }
        saveNow()
        return true
    }

    /// Zeroes a custom profile's curve and restores default headroom settings, keeping identity and bindings.
    @discardableResult
    public func resetProfileToFlat(id: String) -> Bool {
        guard !EQProfile.builtInIDs.contains(id),
              let index = profiles.firstIndex(where: { $0.id == id })
        else { return false }

        var reset = EQProfile.flat
        reset.id = id
        reset.name = profiles[index].name
        reset.isBuiltIn = false
        profiles[index] = reset
        saveNow()
        return true
    }

    // MARK: - Persistence & live hot-reload

    /// Cancels any pending debounce timer and writes pending edits atomically.
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges, !isWritingBlocked else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let document = ProfileDocument(
                version: ProfileDocument.currentVersion,
                profiles: customProfiles,
                deviceBindings: deviceBindings,
                deviceNameBindings: deviceNameBindings
            )
            let data = try encoder.encode(document)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            lastSyncedData = data
            hasUnsavedChanges = false
            persistenceError = nil
        } catch {
            persistenceError = "Couldn't save profiles: \(error.localizedDescription)"
        }
    }

    private func saveNow() {
        hasUnsavedChanges = true
        flush()
    }

    private func scheduleSave() {
        hasUnsavedChanges = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self, saveDelay] in
            do {
                try await Task.sleep(for: saveDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func startWatching() {
        watcher = ConfigFileWatcher(fileURL: fileURL) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleExternalReload()
            }
        }
    }

    private func scheduleExternalReload() {
        pendingReload?.cancel()
        pendingReload = Task { [weak self, reloadDebounce] in
            do {
                try await Task.sleep(for: reloadDebounce)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.reloadFromDiskIfChanged()
        }
    }

    private func reloadFromDiskIfChanged() {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        // Ignore ContourEQ's own saves and duplicate FS events for unchanged content.
        guard data != lastSyncedData else { return }

        // Safely ignore half-written or malformed external JSON without clobbering the file.
        guard let parsed = try? parseDocument(from: data) else { return }

        lastSyncedData = data
        isWritingBlocked = false
        persistenceError = nil
        pendingSave?.cancel()
        pendingSave = nil
        hasUnsavedChanges = false

        let changed = parsed.profiles != profiles
            || parsed.deviceBindings != deviceBindings
            || parsed.deviceNameBindings != deviceNameBindings
        guard changed else { return }

        profiles = parsed.profiles
        deviceBindings = parsed.deviceBindings
        deviceNameBindings = parsed.deviceNameBindings
        externalReloadPublisher.send()
    }

    /// One-time migration from legacy `~/.config/contour/profiles.json` when the new file doesn't exist yet.
    private func migrateLegacyFileIfNeeded(from legacyURL: URL?) {
        guard let legacyURL,
              legacyURL.standardizedFileURL != fileURL.standardizedFileURL
        else { return }

        let fileManager = FileManager.default
        let destinationPath = fileURL.path(percentEncoded: false)
        let legacyPath = legacyURL.path(percentEncoded: false)
        guard !fileManager.fileExists(atPath: destinationPath),
              fileManager.fileExists(atPath: legacyPath)
        else { return }

        do {
            let legacyData = try Data(contentsOf: legacyURL)
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try legacyData.write(to: fileURL, options: .atomic)
        } catch {
            persistenceError = "Couldn't migrate legacy profiles: \(error.localizedDescription)"
        }
    }

    private func loadInitial() {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            isWritingBlocked = true
            persistenceError = "Couldn't read profiles: \(error.localizedDescription)"
            return
        }

        do {
            let parsed = try parseDocument(from: data)
            profiles = parsed.profiles
            deviceBindings = parsed.deviceBindings
            deviceNameBindings = parsed.deviceNameBindings
            lastSyncedData = data
        } catch {
            preserveUnreadableFile()
        }
    }

    private func parseDocument(from data: Data) throws -> (
        profiles: [EQProfile],
        deviceBindings: [String: String],
        deviceNameBindings: [String: String]
    ) {
        let document = try JSONDecoder().decode(ProfileDocument.self, from: data)
        var merged = EQProfile.builtIns
        var seenIDs = EQProfile.builtInIDs

        for var custom in document.profiles {
            guard !custom.id.isEmpty, seenIDs.insert(custom.id).inserted else { continue }
            custom.isBuiltIn = false
            if custom.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                custom.name = "Custom Profile"
            }
            merged.append(custom)
        }

        let validBindings = document.deviceBindings.filter { uid, profileID in
            !uid.isEmpty && seenIDs.contains(profileID)
        }
        let validNameBindings = document.deviceNameBindings.filter { name, profileID in
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seenIDs.contains(profileID)
        }
        return (merged, validBindings, validNameBindings)
    }

    /// Moves a damaged file aside on startup so the user's curves can still be recovered by hand.
    private func preserveUnreadableFile() {
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("corrupt-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: backupURL)
            persistenceError = "Profiles were unreadable and saved as \(backupURL.lastPathComponent)."
        } catch {
            isWritingBlocked = true
            persistenceError = "Profiles are unreadable: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func uniqueName(for proposed: String, fallback: String, excluding id: String? = nil) -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let taken = Set(profiles.filter { $0.id != id }.map { $0.name.lowercased() })

        var candidate = base
        var suffix = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func uniqueID(from name: String) -> String {
        let base = EQProfile.slug(from: name)
        let taken = Set(profiles.map(\.id))

        var candidate = base
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }
}
