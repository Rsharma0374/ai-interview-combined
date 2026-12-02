import Foundation
import Observation

/// The details entered in Setup, saved so they are available the next time the app opens.
public struct SavedProfile: Codable, Equatable, Sendable {
    public var context: InterviewContext
    public var audioSource: AudioSource
    public var savedAt: Date

    public init(context: InterviewContext, audioSource: AudioSource, savedAt: Date = Date()) {
        self.context = context
        self.audioSource = audioSource
        self.savedAt = savedAt
    }
}

/// Saves the résumé, job description, interview type and preferred input on this Mac
/// (Application Support, file-protected) and restores them at launch. Edits are saved
/// automatically after a short pause. Saving can be turned off, which deletes the file.
@MainActor
@Observable
public final class ProfileStore {
    public private(set) var rememberDetails: Bool
    public private(set) var lastSavedAt: Date?
    public var lastError: String?

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var pendingProfile: SavedProfile?

    nonisolated public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("AIInterviewAssistant", isDirectory: true).appendingPathComponent("profile.json")
    }

    public init(fileURL: URL = ProfileStore.defaultFileURL, defaults: UserDefaults = .standard, saveDelay: Duration = .milliseconds(600)) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.saveDelay = saveDelay
        // On by default: the details are what the user expects to find again next time.
        rememberDetails = defaults.object(forKey: "rememberProfileDetails") as? Bool ?? true
    }

    public var storageLocationDescription: String { fileURL.path }

    /// Returns the saved details, or nil when there are none (or saving is off).
    public func load() -> SavedProfile? {
        guard rememberDetails, let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let profile = try decoder.decode(SavedProfile.self, from: data)
            lastSavedAt = profile.savedAt
            return profile
        } catch {
            lastError = "Saved details could not be read and were ignored."
            return nil
        }
    }

    /// Schedules a save after a short pause, so typing doesn't write on every keystroke.
    public func scheduleSave(_ context: InterviewContext, audioSource: AudioSource) {
        guard rememberDetails else { return }
        pendingProfile = SavedProfile(context: context, audioSource: audioSource)
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes any pending change immediately (e.g. when the app quits).
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard rememberDetails, var profile = pendingProfile else { return }
        pendingProfile = nil
        profile.savedAt = Date()
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(profile).write(to: fileURL, options: [.atomic, .completeFileProtection])
            lastSavedAt = profile.savedAt
            lastError = nil
        } catch {
            lastError = "Could not save your details: \(error.localizedDescription)"
        }
    }

    /// Turning saving on writes the current details; turning it off deletes the saved file.
    public func setRememberDetails(_ enabled: Bool, current context: InterviewContext, audioSource: AudioSource) {
        rememberDetails = enabled
        defaults.set(enabled, forKey: "rememberProfileDetails")
        if enabled {
            pendingProfile = SavedProfile(context: context, audioSource: audioSource)
            flush()
        } else {
            forgetSavedDetails()
        }
    }

    /// Deletes the saved file. The details currently on screen are not cleared.
    public func forgetSavedDetails() {
        pendingSave?.cancel()
        pendingSave = nil
        pendingProfile = nil
        lastSavedAt = nil
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do { try FileManager.default.removeItem(at: fileURL) }
            catch { lastError = "Could not delete saved details: \(error.localizedDescription)" }
        }
    }
}
