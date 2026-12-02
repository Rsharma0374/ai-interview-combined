import Foundation
import Testing
@testable import InterviewCore

@MainActor
@Suite("Saved Setup details")
struct ProfileStoreTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID()).json")
    let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!

    func makeStore() -> ProfileStore { ProfileStore(fileURL: url, defaults: defaults, saveDelay: .milliseconds(20)) }

    let sample = InterviewContext(resume: "- iOS engineer, 3 years", jobDescription: "Senior iOS role", type: .technical)

    @Test func savesAndRestoresOnNextLaunch() async {
        let store = makeStore()
        #expect(store.rememberDetails)          // on by default
        #expect(store.load() == nil)            // nothing saved yet
        store.scheduleSave(sample, audioSource: .microphone)
        await waitUntil { store.lastSavedAt != nil }

        let nextLaunch = makeStore()
        let saved = nextLaunch.load()
        #expect(saved?.context == sample)
        #expect(saved?.audioSource == .microphone)
    }

    @Test func rapidEditsAreCoalescedAndFlushWritesImmediately() {
        let store = ProfileStore(fileURL: url, defaults: defaults, saveDelay: .seconds(60))
        store.scheduleSave(InterviewContext(resume: "a"), audioSource: .typedOnly)
        store.scheduleSave(sample, audioSource: .typedOnly)
        #expect(!FileManager.default.fileExists(atPath: url.path)) // still waiting for the pause
        store.flush()                                              // e.g. app quitting
        #expect(makeStore().load()?.context == sample)
    }

    @Test func turningOffDeletesAndStopsSaving() async {
        let store = makeStore()
        store.scheduleSave(sample, audioSource: .typedOnly)
        store.flush()
        store.setRememberDetails(false, current: sample, audioSource: .typedOnly)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.scheduleSave(sample, audioSource: .typedOnly)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(makeStore().load() == nil)                        // preference persists too

        store.setRememberDetails(true, current: sample, audioSource: .typedOnly)
        #expect(makeStore().load()?.context == sample)            // turning on saves what's on screen
    }

    @Test func forgetDeletesSavedCopy() {
        let store = makeStore()
        store.scheduleSave(sample, audioSource: .typedOnly)
        store.flush()
        store.forgetSavedDetails()
        #expect(store.lastSavedAt == nil)
        #expect(makeStore().load() == nil)
    }

    @Test func corruptedFileIsIgnored() throws {
        try Data("not json".utf8).write(to: url)
        let store = makeStore()
        #expect(store.load() == nil)
        #expect(store.lastError != nil)
    }

    @Test func sessionEditsTriggerSave() async {
        let store = makeStore()
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let history = HistoryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), defaults: defaults)
        let session = SessionViewModel(settings: settings, history: history, transcriberFactory: { _, _ in nil })
        session.onDetailsChange = { store.scheduleSave($0, audioSource: $1) }
        session.context.resume = "Edited later"
        session.audioSource = .simulated
        await waitUntil { store.lastSavedAt != nil && makeStore().load()?.audioSource == .simulated }
        let saved = makeStore().load()
        #expect(saved?.context.resume == "Edited later")
        #expect(saved?.audioSource == .simulated)
    }
}
