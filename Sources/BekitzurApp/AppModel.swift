import AppKit
import AVFoundation
import BekitzurCapture
import BekitzurDomain
import BekitzurLibrary
import BekitzurModels
import BekitzurNotes
import BekitzurPipeline
import BekitzurSpeakers
import BekitzurUpdates
import BekitzurVocabulary
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum VoiceSample: Equatable {
    case idle
    case recording(until: Date)
    case learning
    case learned(String)
    case failed(String)
}

@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()
    static let voiceSampleSeconds = 30.0

    let library = ConversationLibrary(root: BekitzurPaths.conversations)
    private(set) var conversations: [ConversationInfo] = []
    private(set) var results: [String: ProcessedConversation] = [:] {
        didSet {
            for (id, result) in results where oldValue[id] != result { searchEntries[id] = SearchEntry(result, user: userName) }
        }
    }
    /// What each Conversation can be found by in the list's People menu and search, by ID: read from every Conversation
    /// at launch, then kept up to date as Notes are written and Speakers named.
    private(set) var searchEntries: [String: SearchEntry] = [:]
    /// The list's People menu and search.
    var filter = ConversationFilter()
    @ObservationIgnored private var indexing: Task<Void, Never>?
    /// The user's categories, in their order.
    private(set) var categories: [ConversationCategory] = []
    /// What the list shows, picked in the categories column.
    var categoryFilter = CategoryFilter.all
    /// How many Conversations Categorize has gone through, of how many, while it runs.
    private(set) var categorizing: (done: Int, total: Int)?
    @ObservationIgnored private var categorizeTask: Task<Void, Never>?
    /// Categories Bekitzur suggests from what the Conversations are about, for the user to pick from; nil when it isn't
    /// suggesting any.
    private(set) var categorySuggestions: CategorySuggestions?
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private let categoryStore = CategoryStore(url: BekitzurPaths.categories)
    /// What the user marked in each Transcript while listening back.
    private(set) var flags: [String: TranscriptFlags] = [:]
    /// The user's own English terms and the spellings their corrections taught.
    private(set) var vocabulary: Vocabulary
    private(set) var people: [String] = []
    @ObservationIgnored let vocabularyStore = VocabularyStore(url: BekitzurPaths.vocabulary)
    private(set) var recordingID: String?
    private(set) var recordingStartedAt: Date?
    /// A call app or browser that took the microphone while nothing was recording, offered in the menu bar and a
    /// notification until recording starts or the call is over.
    private(set) var callToRecord: String?
    /// The app of a call that ended during the recording, with an offer to stop, until recording stops or a call starts.
    private(set) var endedCall: String?
    var suggestsCalls: Bool {
        didSet {
            UserDefaults.standard.set(suggestsCalls, forKey: "suggestCalls")
            watchCalls()
        }
    }
    /// Recording starts when a call does, and stops once it's over, instead of being offered.
    var recordsCallsAutomatically: Bool {
        didSet {
            UserDefaults.standard.set(recordsCallsAutomatically, forKey: "recordCallsAutomatically")
            watchCalls()
        }
    }
    /// The app of the call that started the recording, which stops it once the call is over; nil for a recording the
    /// user started, which a call ending only offers to stop.
    @ObservationIgnored private var recordingCall: String?
    /// The microphone's and the Mac's levels while recording, for the pill and the menu bar to show both are heard.
    private(set) var levels = RecordingLevels()
    /// Whole seconds the recording has gone on, for the menu bar.
    private(set) var recordingSeconds = 0
    /// The microphone a recording gets no audio from, by name, while it stays that way.
    private(set) var silentMicrophone: String?
    @ObservationIgnored private var metering: Task<Void, Never>?
    /// A small pill floats over other apps while recording.
    var showsPill: Bool {
        didSet {
            UserDefaults.standard.set(showsPill, forKey: "showsPill")
            if showsPill, isRecording { pill.show() } else { pill.hide() }
        }
    }
    /// Adds a note at this moment from any app, while recording.
    var quickNoteShortcut: KeyShortcut {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(quickNoteShortcut), forKey: "quickNoteShortcut")
            if isRecording { quickNoteKey.register(quickNoteShortcut) }
        }
    }
    @ObservationIgnored private lazy var pill = RecordingPill(model: self)
    @ObservationIgnored private lazy var quickNote = QuickNotePanel(model: self)
    @ObservationIgnored private lazy var quickNoteKey = GlobalShortcut(id: 1) { [weak self] in self?.openQuickNote() }
    /// Settings has something the user hasn't seen: a dot on the Settings buttons until they open it.
    private(set) var hasNewSettings: Bool
    /// The microphone to record, by UID (`AudioInputDevice`); nil for the Mac's default.
    var microphoneUID = UserDefaults.standard.string(forKey: "microphone") {
        didSet {
            UserDefaults.standard.set(microphoneUID, forKey: "microphone")
            if microphoneUID == nil {
                microphoneName = nil
            } else if let name = microphones.first(where: { $0.id == microphoneUID })?.name {
                microphoneName = name
            }
            UserDefaults.standard.set(microphoneName, forKey: "microphoneName")
            // A recording switches too, as when its microphone sends nothing.
            if microphoneUID != oldValue, let recorder, let id = recordingID {
                recorder.useMicrophone(microphoneForRecording())
                AppLog.write("\(id): switched to \(recordingMicrophone?.name ?? "the Mac's default microphone")")
            }
        }
    }
    /// The chosen microphone's name, for when it isn't connected.
    private(set) var microphoneName = UserDefaults.standard.string(forKey: "microphoneName")
    /// The microphones connected now, and the Mac's default among them.
    private(set) var microphones: [AudioInputDevice] = []
    private(set) var defaultMicrophone: AudioInputDevice?
    @ObservationIgnored private var microphonesWatch: AudioInputWatch?
    /// Whether this Mac has the memory to write Notes (`RequirementsNote`).
    let memory = MemoryRequirement.thisMac
    /// The user read that this Mac has less memory than Bekitzur is made for.
    var memoryNoteSeen = UserDefaults.standard.bool(forKey: "memoryNoteSeen") {
        didSet { UserDefaults.standard.set(memoryNoteSeen, forKey: "memoryNoteSeen") }
    }
    /// The settings marked New while Settings is open: the ones that were new when it opened.
    private(set) var newSettingsShown: Set<NewSetting> = []
    @ObservationIgnored private var callWatch = CallWatch()
    @ObservationIgnored private var microphoneUsers: MicrophoneUsers?
    @ObservationIgnored private var callCheck: Task<Void, Never>?
    /// What's been transcribed of a Conversation while it was recorded, until its Notes are written.
    private(set) var liveTranscripts: [String: Transcript] = [:]
    /// Conversations whose live transcription stopped while they were recorded.
    private(set) var liveStopped: Set<String> = []
    /// What the user wrote while recording, loaded as each Conversation shows, with the line being typed, which is saved
    /// once it has words.
    private(set) var yourNotes: [String: [UserNote]] = [:]
    /// Each Conversation's chat, loaded as its Chat tab opens.
    private(set) var exchanges: [String: [ChatExchange]] = [:]
    /// The Conversation whose message the chat is replying to; one message at a time.
    private(set) var replyingID: String?
    @ObservationIgnored private let assistant = ConversationAssistant()
    private(set) var voiceSample: VoiceSample = .idle
    /// What macOS hasn't allowed Bekitzur yet.
    private(set) var missingPermissions: [MissingPermission] = []
    /// Models whose own file isn't downloaded yet, and the bytes left to download for them.
    private(set) var missingModels: [ModelFile] = []
    private(set) var modelBytesLeft: Int64 = 0
    /// The models' download while it runs, or why it stopped.
    private(set) var modelDownload: ModelDownload?
    @ObservationIgnored private var modelTask: Task<Void, Never>?
    /// The user stopped a download since launch.
    @ObservationIgnored private var stoppedModelDownload = false

    struct ModelDownload {
        /// What's happening, like "Downloading the language model".
        var step: String
        /// Bytes downloaded so far, of what was left when it started.
        var received: Int64 = 0
        let total: Int64
        var failure: String?
    }
    /// A newer version, once a check found one.
    private(set) var availableUpdate: UpdateManifest?
    /// What the updater is doing, while it checks or downloads.
    private(set) var updateStep: String?
    /// How much of an update has downloaded, from 0 to 1, while it downloads.
    private(set) var updateProgress: Double?
    @ObservationIgnored private let updater = Updater(
        feed: Bundle.main.object(forInfoDictionaryKey: "BekitzurUpdateFeed") as? String,
        publicKey: Bundle.main.object(forInfoDictionaryKey: "BekitzurUpdatePublicKey") as? String,
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    )
    @ObservationIgnored private var notifiedUpdate: String?
    /// The Conversation the window shows. Its Notes are read as it's chosen: read by its page, the page's first moment
    /// had none, and said the Notes file was missing.
    var selection: String? {
        didSet {
            if let selection { loadResult(selection) }
        }
    }
    var alert: String?
    /// The Conversation being renamed, while the Rename dialog shows.
    var renaming: String?
    /// Something that writes Notes the user changed again, waiting for them to agree.
    var replacingNotes: NotesReplacement?

    struct NotesReplacement {
        let id: String
        let write: @MainActor () -> Void
    }

    /// The language last detected.
    @ObservationIgnored private var lastLanguage: ConversationLanguage {
        didSet { UserDefaults.standard.set(lastLanguage.rawValue, forKey: "language") }
    }

    /// The language most of the 20 most recent Conversations are in, the last one detected until there are any: assumed
    /// for a Recording without speech, and taken for one that ends before detection is sure.
    private var usualLanguage: ConversationLanguage {
        let recent = conversations.sorted { $0.startedAt > $1.startedAt }.compactMap(\.language).prefix(20)
        return ConversationLanguage.usual(among: recent) ?? lastLanguage
    }

    var userName: String {
        didSet {
            UserDefaults.standard.set(userName, forKey: "userName")
            // The People menu leaves the user out, by this name; typed a letter at a time, so after a pause.
            indexConversations(after: .seconds(1))
        }
    }

    /// AI apps like Claude and Cursor may use the Conversations through Bekitzur's MCP server, which checks this.
    var allowsAIApps: Bool {
        didSet {
            UserDefaults.standard.set(allowsAIApps, forKey: MCPServer.allowedKey)
            AppLog.write(allowsAIApps ? "AI apps may use the Conversations" : "AI apps may no longer use the Conversations")
        }
    }

    /// The language chosen for the app in Settings, which it shows once it restarts.
    var appLanguage: AppLanguage {
        didSet {
            if let codes = appLanguage.codes {
                UserDefaults.standard.set(codes, forKey: AppLanguage.preference)
            } else {
                UserDefaults.standard.removeObject(forKey: AppLanguage.preference)
            }
            Self.setDirection(of: appLanguage)
        }
    }

    /// Sets the layout's direction for the next launch. At launch too: System Settings' language for the app sets only
    /// the language.
    private static func setDirection(of language: AppLanguage) {
        if let rightToLeft = language.rightToLeft {
            UserDefaults.standard.set(rightToLeft, forKey: AppLanguage.directionPreference)
        } else {
            UserDefaults.standard.removeObject(forKey: AppLanguage.directionPreference)
        }
    }

    /// The language Notes are written in from now on, whatever language the Conversation is in; Notes already written
    /// keep theirs until they're written again.
    var notesLanguage: ConversationLanguage {
        didSet { UserDefaults.standard.set(notesLanguage.rawValue, forKey: "notesLanguage") }
    }

    /// The language chosen when the app launched, which it shows until it restarts.
    @ObservationIgnored let launchLanguage: AppLanguage
    /// The layout's direction when the app launched; nil when it followed the Mac.
    @ObservationIgnored let launchedRightToLeft: Bool?

    var switchesOnRestart: Bool { appLanguage.needsRestart(launchedIn: launchLanguage, rightToLeft: launchedRightToLeft) }

    @ObservationIgnored private var trashWatch: TrashWatch?
    /// The app is being moved to the Trash, with as much of its data as the user chose.
    @ObservationIgnored private var removing = false
    @ObservationIgnored private var recorder: ConversationRecorder?
    /// Keeps macOS from slowing Bekitzur down in the background, or sleeping, while it records.
    @ObservationIgnored private var recordingActivity: NSObjectProtocol?
    @ObservationIgnored private var liveTranscriber: LiveTranscriber?
    @ObservationIgnored private var waiting: [String] = []
    /// Conversations whose next processing separates Speakers again but keeps the Transcript.
    @ObservationIgnored private var keepTranscript = Set<String>()
    /// Conversations whose next processing only writes the Notes again, from the Transcript with the user's fixes.
    @ObservationIgnored private var notesOnly = Set<String>()
    @ObservationIgnored private var processingID: String?
    /// Conversations whose people who talked at once are still to be separated, one at a time, after their Notes.
    @ObservationIgnored private var separationWaiting: [String] = []
    /// The Conversation whose people who talked at once are being separated.
    private(set) var separatingID: String?
    @ObservationIgnored private var separation: Task<Void, Never>?
    /// Conversations processed again or deleted while their people who talked at once were being separated.
    @ObservationIgnored private var separationDropped = Set<String>()
    /// What separating found, with how many places it changes, waiting to be merged: while the Conversation's Transcript
    /// is on screen, until Show or until it's left; while the Conversation is processed, until that's done.
    private(set) var separationsFound: [String: (separated: OverlapSeparation.Separated, places: Int)] = [:]
    /// The Conversation whose Transcript is on screen.
    @ObservationIgnored private var transcriptOnScreen: String?
    @ObservationIgnored private lazy var mainWindow = WindowController(title: String(localized: "Bekitzur"), autosaveName: "Main", size: NSSize(width: 1040, height: 720)) {
        MainWindow(model: self)
    }
    /// Saved under a name of its own since it has a sidebar: the frame saved for one long list is too narrow for it.
    @ObservationIgnored private lazy var settingsWindow = WindowController(
        title: String(localized: "Bekitzur Settings"), autosaveName: "SettingsPanes", size: NSSize(width: 760, height: 560)
    ) {
        SettingsView(model: self)
    }

    private init() {
        lastLanguage = UserDefaults.standard.string(forKey: "language").flatMap(ConversationLanguage.init(rawValue:)) ?? .hebrew
        userName = UserDefaults.standard.string(forKey: "userName") ?? NSFullUserName()
        let preferences = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
        let language = AppLanguage.chosen(in: preferences)
        appLanguage = language
        launchLanguage = language
        launchedRightToLeft = preferences?[AppLanguage.directionPreference] as? Bool
        Self.setDirection(of: language)
        notesLanguage = UserDefaults.standard.string(forKey: "notesLanguage").flatMap(ConversationLanguage.init(rawValue:)) ?? .english
        suggestsCalls = UserDefaults.standard.object(forKey: "suggestCalls") as? Bool ?? true
        recordsCallsAutomatically = UserDefaults.standard.bool(forKey: "recordCallsAutomatically")
        allowsAIApps = UserDefaults.standard.bool(forKey: MCPServer.allowedKey)
        hasNewSettings = UserDefaults.standard.integer(forKey: "seenSettingsRevision") < NewSetting.revision
        showsPill = UserDefaults.standard.object(forKey: "showsPill") as? Bool ?? true
        quickNoteShortcut = UserDefaults.standard.data(forKey: "quickNoteShortcut").flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) } ?? .quickNote
        vocabulary = VocabularyStore(url: BekitzurPaths.vocabulary).load()
        categories = CategoryStore(url: BekitzurPaths.categories).load()
        try? FileManager.default.createDirectory(at: BekitzurPaths.conversations, withIntermediateDirectories: true)
        conversations = library.all()
        reloadPeople()
        refreshModels()
        // The app quit while these were recording or processing; their audio is on disk, so process it now.
        for info in conversations.reversed() where info.status == .recording || info.status == .processing {
            enqueue(info.id)
        }
        // And before these had their people who talked at once separated.
        for info in conversations.reversed() where info.separating == true {
            if info.status == .unreviewed || info.status == .reviewed { separationWaiting.append(info.id) }
        }
        separateNext()
        // Coming back from System Settings makes the app active.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshPermissions()
                self?.refreshModels()
            }
        }
        // An AI app changed a Conversation through Bekitzur's MCP server, which runs as another process.
        DistributedNotificationCenter.default().addObserver(forName: MCPServer.changed, object: nil, queue: .main) { [weak self] notification in
            let id = notification.object as? String
            Task { @MainActor in self?.changedByAIApp(id) }
        }
        Task { await refreshPermissions() }
        Task(priority: .utility) { await lineUpCalls() }
        Updater.removeLeftovers(beside: Bundle.main.bundleURL)
        if let freed = SpeakerModels.removeReplaced() {
            AppLog.write("Deleted Sortformer's model, which Nemotron 3 Diarization replaced: \(freed.formatted(.byteCount(style: .file)))")
        }
        Task { await checkForUpdatesRegularly() }
        Task { await updateModelsRegularly() }
        watchCalls()
        indexConversations()
        refreshMicrophones()
        logMicrophones()
        microphonesWatch = AudioInputWatch { Task { @MainActor in AppModel.shared.refreshMicrophones() } }
        trashWatch = TrashWatch(app: Bundle.main.bundleURL) { [weak self] in self?.movedToTrash() }
    }

    func refreshMicrophones() {
        let before = microphones, defaultBefore = defaultMicrophone
        microphones = AudioInputDevice.all()
        defaultMicrophone = AudioInputDevice.systemDefault
        // A headset connecting can become the Mac's default, which a recording follows.
        if microphonesWatch != nil, microphones != before || defaultMicrophone != defaultBefore { logMicrophones() }
    }

    private func logMicrophones() {
        AppLog.write("Microphones: \(microphones.map(\.name).joined(separator: ", ")); the Mac's default is \(defaultMicrophone?.name ?? "none"); recording \(recordingMicrophone?.name ?? "none")")
    }

    /// The microphone a recording starts with: the chosen one when it's connected, otherwise the Mac's default.
    var recordingMicrophone: AudioInputDevice? {
        microphones.first { $0.id == microphoneUID } ?? defaultMicrophone
    }

    /// The chosen microphone's UID for a recording, nil for the default, with the reason logged when it isn't connected.
    private func microphoneForRecording() -> String? {
        let device = AudioInputDevice.connected(microphoneUID, among: microphones)
        if device == nil, microphoneUID != nil {
            AppLog.write("\(microphoneName ?? "The microphone chosen") isn't connected; recording \(defaultMicrophone?.name ?? "the Mac's default microphone")")
        }
        return device
    }

    /// Reads every Conversation's Notes and Transcript for the list's People menu and search, off the main thread; a
    /// result already in memory is newer than its file while it's being saved, so it wins.
    func indexConversations(after delay: Duration = .zero) {
        indexing?.cancel()
        indexing = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let library = self.library, user = userName
            let ids = conversations.filter { $0.status == .unreviewed || $0.status == .reviewed }.map(\.id)
            let read = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: ids.compactMap { id in library.result(for: id).map { (id, SearchEntry($0, user: user)) } })
            }.value
            guard !Task.isCancelled else { return }
            searchEntries = read.merging(results.mapValues { SearchEntry($0, user: user) }) { _, loaded in loaded }
        }
    }

    // MARK: Updates

    var canUpdate: Bool { updater != nil }

    var versionDescription: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// A minute after launch and every six hours; a new version waits for the user, who's told once.
    private func checkForUpdatesRegularly() async {
        guard updater != nil else { return }
        try? await Task.sleep(for: .seconds(60))
        while true {
            await checkForUpdates(manually: false)
            try? await Task.sleep(for: .seconds(6 * 3_600))
        }
    }

    func checkForUpdates(manually: Bool) async {
        guard let updater, updateStep == nil else { return }
        if manually { updateStep = String(localized: "Checking for updates…") }
        defer { if manually { updateStep = nil } }
        do {
            guard let manifest = try await updater.check() else {
                availableUpdate = nil
                if manually { inform(String(localized: "Bekitzur is up to date"), String(localized: "This is the newest version, \(versionDescription).")) }
                return
            }
            if availableUpdate != manifest { AppLog.write("Update \(manifest.version) (build \(manifest.build)) is available") }
            availableUpdate = manifest
            if manually {
                updateStep = nil
                installUpdate(manifest)
            } else {
                notifyUpdate(manifest)
            }
        } catch {
            AppLog.write("Update check failed: \(error)")
            if manually { inform(String(localized: "Couldn't check for updates"), error.localizedDescription) }
        }
    }

    /// Asks before installing, and first warns when a recording or processing would be cut short.
    func installUpdate(_ manifest: UpdateManifest) {
        guard let updater, updateStep == nil else { return }
        let notes = manifest.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = (notes.isEmpty ? "" : "\(notes.prefix(800))\n\n") + String(localized: "Bekitzur restarts to finish. Your Conversations and settings stay.")
        guard ask(String(localized: "Install Bekitzur \(manifest.version)?"), message, confirm: String(localized: "Install"), cancel: String(localized: "Later")), allowInterruption() else { return }
        let wasBusy = isRecording || processingID != nil
        updateStep = String(localized: "Downloading Bekitzur \(manifest.version)…")
        updateProgress = 0
        AppLog.write("Downloading update \(manifest.version)")
        Task {
            do {
                let app = try await updater.download(manifest) { fraction in
                    Task { @MainActor in
                        guard let current = AppModel.shared.updateProgress, fraction > current else { return }
                        AppModel.shared.updateProgress = fraction
                    }
                }
                updateProgress = nil
                updateStep = String(localized: "Installing Bekitzur \(manifest.version)…")
                // A recording may have started during the download.
                if !wasBusy, isRecording || processingID != nil, !allowInterruption() {
                    updateStep = nil
                    return
                }
                try Updater.replace(Bundle.main.bundleURL, with: app)
                AppLog.write("Installed update \(manifest.version); restarting")
                relaunch()
            } catch {
                updateStep = nil
                updateProgress = nil
                AppLog.write("Update \(manifest.version) failed: \(error)")
                inform(String(localized: "Couldn't install Bekitzur \(manifest.version)"), error.localizedDescription)
            }
        }
    }

    /// True when installing cuts nothing short, or the user agrees that it may.
    private func allowInterruption() -> Bool {
        if isRecording {
            return ask(
                String(localized: "Bekitzur is recording"),
                String(localized: "Installing the update stops the recording and restarts Bekitzur. The recording is kept and processed after the restart."),
                confirm: String(localized: "Stop Recording and Install"), cancel: String(localized: "Cancel")
            )
        }
        if processingID != nil {
            return ask(
                String(localized: "Bekitzur is processing a Conversation"),
                String(localized: "Installing the update restarts Bekitzur, and the Conversation is processed again from the start after the restart."),
                confirm: String(localized: "Install Now"), cancel: String(localized: "Cancel")
            )
        }
        return true
    }

    /// Whether Bekitzur can restart now: not while it records or processes.
    var canRestart: Bool {
        !conversations.contains { $0.status == .recording || $0.status == .processing }
    }

    /// Restarts to show the language chosen in Settings.
    func restartInChosenLanguage() {
        guard canRestart else { return }
        AppLog.write("Restarting to show the app in \(appLanguage.rawValue)")
        relaunch()
    }

    /// Opens the new app once this one has quit; quitting finishes a recording's files first.
    private func relaunch() {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }

    private func notifyUpdate(_ manifest: UpdateManifest) {
        guard notifiedUpdate != manifest.build else { return }
        notifiedUpdate = manifest.build
        Task {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Bekitzur \(manifest.version) is available")
            content.body = String(localized: "Open Bekitzur to install it.")
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.updateNotification, content: content, trigger: nil))
        }
    }

    static let updateNotification = "update"

    private func ask(_ title: String, _ message: String, confirm: String, cancel: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: cancel)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func inform(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    /// Lines up calls processed without measured delays, once, for playback: by how much later the microphone plays,
    /// for a call whose tracks weren't lined up while recording, then by how much later the system audio plays along
    /// the call. Waits while recording, so measuring never competes with it.
    private func lineUpCalls() async {
        for info in conversations where (info.microphoneDelay == nil || info.systemAudioDelays == nil) && info.status != .recording && info.status != .processing {
            while isRecording { try? await Task.sleep(for: .seconds(10)) }
            let tracks = library.audioTracks(for: info.id)
            let named = { (track: ConversationRecorder.Track) in tracks.first { $0.deletingPathExtension().lastPathComponent == track.name } }
            guard let microphone = named(.microphone), let system = named(.systemAudio) else { continue }
            var microphoneDelay = info.microphoneDelay
            if microphoneDelay == nil {
                let delay = await Self.measureMicrophoneDelay(microphone: microphone, system: system)
                guard conversations.first(where: { $0.id == info.id })?.microphoneDelay == nil else { continue }
                update(info.id) { $0.microphoneDelay = delay }
                microphoneDelay = delay
                AppLog.write(String(format: "%@: microphone track lined up, played %.0f ms later", info.id, delay * 1000))
            }
            let delays = await Self.measureSystemAudioDelays(microphone: microphone, system: system, microphoneDelay: microphoneDelay ?? 0)
            guard let current = conversations.first(where: { $0.id == info.id }), current.systemAudioDelays == nil,
                  current.status != .recording, current.status != .processing else { continue }
            update(info.id) { $0.systemAudioDelays = delays }
            AppLog.write("\(info.id): \(Self.describe(delays))")
        }
    }

    @concurrent
    private nonisolated static func measureMicrophoneDelay(microphone: URL, system: URL) async -> Double {
        ((try? ConversationProcessor.microphoneDelay(microphone: microphone, system: system)) ?? nil) ?? 0
    }

    @concurrent
    private nonisolated static func measureSystemAudioDelays(microphone: URL, system: URL, microphoneDelay: Double) async -> [TrackDelay] {
        (try? ConversationProcessor.systemAudioDelays(microphone: microphone, system: system, microphoneDelay: microphoneDelay)) ?? []
    }

    /// For the log: how a call's system audio was lined up.
    nonisolated static func describe(_ delays: [TrackDelay]) -> String {
        guard let first = delays.first, let last = delays.last else {
            return "system audio not lined up, since the microphone didn't hear the call"
        }
        let played = { (delay: Double) in String(format: "%.0f ms %@", abs(delay) * 1000, delay < 0 ? "earlier" : "later") }
        guard delays.count > 1 else { return "system audio lined up, played \(played(first.delay))" }
        return String(format: "system audio lined up, played %@ at first and %@ from %d:%02d, in %d steps",
                      played(first.delay), played(last.delay), Int(last.from) / 60, Int(last.from) % 60, delays.count - 1)
    }

    // MARK: Permissions

    func refreshPermissions() async {
        let missing = [
            MissingPermission(permission: .microphone, access: MicrophoneRecorder.access),
            MissingPermission(permission: .systemAudio, access: SystemAudioRecorder.access),
            MissingPermission(permission: .notifications, access: await Self.notificationAccess()),
        ].filter { $0.access == .denied || $0.access == .notAsked }
        guard missing != missingPermissions else { return }
        missingPermissions = missing
        AppLog.write(missing.isEmpty ? "Every permission granted" : "Not granted: " + missing.map { "\($0.permission.name) (\($0.access.rawValue))" }.joined(separator: ", "))
    }

    /// Asks for a permission the user hasn't been asked about, or opens its page in System Settings.
    func allow(_ missing: MissingPermission) {
        Task {
            if missing.access == .notAsked {
                switch missing.permission {
                case .microphone: _ = await MicrophoneRecorder.requestAccess()
                case .systemAudio: _ = await SystemAudioRecorder.requestAccess()
                case .notifications: _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                }
                await refreshPermissions()
                guard missingPermissions.contains(where: { $0.permission == missing.permission && $0.access == .notAsked }) else { return }
            }
            NSWorkspace.shared.open(missing.permission.settingsURL)
        }
    }

    private nonisolated static func notificationAccess() async -> Access {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: .granted
        case .denied: .denied
        case .notDetermined: .notAsked
        @unknown default: .unknown
        }
    }

    // MARK: Models

    func refreshModels() {
        let store = BekitzurPaths.modelStore
        let missing = store.missing()
        if missing != missingModels {
            AppLog.write(missing.isEmpty ? "Every model downloaded" : "Models to download: " + ModelFile.groups(of: missing).map(\.name).joined(separator: ", "))
        }
        missingModels = missing
        modelBytesLeft = store.remainingBytes(missing)
    }

    /// What the models note says before a download starts.
    var modelsMessage: String {
        let size = modelBytesLeft.formatted(.byteCount(style: .file))
        if missingModels.allSatisfy({ !$0.required || BekitzurPaths.modelStore.installed($0) != nil }) {
            let models = ModelFile.groups(of: missingModels)
            return models.count == 1
                ? String(localized: "A new version of \(ModelNames.inSentence(models[0].name)) is ready to download (\(size)).")
                : String(localized: "New models are ready to download (\(size)).")
        }
        return String(localized: "Bekitzur needs its speech and language models to transcribe and write Notes: \(size) to download.")
    }

    /// At launch and every six hours: after an update that changed a model, the new one downloads by itself, and the app
    /// reads the old one until it's in. Not during a recording, whose call may need the network.
    private func updateModelsRegularly() async {
        while true {
            if !isRecording, !stoppedModelDownload, !BekitzurPaths.modelStore.updates().isEmpty { downloadModels(automatically: true) }
            try? await Task.sleep(for: .seconds(6 * 3_600))
        }
    }

    /// Downloads the missing models, then the speaker models, and processes the Conversations that waited for them.
    /// - Parameter automatically: Without the user asking: not over a phone's hotspot or in Low Data Mode, and where it
    ///   can't, the note offers the download instead of an error.
    func downloadModels(automatically: Bool = false) {
        guard modelTask == nil else { return }
        if case .tooLow(let gigabytes) = memory {
            AppLog.write("Models not downloaded: this Mac has \(gigabytes) GB of memory")
            return
        }
        let store = BekitzurPaths.modelStore
        let files = store.missing()
        let total = store.remainingBytes(files)
        // The speaker models take another 250 MB or so.
        let needed = total + 500_000_000
        if let free = store.freeSpace(), free < needed {
            let need = needed.formatted(.byteCount(style: .file)), have = free.formatted(.byteCount(style: .file))
            if !automatically {
                modelDownload = ModelDownload(step: "", total: total, failure: String(localized: "Bekitzur needs \(need) free for its models, and this Mac has \(have)."))
            }
            AppLog.write("Models not downloaded: they need \(need) free, and this Mac has \(have)")
            return
        }
        let names = ModelFile.groups(of: files).map(\.name).joined(separator: ", ")
        AppLog.write("Downloading the models\(automatically ? " by itself" : ""): \(names), \(total.formatted(.byteCount(style: .file))) to go")
        modelDownload = ModelDownload(step: String(localized: "Starting the download"), total: total)
        modelTask = Task { await runModelDownload(files, into: store, automatically: automatically) }
    }

    /// Stops the download; what arrived stays, and the next download continues from it. It doesn't start by itself again
    /// until the next launch.
    func stopModelDownload() {
        stoppedModelDownload = true
        modelTask?.cancel()
    }

    private func runModelDownload(_ files: [ModelFile], into store: ModelStore, automatically: Bool) async {
        let configuration = URLSessionConfiguration.default
        configuration.allowsExpensiveNetworkAccess = !automatically
        configuration.allowsConstrainedNetworkAccess = !automatically
        let downloader = ModelDownloader(configuration: configuration, log: { AppLog.write("Model download: \($0)") })
        var finished: Int64 = 0
        do {
            for file in files {
                let started = Date()
                let had = file.bytes - store.remainingBytes([file])
                let before = finished
                modelDownload?.step = String(localized: "Downloading \(ModelNames.inSentence(file.name))")
                try await downloader.download(file, into: store) { progress in
                    Task { @MainActor in AppModel.shared.modelDownloadProgressed(progress, file: file, had: had, before: before) }
                }
                finished += file.bytes - had
                store.removeReplaced(by: file)
                AppLog.write(String(format: "Downloaded the %@ in %.0f s", file.name.lowercased(), Date().timeIntervalSince(started)))
            }
            modelDownload?.step = String(localized: "Downloading the speaker models")
            try await SpeakerModels.download()
            modelDownload = nil
            AppLog.write("Models ready")
        } catch is CancellationError {
            modelDownload = nil
            AppLog.write("Model download stopped; the next one continues from here")
        } catch {
            var reason = error.localizedDescription
            if !reason.hasSuffix(".") { reason += "." }
            if automatically {
                modelDownload = nil
            } else {
                modelDownload?.failure = String(localized: "The download stopped: \(reason) Trying again continues from where it stopped.")
            }
            AppLog.write("Model download failed: \(error)")
        }
        modelTask = nil
        refreshModels()
        processNext()
    }

    private func modelDownloadProgressed(_ progress: DownloadProgress, file: ModelFile, had: Int64, before: Int64) {
        guard modelTask != nil, modelDownload?.failure == nil else { return }
        switch progress {
        case .received(let bytes): modelDownload?.received = before + max(0, bytes - had)
        case .checking: modelDownload?.step = String(localized: "Checking \(ModelNames.inSentence(file.name))")
        }
    }

    // MARK: State for the menu bar

    var isRecording: Bool { recordingID != nil }

    var processing: ConversationInfo? {
        conversations.first { $0.status == .processing && $0.id == processingID }
    }

    var unreviewedCount: Int {
        conversations.filter { $0.status == .unreviewed }.count
    }

    /// What's happening, while recording or processing; otherwise nil, for the app's own bubble.
    var menuBarSymbol: String? {
        if isRecording {
            if silentMicrophone != nil { return "mic.slash" }
            return endedCall == nil ? "record.circle.fill" : "stop.circle"
        }
        if callToRecord != nil { return "record.circle" }
        // Confirming the update closes the menu bar's panel, and with it the only sign it's downloading.
        if updateProgress != nil { return "arrow.down.circle" }
        if processingID != nil { return "hourglass" }
        if let modelDownload, modelDownload.failure == nil { return "arrow.down.circle" }
        return nil
    }

    // MARK: Recording

    /// Live chunks are transcribed by a helper process, this app run with `Entry.liveTranscriptionArgument`, so a crash
    /// in whisper.cpp ends only live transcription, not the whole app mid-recording.
    static let transcribesLive = true

    /// Free space under which a recording starts only after a warning: a call takes under 100 MB an hour, so this is
    /// room for twenty hours.
    static let lowDiskSpace: Int64 = 2_000_000_000

    /// - Parameter automatically: For a call that started, where nobody's there to answer a question, so low disk space
    ///   is only told in a notification.
    func startRecording(automatically: Bool = false) async {
        guard recordingID == nil else { return }
        guard await MicrophoneRecorder.requestAccess() else {
            AppLog.write("Recording not started: microphone permission \(MicrophoneRecorder.permission)")
            alert = String(localized: "Bekitzur needs the microphone. Allow it in System Settings → Privacy & Security → Microphone, then try again.")
            await refreshPermissions()
            return
        }
        if let free = (try? BekitzurPaths.conversations.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
           free < Self.lowDiskSpace {
            let space = free.formatted(.byteCount(style: .file))
            let why = String(localized: "A recording takes under 100 MB an hour, but if the disk fills up, the rest of it is lost.")
            AppLog.write("Starting a recording with \(space) free")
            if automatically {
                notify("low disk space", title: String(localized: "Only \(space) free on this Mac"), body: why)
            } else if !ask(String(localized: "Only \(space) free on this Mac"), why, confirm: String(localized: "Record Anyway"), cancel: String(localized: "Cancel")) {
                return
            }
        }
        do {
            var info = try library.create()
            info.microphoneDelay = 0
            try library.save(info)
            let id = info.id
            var live: LiveTranscriber?
            let speechModels = BekitzurPaths.modelStore.usable([.hebrewSpeech, .englishSpeech])
            if Self.transcribesLive, speechModels, let app = Bundle.main.executableURL {
                let usual = usualLanguage
                let helper = HelperChunkTranscriber(
                    executable: app,
                    arguments: [Entry.liveTranscriptionArgument, LiveTranscriptionHelper.detect, usual.rawValue]
                )
                live = LiveTranscriber(
                    language: usual,
                    chunks: helper,
                    tracks: ConversationRecorder.Track.allCases.count,
                    onUpdate: { transcript in Task { @MainActor in AppModel.shared.transcribedLive(transcript, for: id) } },
                    onFailure: { Task { @MainActor in AppModel.shared.liveFailed(id) } }
                )
            }
            let meter = LevelMeter()
            let listener: ConversationRecorder.TrackListener = { [live] track, samples, sampleRate in
                meter.receive(samples, track: track)
                live?.receive(samples, sampleRate: sampleRate, track: track.rawValue)
            }
            let recorder = ConversationRecorder()
            do {
                try recorder.start(in: library.folder(for: info.id), microphone: microphoneForRecording(), listener: listener) { event in
                    Task { @MainActor in AppModel.shared.microphoneChanged(event, in: id) }
                }
                AppLog.write("\(info.id): recording \(recordingMicrophone?.name ?? "the Mac's default microphone")")
            } catch {
                live?.cancel()
                try? library.delete(info.id)
                throw error
            }
            self.recorder = recorder
            recordingActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a Conversation")
            liveTranscriber = live
            recordingID = info.id
            recordingStartedAt = info.startedAt
            conversations = library.all()
            selection = info.id
            startMetering(meter, since: info.startedAt)
            if showsPill { pill.show() }
            // A system hot key takes its keys from every other app, so it's Bekitzur's only while there's a note to take.
            quickNoteKey.register(quickNoteShortcut)
            AppLog.write("\(info.id): recording started")
            if !speechModels {
                liveStopped.insert(info.id)
                AppLog.write("\(info.id): no live Transcript, since the speech models aren't downloaded")
            }
            checkCall()
        } catch {
            AppLog.write("Recording not started: \(error)")
            alert = String(localized: "Couldn't start recording: \(error.localizedDescription)")
        }
    }

    /// - Parameter opening: Opens the Conversation in the window, where its processing shows; off when the call ending
    ///   stopped it, which a notification says instead of taking over the screen.
    func stopRecording(opening: Bool = true) {
        guard let id = recordingID, let recorder else { return }
        let reports = recorder.stop()
        endRecordingActivity()
        let seconds = Date().timeIntervalSince(recordingStartedAt ?? Date())
        AppLog.write("\(id): recording stopped after \(Int(seconds)) s")
        log(reports, for: id, recorded: seconds)
        self.recorder = nil
        recordingID = nil
        recordingStartedAt = nil
        recordingCall = nil
        stopMetering()
        checkCall()
        let live = liveTranscriber
        liveTranscriber = nil
        update(id) {
            $0.endedAt = Date()
            $0.status = .processing
            $0.step = live == nil ? "Waiting" : "Finishing the live Transcript"
        }
        if opening { showMainWindow(selecting: id) }
        Task {
            if let live { await finishLive(live, for: id) }
            enqueue(id)
        }
    }

    private func endRecordingActivity() {
        if let recordingActivity { ProcessInfo.processInfo.endActivity(recordingActivity) }
        recordingActivity = nil
    }

    static let silentMicrophoneNotification = "silent microphone"

    /// What happens to the recording's microphone, logged; while it sends nothing, the pill, the menu bar, the window, and
    /// a notification say so, for the user to switch microphones while there's still a meeting to record.
    private func microphoneChanged(_ event: MicrophoneRecorder.Event, in id: String) {
        guard id == recordingID else { return }
        let name = recordingMicrophone?.name
        switch event {
        case .started(let sampleRate, let channels):
            AppLog.write(String(format: "%@: the microphone runs on %@, at %.0f Hz, %d channel%@", id, name ?? "the Mac's default", sampleRate, channels, channels == 1 ? "" : "s"))
        case .gaveUp:
            AppLog.write("\(id): the microphone didn't settle after a change of device, so it couldn't start over")
        case .rebuilding(let seconds):
            AppLog.write(String(format: "%@: no audio from the microphone for %.0f s; starting it again from scratch", id, seconds))
        case .silent(let seconds):
            AppLog.write(String(format: "%@: still no audio from %@ after %.0f s", id, name ?? "the Mac's default", seconds))
            let shown = name ?? String(localized: "the microphone")
            silentMicrophone = shown
            notify(Self.silentMicrophoneNotification, title: String(localized: "Bekitzur can't hear your microphone"), body: String(localized: "No sound is coming from \(shown). Click to choose another microphone."))
        case .hearing(let seconds):
            AppLog.write(String(format: "%@: audio from the microphone again after %.0f s", id, seconds))
            silentMicrophone = nil
            withdrawNotification(Self.silentMicrophoneNotification)
        }
    }

    /// The levels and the time the pill and the menu bar show, a dozen times a second while recording.
    private func startMetering(_ meter: LevelMeter, since start: Date) {
        metering?.cancel()
        levels = RecordingLevels()
        recordingSeconds = 0
        metering = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, !Task.isCancelled else { return }
                let taken = meter.take()
                self.levels.add(microphone: taken.microphone, systemAudio: taken.systemAudio)
                let seconds = Int(Date().timeIntervalSince(start))
                if seconds != self.recordingSeconds { self.recordingSeconds = seconds }
            }
        }
    }

    private func stopMetering() {
        metering?.cancel()
        metering = nil
        levels = RecordingLevels()
        recordingSeconds = 0
        if silentMicrophone != nil {
            silentMicrophone = nil
            withdrawNotification(Self.silentMicrophoneNotification)
        }
        pill.hide()
        quickNote.close()
        quickNoteKey.unregister()
    }

    /// The app of the call being recorded, for the menu bar: the one that started it, or one on a call meanwhile.
    var recordedCall: String? {
        recordingCall ?? callWatch.call
    }

    /// A note at this moment, from the pill or any app; pressed again, it closes. Without a recording, there's nothing
    /// to note.
    func openQuickNote() {
        guard let startedAt = recordingStartedAt else {
            NSSound.beep()
            return
        }
        if quickNote.isOpen {
            quickNote.close()
        } else {
            quickNote.open(at: Date().timeIntervalSince(startedAt), below: pill.frame)
        }
    }

    /// Before the line being typed in the recording's notes, if there is one, so it stays last.
    func addQuickNote(_ text: String, at time: Double) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = recordingID, !words.isEmpty else { return }
        loadYourNotes(id)
        var notes = yourNotes[id] ?? []
        let note = UserNote(at: time, text: words)
        if let last = notes.last, last.words.isEmpty {
            notes.insert(note, at: notes.count - 1)
        } else {
            notes.append(note)
        }
        setYourNotes(notes, for: id)
    }

    /// How each track kept time: when its device started, and anything that went wrong on the way.
    /// - Parameter recorded: Seconds the recording went on, which a track that stopped early falls short of.
    private func log(_ reports: [ConversationRecorder.Track: TrackReport], for id: String, recorded: Double) {
        func beginning(of track: ConversationRecorder.Track) -> String {
            guard let report = reports[track], report.started else { return "never started" }
            return String(format: "started after %.0f ms", report.leadingSilence * 1000)
        }
        AppLog.write("\(id): tracks lined up; system audio \(beginning(of: .systemAudio)), the microphone \(beginning(of: .microphone))")
        for track in ConversationRecorder.Track.allCases {
            guard let report = reports[track] else { continue }
            var problems: [String] = []
            // A few seconds short is the devices starting and stopping.
            if report.started, recorded - report.seconds > 5 {
                problems.append("recorded only \(timestamp(report.seconds)) of \(timestamp(recorded))")
            }
            if report.gaps > 0 {
                var gaps = String(format: "lost audio %d times on the way, %.0f ms in all, kept in time with silence", report.gaps, report.gapSeconds * 1000)
                if report.lostSeconds > 0 { gaps += String(format: " (%.0f ms while writing fell behind)", report.lostSeconds * 1000) }
                problems.append(gaps)
            }
            if report.overloads > 0 { problems.append("Core Audio was late \(report.overloads) times") }
            if report.restarts > 0 { problems.append("started over \(report.restarts) times after a change of device") }
            if report.failedWrites > 0 { problems.append("\(report.failedWrites) blocks couldn't be written") }
            guard !problems.isEmpty else { continue }
            AppLog.write("\(id): \(track == .microphone ? "the microphone" : "system audio") \(problems.joined(separator: "; "))")
        }
    }

    /// The helper process ended or a chunk couldn't be transcribed; the recording goes on, and its files are transcribed
    /// once it stops.
    private func liveFailed(_ id: String) {
        AppLog.write("\(id): live transcription stopped; the recording continues and will be transcribed from its files")
        liveStopped.insert(id)
    }

    /// Updates the live Transcript while recording; later updates are covered by `finishLive`. The first one has the
    /// language detected from the first speech.
    private func transcribedLive(_ transcript: Transcript, for id: String) {
        guard id == recordingID else { return }
        if liveTranscripts[id] == nil {
            AppLog.write("\(id): live Transcript started, in \(transcript.language.name)")
            update(id) { $0.language = transcript.language }
            lastLanguage = transcript.language
        }
        liveTranscripts[id] = transcript
        try? library.save(LiveTranscript(transcript: transcript, complete: false), for: id)
    }

    /// Transcribes what was recorded since the last chunk, so processing can start from the live Transcript.
    private func finishLive(_ live: LiveTranscriber, for id: String) async {
        let started = Date()
        guard let transcript = await live.finish() else {
            AppLog.write("\(id): live transcription failed; the recording will be transcribed from its files")
            return
        }
        liveTranscripts[id] = transcript
        try? library.save(LiveTranscript(transcript: transcript, complete: true), for: id)
        AppLog.write(String(format: "%@: live Transcript finished %.1f s after stopping, %d segments", id, Date().timeIntervalSince(started), transcript.segments.count))
    }

    // MARK: Call suggestions

    static let callNotification = "call"
    static let callEndedNotification = "call ended"
    static let recordingCallNotification = "recording call"

    private func watchCalls() {
        if suggestsCalls || recordsCallsAutomatically {
            if microphoneUsers == nil {
                microphoneUsers = MicrophoneUsers { [weak self] users in self?.microphoneUsersChanged(users) }
            }
            microphoneUsers?.start()
        } else {
            microphoneUsers?.stop()
            callCheck?.cancel()
            callWatch = CallWatch()
            offerRecording(nil)
            offerStopping(nil)
        }
    }

    private func microphoneUsersChanged(_ users: [String]) {
        AppLog.write(users.isEmpty ? "No other app is using the microphone" : "Using the microphone: \(users.joined(separator: ", "))")
        checkCall()
    }

    /// Offers to record a call, or to stop after one, when the apps using the microphone change, when recording starts or
    /// stops, and when an offer falls due.
    private func checkCall() {
        guard suggestsCalls || recordsCallsAutomatically, let microphoneUsers else { return }
        switch callWatch.update(using: microphoneUsers.bundleIDs, recording: isRecording, now: Date()) {
        case .record(let app):
            if recordsCallsAutomatically { recordCall(in: app) } else { offerRecording(app) }
        case .stop(let app):
            if recordingCall != nil { stopRecordingCall(in: app) } else if suggestsCalls { offerStopping(app) }
        case nil: break
        }
        if callToRecord != nil, isRecording || callWatch.call == nil { offerRecording(nil) }
        if endedCall != nil, !isRecording || callWatch.call != nil { offerStopping(nil) }
        callCheck?.cancel()
        guard let due = callWatch.nextCheck else { return }
        callCheck = Task {
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            checkCall()
        }
    }

    /// Records a call that started, as the user chose in Settings; it stops once the call is over.
    private func recordCall(in app: String) {
        guard !isRecording, voiceSample.isFinished else { return }
        Task {
            await startRecording(automatically: true)
            guard isRecording else { return }
            recordingCall = app
            AppLog.write("Started recording the call in \(app) on its own")
            notify(Self.recordingCallNotification, title: String(localized: "Recording your call"), body: String(localized: "\(app) started using the microphone. Bekitzur stops recording when the call ends."))
        }
    }

    private func stopRecordingCall(in app: String) {
        guard let id = recordingID else { return }
        AppLog.write("Stopped recording on its own, since the call in \(app) ended")
        withdrawNotification(Self.recordingCallNotification)
        stopRecording(opening: false)
        notify(id, title: String(localized: "The call ended"), body: String(localized: "Bekitzur stopped recording the call in \(app) and is writing the Notes."))
    }

    private func offerRecording(_ app: String?) {
        callToRecord = app
        guard let app else { return withdrawNotification(Self.callNotification) }
        AppLog.write("Offered to record the call in \(app)")
        notify(Self.callNotification, title: String(localized: "Record this call?"), body: String(localized: "\(app) started using the microphone."))
    }

    private func offerStopping(_ app: String?) {
        endedCall = app
        guard let app else { return withdrawNotification(Self.callEndedNotification) }
        AppLog.write("Offered to stop recording, since the call in \(app) ended")
        notify(Self.callEndedNotification, title: String(localized: "Did the call end?"), body: String(localized: "\(app) stopped using the microphone. Stop recording and write Notes?"))
    }

    /// Shows how Bekitzur's notifications look, and logs how macOS shows them, which the app can't see otherwise.
    func sendTestNotification() {
        notify("test", title: String(localized: "Bekitzur's notifications work"), body: String(localized: "Offers to record a call will look like this."))
    }

    /// A notification with the actions of its category, registered at launch. What macOS does with it is logged, since
    /// one it doesn't show fails silently.
    private func notify(_ identifier: String, title: String, body: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = identifier
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                AppLog.write("Notification \"\(title)\" sent; \(await Self.notificationSettings())")
            } catch {
                AppLog.write("Notification \"\(title)\" not sent: \(error.localizedDescription); \(await Self.notificationSettings())")
            }
        }
    }

    /// How macOS shows Bekitzur's notifications, as System Settings → Notifications sets it.
    nonisolated static func notificationSettings() async -> String {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let authorization = switch settings.authorizationStatus {
        case .authorized: "allowed"
        case .denied: "not allowed"
        case .notDetermined: "not asked yet"
        case .provisional: "allowed quietly"
        case .ephemeral: "allowed for now"
        @unknown default: "unknown"
        }
        let style = switch settings.alertStyle {
        case .none: "no banners"
        case .banner: "banners"
        case .alert: "alerts"
        @unknown default: "unknown style"
        }
        let center = settings.notificationCenterSetting == .enabled ? "in Notification Center" : "not in Notification Center"
        return "notifications \(authorization), \(style), \(center)"
    }

    private func withdrawNotification(_ identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// Finishes the audio files so the Conversation is processed on the next launch.
    func stopRecordingForQuit() {
        guard let id = recordingID else { return }
        liveTranscriber?.cancel()
        liveTranscriber = nil
        let reports = recorder?.stop() ?? [:]
        endRecordingActivity()
        AppLog.write("\(id): recording stopped by quitting; it will be processed on the next launch")
        log(reports, for: id, recorded: Date().timeIntervalSince(recordingStartedAt ?? Date()))
        update(id) {
            $0.endedAt = Date()
            $0.status = .processing
        }
        recorder = nil
        recordingID = nil
        stopMetering()
    }

    // MARK: Removing Bekitzur

    /// The app was moved to the Trash, which leaves it running, and its data on this Mac: it stops, offers to move its
    /// data to the Trash too, and quits.
    func movedToTrash() {
        guard !removing else { return }
        removing = true
        AppLog.write("Moved to the Trash")
        let recording = recordingID != nil
        stopRecordingForQuit()
        finishRemoving(AppRemoval.ask(appInTrash: true, recording: recording) ?? .appOnly)
    }

    /// Delete Bekitzur… in Settings: moves the app to the Trash with as much of its data as the user chooses, and quits.
    func deleteApp() {
        guard !removing, let choice = AppRemoval.ask(appInTrash: false, recording: recordingID != nil) else { return }
        removing = true
        do {
            try FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)
        } catch {
            removing = false
            alert = String(localized: "Couldn't move Bekitzur to the Trash: \(error.localizedDescription)")
            return
        }
        AppLog.write("Moved to the Trash from Settings")
        stopRecordingForQuit()
        finishRemoving(choice)
    }

    /// The app is being moved to the Trash, which quitting needn't watch for.
    var isRemoving: Bool { removing }

    private func finishRemoving(_ choice: AppRemoval.Choice) {
        guard choice != .appOnly else { return NSApp.terminate(nil) }
        modelTask?.cancel()
        separation?.cancel()
        AppRemoval.moveToTrashSayingWhatFailed(choice)
        // Quitting writes to the log and the settings, which would come back after going to the Trash.
        if choice == .everything { exit(0) }
        NSApp.terminate(nil)
    }

    // MARK: Processing

    /// Writes the Notes again from the same Transcript, so words marked in it stay marked.
    func writeNotesAgain(_ id: String) {
        dropSeparation(id)
        keepTranscript.insert(id)
        reprocess(id)
    }

    /// Writes the Notes again from the Transcript with the user's fixes, without processing the audio again.
    func updateNotes(_ id: String) {
        notesOnly.insert(id)
        reprocess(id)
    }

    /// The user has fixed the Transcript since its Notes were written.
    func fixedSinceNotes(_ id: String) -> Bool {
        guard let result = results[id] else { return false }
        return (flags[id]?.fixes ?? []) != (result.notesFixes ?? [])
    }

    /// The user has changed their notes since the Notes were written with them; not known until the notes are loaded.
    func changedYourNotesSinceNotes(_ id: String) -> Bool {
        guard let result = results[id], let notes = yourNotes[id] else { return false }
        return UserNote.changed(notes, since: result.notesYourNotes ?? [])
    }

    /// The user has fixed the Transcript or changed their notes since its Notes were written, or separating people who
    /// talked at once has changed lines they cite.
    func notesAreBehind(_ id: String) -> Bool {
        fixedSinceNotes(id) || changedYourNotesSinceNotes(id) || results[id]?.separationChangedNotes == true
    }

    /// Transcribes the Recording again, in `language`, or detecting it when nil. Marks on the old Transcript's words are
    /// dropped, since its words are gone.
    func transcribeAgain(_ id: String, language: ConversationLanguage?) {
        dropSeparation(id)
        library.deleteFlags(for: id)
        flags[id] = nil
        liveTranscripts[id] = nil
        update(id) { $0.language = language }
        reprocess(id)
    }

    private func reprocess(_ id: String) {
        update(id) {
            $0.status = .processing
            $0.step = "Waiting"
            $0.error = nil
        }
        enqueue(id)
    }

    /// Separates Speakers again, for as many people as the user says spoke (nil to let separation decide), then
    /// writes the Notes again. The Transcript is kept.
    func separateSpeakersAgain(_ id: String, people: Int?) {
        dropSeparation(id)
        update(id) {
            $0.people = people
            $0.status = .processing
            $0.step = "Waiting"
            $0.error = nil
        }
        keepTranscript.insert(id)
        enqueue(id)
    }

    // MARK: Separating people who talk at once

    /// After the Notes are written, separates the people who talked at once, if the model is downloaded; the
    /// Conversation is ready meanwhile.
    private func separateLater(_ id: String) {
        guard BekitzurPaths.voiceSeparation != nil else { return }
        update(id) { $0.separating = true }
        if !separationWaiting.contains(id) { separationWaiting.append(id) }
        separateNext()
    }

    /// Separates the next Conversation waiting, while nothing is recorded or processed, which come first.
    private func separateNext() {
        guard separatingID == nil, processingID == nil, waiting.isEmpty, recordingID == nil, !separationWaiting.isEmpty else { return }
        guard let model = BekitzurPaths.voiceSeparation else {
            for id in separationWaiting { update(id) { $0.separating = nil } }
            separationWaiting = []
            return
        }
        let id = separationWaiting.removeFirst()
        guard let info = conversations.first(where: { $0.id == id }), info.separating == true, info.status == .unreviewed || info.status == .reviewed,
              let result = results[id] ?? library.result(for: id) else { return separateNext() }
        separatingID = id
        let tracks = library.audioTracks(for: id), folder = library.folder(for: id)
        let started = Date()
        AppLog.write("\(id): separating people who talked at once")
        separation = Task {
            var found: OverlapSeparation.Separated?
            var failed = false
            do {
                found = try await Self.separate(tracks: tracks, folder: folder, info: info, result: result, model: model)
            } catch {
                failed = true
                if !(error is CancellationError) { AppLog.write("\(id): separating people who talked at once failed: \(error)") }
            }
            separatingID = nil
            separation = nil
            if separationDropped.remove(id) == nil {
                if failed {
                    update(id) { $0.separating = nil }
                } else {
                    foundSeparation(found, for: id, after: started)
                }
            }
            separateNext()
        }
    }

    /// Keeps what separating found, to merge when the Transcript isn't on screen; with nothing to change, it's done.
    private func foundSeparation(_ found: OverlapSeparation.Separated?, for id: String, after started: Date) {
        let seconds = Date().timeIntervalSince(started)
        guard let found, let result = results[id] ?? library.result(for: id) else {
            AppLog.write(String(format: "%@: no one talked at once (%.0f s)", id, seconds))
            update(id) { $0.separating = nil }
            return
        }
        let merged = OverlapSeparation.merge(found, into: result.transcript, flags: flags[id] ?? library.flags(for: id), names: Self.names(in: result),
                                             together: result.together ?? [])
        guard merged.moved + merged.added > 0 else {
            AppLog.write(String(format: "%@: separating people who talked at once changed nothing (%.0f s)", id, seconds))
            update(id) { $0.separating = nil }
            return
        }
        AppLog.write(String(format: "%@: found what people said at once in %d places (%.0f s)", id, merged.places, seconds))
        separationsFound[id] = (found, merged.places)
        mergeSeparationWhenFree(id)
    }

    /// Merges what separating found, unless the Transcript is on screen, which waits for Show or for leaving it, or the
    /// Conversation is being processed, which waits for that.
    private func mergeSeparationWhenFree(_ id: String) {
        guard separationsFound[id] != nil, transcriptOnScreen != id, processingID != id, !waiting.contains(id) else { return }
        mergeSeparation(id)
    }

    /// Merges what separating found into the Transcript as it is now, leaving what the user fixed as it is. When that
    /// changes a line the Notes cite, they're behind.
    func mergeSeparation(_ id: String) {
        guard let found = separationsFound.removeValue(forKey: id), var result = results[id] ?? library.result(for: id) else { return }
        let merged = OverlapSeparation.merge(found.separated, into: result.transcript, flags: flags[id] ?? library.flags(for: id), names: Self.names(in: result),
                                             together: result.together ?? [])
        result.transcript = merged.transcript
        let behind = OverlapSeparation.changesSources(merged, of: result)
        if behind { result.separationChangedNotes = true }
        do {
            try library.save(result, for: id)
        } catch {
            alert = String(localized: "Couldn't save what people said at once: \(error.localizedDescription)")
            return
        }
        results[id] = result
        update(id) { $0.separating = nil }
        let cited = behind ? ", in lines the Notes cite" : ""
        AppLog.write("\(id): merged what people said at once in \(merged.places) places: \(merged.moved) words given to another Speaker, \(merged.added) added\(cited)")
    }

    /// What separating found, or is finding, no longer fits the Conversation, which is processed again or deleted.
    private func dropSeparation(_ id: String) {
        separationWaiting.removeAll { $0 == id }
        separationsFound[id] = nil
        update(id) { $0.separating = nil }
        if separatingID == id {
            separationDropped.insert(id)
            separation?.cancel()
        }
    }

    /// The Conversation's Transcript came on screen: what separating finds for it waits for Show meanwhile.
    func transcriptAppeared(_ id: String) {
        transcriptOnScreen = id
    }

    /// The Transcript went off screen, so what separating found for it can be merged.
    func transcriptDisappeared(_ id: String) {
        if transcriptOnScreen == id { transcriptOnScreen = nil }
        mergeSeparationWhenFree(id)
    }

    /// The name each Speaker label shows as.
    private static func names(in result: ProcessedConversation) -> [String: String] {
        Dictionary(result.speakers.map { ($0.label, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    private func enqueue(_ id: String) {
        if !waiting.contains(id) { waiting.append(id) }
        processNext()
    }

    private func processNext() {
        guard processingID == nil, !waiting.isEmpty else { return }
        guard BekitzurPaths.modelStore.usable(ModelFile.required) else {
            for id in waiting { update(id) { $0.step = "Waiting for the models" } }
            return
        }
        let id = waiting.removeFirst()
        guard let info = conversations.first(where: { $0.id == id }) else { return processNext() }
        processingID = id
        update(id) {
            $0.status = .processing
            $0.step = "Starting"
            $0.error = nil
            $0.warning = nil
        }
        let folder = library.folder(for: id)
        let started = Date()
        let existing = results[id] ?? library.result(for: id)
        let notesOnly = self.notesOnly.remove(id) != nil ? existing : nil
        let kept = keepTranscript.remove(id) != nil ? existing?.transcript : nil
        let saved = library.liveTranscript(for: id).flatMap { info.language == nil || $0.transcript.language == info.language ? $0 : nil }
        // A live Transcript finished after the recording stopped saves transcribing the files; an unfinished one is only
        // used if the files can't be read.
        let live = kept == nil && notesOnly == nil && saved?.complete == true ? saved?.transcript : nil
        let salvage = notesOnly == nil ? saved?.transcript : nil
        let transcript = kept ?? live
        let flags = self.flags[id] ?? library.flags(for: id)
        let how = notesOnly != nil ? "Notes only" : kept != nil ? "same Transcript" : live != nil ? "live Transcript" : "new Transcript"
        let notesLanguage = self.notesLanguage
        AppLog.write("\(id): processing (\(info.language?.name ?? "language to detect")\(info.people.map { ", \($0) people" } ?? ""), \(how), \(flags.fixes.count) fixes, Notes in \(notesLanguage.name))")
        let assistant = self.assistant
        let library = self.library
        let yourNotes: @Sendable () -> [UserNote] = { library.yourNotes(for: id) }
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = name.isEmpty ? nil : name
        let categoryStore = self.categoryStore
        let category = categories.of(info) != nil ? nil : CategoryChoice(
            names: { categoryStore.load().map(\.name) },
            suggested: newCategoryNames,
            language: namingLanguage
        ) { pick in
            Task { @MainActor in
                // Not which one: the log goes along when asking for help.
                let found = pick.category != nil ? "a category suggested" : pick.newCategory != nil ? "none fits; one to make suggested" : "none fits"
                AppLog.write("\(id): \(found)")
                AppModel.shared.suggestCategory(pick, for: id)
            }
        }
        Task {
            // The chat's copy of the language model goes first, once a reply it's writing is done: two copies don't fit
            // a 32 GB Mac.
            await assistant.unload(ifIdleFor: 0)
            do {
                var result: ProcessedConversation
                let warning: String?
                let measuredDelay: Double?
                let measuredDelays: [TrackDelay]?
                if let notesOnly {
                    result = try await Self.rewrite(
                        notesOnly,
                        flags: flags,
                        date: info.startedAt,
                        language: notesOnly.transcript.language,
                        notesLanguage: notesLanguage,
                        yourNotes: yourNotes,
                        user: user,
                        category: category
                    ) { step in
                        Task { @MainActor in
                            AppModel.shared.update(id) { if $0.status == .processing { $0.step = step.rawValue } }
                        }
                    }
                    warning = info.warning
                    measuredDelay = nil
                    measuredDelays = nil
                } else {
                    (result, warning, measuredDelay, measuredDelays) = try await Self.run(
                        folder: folder,
                        date: info.startedAt,
                        language: info.language,
                        notesLanguage: notesLanguage,
                        assumed: usualLanguage,
                        people: info.people,
                        microphoneDelay: info.microphoneDelay,
                        // Transcribed again, a call lined up with someone in the room is lined up anew; a Transcript
                        // that's kept has its times by the delays it was made with.
                        systemAudioDelays: kept == nil && TrackDelay.followedTheRoom(info.systemAudioDelays ?? []) ? nil : info.systemAudioDelays,
                        transcript: transcript,
                        givenIsLive: kept == nil && live != nil,
                        salvage: salvage,
                        flags: flags,
                        yourNotes: yourNotes,
                        user: user,
                        category: category
                    ) { step in
                        AppLog.write(String(format: "%@: %@ (%.0f s)", id, step.rawValue, Date().timeIntervalSince(started)))
                        Task { @MainActor in
                            AppModel.shared.update(id) { if $0.status == .processing { $0.step = step.rawValue } }
                        }
                    }
                }
                let current = conversations.first { $0.id == id }
                if current?.renamed == true, let title = current?.title { result.notes.title = title }
                try library.save(result, for: id)
                library.deleteLiveTranscript(for: id)
                liveTranscripts[id] = nil
                liveStopped.remove(id)
                results[id] = result
                let language = result.transcript.language
                update(id) {
                    $0.status = .unreviewed
                    $0.step = nil
                    if $0.renamed != true { $0.title = result.notes.title }
                    $0.warning = warning
                    $0.language = language
                    if let measuredDelay { $0.microphoneDelay = measuredDelay }
                    if let measuredDelays { $0.systemAudioDelays = measuredDelays }
                }
                if info.language == nil { lastLanguage = language }
                if let measuredDelay { AppLog.write(String(format: "%@: microphone track lined up, played %.0f ms later", id, measuredDelay * 1000)) }
                if let measuredDelays { AppLog.write("\(id): \(Self.describe(measuredDelays))") }
                if notesOnly == nil, let tracks = ClearestTrack.description(of: result) { AppLog.write("\(id): \(tracks)") }
                let notes = result.notes
                AppLog.write(String(
                    format: "%@: Notes ready after %.0f s: %@, %d Speakers, %d Decisions, %d Action Items, %d Open Questions",
                    id, Date().timeIntervalSince(started), language.name, result.speakers.count, notes.decisions.count, notes.actionItems.count, notes.openQuestions.count
                ))
                if let warning { AppLog.write("\(id): warning: \(warning)") }
                notifyNotesReady(id: id, title: result.notes.title)
                if notesOnly == nil { separateLater(id) }
            } catch {
                AppLog.write("\(id): failed after \(Int(Date().timeIntervalSince(started))) s: \(error)")
                update(id) {
                    $0.status = .failed
                    $0.step = nil
                    $0.error = error.localizedDescription
                }
            }
            processingID = nil
            mergeSeparationWhenFree(id)
            processNext()
            separateNext()
        }
    }

    @concurrent
    private nonisolated static func rewrite(
        _ result: ProcessedConversation,
        flags: TranscriptFlags,
        date: Date,
        language: ConversationLanguage,
        notesLanguage: ConversationLanguage,
        yourNotes: @escaping @Sendable () -> [UserNote],
        user: String?,
        category: CategoryChoice?,
        progress: @escaping @Sendable (ProcessingStep) -> Void
    ) async throws -> ProcessedConversation {
        try ConversationProcessor.rewriteNotes(
            result,
            flags: flags,
            vocabulary: VocabularyStore(url: BekitzurPaths.vocabulary).load(),
            date: date,
            language: language,
            notesLanguage: notesLanguage,
            progress: progress,
            yourNotes: yourNotes,
            user: user,
            category: category
        )
    }

    /// Processes every audio file in the Conversation's folder: the two recorded tracks, or an imported recording.
    /// - Parameters:
    ///   - language: Nil to detect it.
    ///   - assumed: The language for a Recording without speech to detect it from.
    ///   - microphoneDelay: How much later to play the microphone track; measured here when nil, and returned.
    ///   - systemAudioDelays: How much later to play the system audio track along a call; measured here when nil, and
    ///     returned.
    ///   - transcript: A Transcript already made, used if it's in `language`.
    ///   - givenIsLive: `transcript` is the live Transcript, from both tracks summed, which a call doesn't use.
    ///   - salvage: A live Transcript to write the Notes from if the audio can't be read, as when the app quit before it
    ///     finished the files.
    @concurrent
    private nonisolated static func run(
        folder: URL,
        date: Date,
        language: ConversationLanguage?,
        notesLanguage: ConversationLanguage,
        assumed: ConversationLanguage,
        people: Int?,
        microphoneDelay: Double?,
        systemAudioDelays: [TrackDelay]?,
        transcript given: Transcript?,
        givenIsLive: Bool,
        salvage: Transcript?,
        flags: TranscriptFlags,
        yourNotes: @escaping @Sendable () -> [UserNote],
        user: String?,
        category: CategoryChoice?,
        progress: @escaping @Sendable (ProcessingStep) -> Void
    ) async throws -> (result: ProcessedConversation, warning: String?, measuredDelay: Double?, measuredDelays: [TrackDelay]?) {
        for track in RecordingFiles.unfinished(in: folder) {
            do {
                try RecordingFiles.finish(track)
            } catch {
                AppLog.write("\(folder.lastPathComponent): \(track.lastPathComponent) stays as recorded: \(error)")
            }
        }
        let tracks = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension != "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let audio: MixedAudio
        do {
            audio = try ConversationProcessor.loadMixed(tracks)
        } catch {
            guard let salvage, !salvage.segments.isEmpty else { throw error }
            let result = try ConversationProcessor.rewriteNotes(
                ProcessedConversation(transcript: salvage, speakers: [], turns: [], notes: Notes()),
                flags: flags,
                vocabulary: VocabularyStore(url: BekitzurPaths.vocabulary).load(),
                date: date,
                language: salvage.language,
                notesLanguage: notesLanguage,
                progress: progress,
                yourNotes: yourNotes,
                user: user,
                category: category
            )
            let minutes = Int(((salvage.segments.last?.end ?? 0) / 60).rounded(.up))
            return (result, NotesWarning.liveTranscriptOnly(minutes: minutes).saved, nil, nil)
        }
        let unreadable = Set(audio.unreadableTracks.map { $0.deletingPathExtension().lastPathComponent })
        if !unreadable.isEmpty {
            AppLog.write("\(folder.lastPathComponent): processing without \(audio.unreadableTracks.map(\.lastPathComponent).joined(separator: ", ")), which couldn't be read")
        }
        let prepared = Self.prepared(audio, microphoneDelay: microphoneDelay, systemAudioDelays: systemAudioDelays)
        let samples = prepared.samples, call = prepared.call
        // A call's tracks are transcribed each on its own, so two people talking at once both make it into the
        // Transcript; the live Transcript, from both tracks summed, doesn't do for a call.
        var eachTrack: CallTracks?
        if let tracks = call, try await SpeakerSeparation.isCall(system: tracks.system) { eachTrack = tracks }
        let transcript: Transcript
        if let given, language == nil || given.language == language, !(givenIsLive && eachTrack != nil) {
            transcript = given
        } else if let tracks = eachTrack {
            progress(.transcribing)
            let system = try await transcribeInHelper(tracks.system, language: language ?? given?.language, assumed: assumed)
            let microphone = try await transcribeInHelper(tracks.microphone, language: system.language, assumed: assumed)
            let speech = await ConversationProcessor.microphoneSpeech(prepared.microphoneSpeech, in: tracks.microphone)
            transcript = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: speech, roomLead: tracks.roomLead)
        } else {
            progress(.transcribing)
            transcript = try await transcribeInHelper(samples, language: language, assumed: assumed)
        }
        let voiceprints = (try? VoiceprintStore(url: BekitzurPaths.voiceprints).load()) ?? []
        let result = try await ConversationProcessor.process(
            samples,
            date: date,
            language: transcript.language,
            notesLanguage: notesLanguage,
            voiceprints: voiceprints,
            people: people,
            call: call,
            transcript: transcript,
            flags: flags,
            vocabulary: VocabularyStore(url: BekitzurPaths.vocabulary).load(),
            progress: progress,
            yourNotes: yourNotes,
            user: user,
            category: category
        )
        let silent = Set(audio.silentTracks.map { $0.deletingPathExtension().lastPathComponent })
        var warning: NotesWarning?
        if unreadable.contains(ConversationRecorder.Track.systemAudio.name) {
            warning = .callUnreadable
        } else if unreadable.contains(ConversationRecorder.Track.microphone.name) {
            warning = .microphoneUnreadable
        } else if silent.contains(ConversationRecorder.Track.systemAudio.name), SystemAudioRecorder.access != .granted {
            // With the permission, silent system audio means nothing played, as in a room.
            warning = .noComputerAudio
        } else if silent.contains(ConversationRecorder.Track.microphone.name) {
            warning = .silentMicrophone
        }
        return (result, warning?.saved, prepared.measuredDelay, prepared.measuredDelays)
    }

    /// The Recording's audio as processing uses it: a call's two tracks lined up, measuring by how much when that isn't
    /// known yet, with the speakers' copy of the call taken out of the microphone.
    private nonisolated static func prepared(_ audio: MixedAudio, microphoneDelay: Double?, systemAudioDelays: [TrackDelay]?)
        -> (samples: [Float], call: CallTracks?, measuredDelay: Double?, measuredDelays: [TrackDelay]?, microphoneSpeech: [ClosedRange<Double>]) {
        let byName = Dictionary(audio.tracks.map { ($0.key.deletingPathExtension().lastPathComponent, $0.value) }, uniquingKeysWith: { first, _ in first })
        var call = byName[ConversationRecorder.Track.microphone.name].flatMap { microphone in
            byName[ConversationRecorder.Track.systemAudio.name].map { CallTracks(microphone: microphone, system: $0) }
        }
        var samples = audio.samples
        var measuredDelay: Double?
        if let tracks = call {
            let delay: Double
            if let microphoneDelay {
                delay = microphoneDelay
            } else {
                delay = tracks.measuredMicrophoneDelay ?? 0
                measuredDelay = delay
            }
            if delay > 0 {
                let lined = tracks.delayingMicrophone(by: delay)
                call = lined.tracks
                samples = lined.mixed
            }
        }
        var measuredDelays: [TrackDelay]?
        if let tracks = call {
            let delays = systemAudioDelays ?? tracks.measuredSystemAudioDelays
            if systemAudioDelays == nil { measuredDelays = delays }
            if !delays.isEmpty {
                let lined = tracks.placingSystemAudio(by: delays)
                call = lined.tracks
                samples = lined.mixed
            }
        }
        var microphoneSpeech: [ClosedRange<Double>] = []
        if let tracks = call {
            let cleaned = tracks.removingEcho()
            call = cleaned.tracks
            samples = cleaned.mixed
            microphoneSpeech = cleaned.microphoneSpeech
        }
        return (samples, call, measuredDelay, measuredDelays, microphoneSpeech)
    }

    /// What separating the people who talked at once finds in a processed Conversation: its audio as processing had
    /// it, lined up by the delays measured then, and its Speakers.
    @concurrent
    private nonisolated static func separate(
        tracks: [URL],
        folder: URL,
        info: ConversationInfo,
        result: ProcessedConversation,
        model: (package: URL, compiled: URL)
    ) async throws -> OverlapSeparation.Separated? {
        let audio = prepared(try ConversationProcessor.loadMixed(tracks), microphoneDelay: info.microphoneDelay, systemAudioDelays: info.systemAudioDelays)
        return try await OverlapSeparation.find(
            in: audio.samples,
            call: audio.call,
            people: info.people,
            speakers: result.speakers,
            language: result.transcript.language,
            resources: OverlapSeparation.Resources(
                package: model.package,
                compiled: model.compiled,
                transcribe: { samples, language in try await transcribeInHelper(samples, language: language, assumed: language) },
                log: { AppLog.write("\(folder.lastPathComponent): \($0)") }
            )
        )
    }

    /// Transcribes a whole Recording as live transcription does, in the helper process: a crash in whisper.cpp then fails
    /// this Conversation instead of the app, and the app's every launch after it, since unfinished Conversations resume.
    /// - Parameters:
    ///   - language: Nil to detect it.
    ///   - assumed: The language for a Recording without speech to detect it from, and for one that ends before
    ///     detection is sure.
    private nonisolated static func transcribeInHelper(_ samples: [Float], language: ConversationLanguage?, assumed: ConversationLanguage) async throws -> Transcript {
        guard let app = Bundle.main.executableURL else { throw ProcessingError.transcriptionStopped }
        let helper = HelperChunkTranscriber(
            executable: app,
            arguments: [Entry.liveTranscriptionArgument, language?.rawValue ?? LiveTranscriptionHelper.detect, assumed.rawValue]
        )
        let live = LiveTranscriber(language: language ?? assumed, chunks: helper, tracks: 1) { _ in }
        samples.withUnsafeBufferPointer { buffer in
            let minute = 60 * 16_000
            for start in stride(from: 0, to: buffer.count, by: minute) {
                live.receive(UnsafeBufferPointer(rebasing: buffer[start..<min(start + minute, buffer.count)]), sampleRate: 16_000, track: 0)
            }
        }
        guard let transcript = await live.finish() else { throw ProcessingError.transcriptionStopped }
        return transcript
    }

    // MARK: Importing

    /// A Conversation exported from Bekitzur (`ConversationLibrary.export`).
    static let conversationType = UTType(filenameExtension: ConversationLibrary.fileExtension, conformingTo: .zip) ?? .zip

    /// Asks for recordings to import, with how many people spoke in them, or Conversations exported from Bekitzur.
    func chooseRecordingsToImport() async {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import")
        panel.message = String(localized: "Choose recordings, or Conversations exported from Bekitzur.")
        panel.prompt = String(localized: "Import")
        panel.allowedContentTypes = [.audio, Self.conversationType, .zip, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let people = NSPopUpButton()
        people.addItems(withTitles: Self.peopleChoices.map(Self.peopleTitle))
        let accessory = NSStackView(views: [NSTextField(labelWithString: String(localized: "People who spoke:")), people])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        NSApp.activate()
        guard await panel.begin() == .OK else { return }
        await importRecordings(panel.urls, people: Self.peopleChoices[people.indexOfSelectedItem])
    }

    /// "Let Bekitzur decide", then 2 to 8 people.
    static let peopleChoices: [Int?] = [nil] + Array(2...8)

    static func peopleTitle(_ people: Int?) -> String {
        people.map { String(localized: "\($0) people") } ?? String(localized: "Let Bekitzur decide")
    }

    /// Copies recordings into new Conversations and processes them, and adds Conversations exported from Bekitzur as
    /// they are. A Conversation is dated from the recording's metadata when it has a date, since due dates like
    /// "tomorrow" are counted from it, and from the file otherwise.
    func importRecordings(_ urls: [URL], people: Int? = nil) async {
        let exported = urls.filter(Self.isExportedConversation)
        for url in exported { await importConversations(from: url) }
        for url in urls where !exported.contains(url) {
            do {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                let recorded = try? await asset.load(.creationDate)?.load(.dateValue)
                let fileDate = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
                let startedAt = recorded ?? fileDate ?? Date()
                var info = try library.create(startedAt: startedAt)
                let copy = library.folder(for: info.id).appending(path: "recording.\(url.pathExtension.lowercased())")
                do {
                    try FileManager.default.copyItem(at: url, to: copy)
                } catch {
                    try? library.delete(info.id)
                    throw error
                }
                info.endedAt = startedAt.addingTimeInterval(duration.isFinite ? duration : 0)
                info.people = people
                info.status = .processing
                info.step = "Waiting"
                info.title = url.deletingPathExtension().lastPathComponent
                try library.save(info)
                conversations = library.all()
                selection = info.id
                AppLog.write("\(info.id): imported \(url.lastPathComponent) (\(Int(duration)) s, dated \(recorded == nil ? "from the file" : "from its metadata"))")
                enqueue(info.id)
            } catch {
                AppLog.write("Import of \(url.lastPathComponent) failed: \(error)")
                alert = String(localized: "Couldn't import \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// A Conversation's file, a zip of Conversation folders, or a folder.
    private static func isExportedConversation(_ url: URL) -> Bool {
        ["bekitzur", "zip"].contains(url.pathExtension.lowercased()) || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Adds the Conversations in an exported file or folder as they are, and processes one that was recording or
    /// processing when it was exported.
    private func importConversations(from url: URL) async {
        let library = self.library
        do {
            let imported = try await Task.detached { try library.importConversations(from: url) }.value
            conversations = library.all()
            for info in imported {
                AppLog.write("\(info.id): imported from \(url.lastPathComponent)")
                if info.status == .recording || info.status == .processing {
                    update(info.id) {
                        $0.status = .processing
                        $0.step = "Waiting"
                    }
                    enqueue(info.id)
                }
            }
            if let last = imported.last { selection = last.id }
            indexConversations()
        } catch {
            AppLog.write("Import of \(url.lastPathComponent) failed: \(error)")
            alert = String(localized: "Couldn't import \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Asks where to save a Conversation as one file, to give to someone with Bekitzur, who opens it to import it.
    func export(_ id: String) async {
        guard let info = conversations.first(where: { $0.id == id }), info.status != .recording, info.status != .processing else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Conversation")
        panel.message = String(localized: "Someone with Bekitzur can open this file to add the Conversation, with its recording, Transcript, Speakers, and Notes.")
        panel.prompt = String(localized: "Export")
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "\(Self.fileName(info.displayTitle)) \(day.string(from: info.startedAt)).\(ConversationLibrary.fileExtension)"
        panel.allowedContentTypes = [Self.conversationType]
        NSApp.activate()
        guard await panel.begin() == .OK, let url = panel.url else { return }
        let library = self.library
        do {
            try await Task.detached { try library.export(id, to: url) }.value
            AppLog.write("\(id): exported")
        } catch {
            AppLog.write("\(id): export failed: \(error)")
            alert = String(localized: "Couldn't export the Conversation: \(error.localizedDescription)")
        }
    }

    /// Opens an Action Item with a due day as an event in whichever app opens calendar files, where the user adds it.
    func addToCalendar(_ item: ActionItem, in id: String) {
        guard let info = conversations.first(where: { $0.id == id }),
              let event = CalendarEvent(item, conversationID: id, conversationTitle: info.displayTitle, conversationDate: info.startedAt) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Bekitzur calendar events", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appending(path: "\(Self.fileName(item.text)).ics")
            try Data(event.ics().utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            guard NSWorkspace.shared.open(file) else {
                alert = String(localized: "No app on this Mac opens calendar files.")
                return
            }
            AppLog.write("\(id): an Action Item went to the calendar app")
        } catch {
            alert = String(localized: "Couldn't make the calendar event: \(error.localizedDescription)")
        }
    }

    /// A title as a file name: without the slashes and colons Finder can't show, and not too long.
    private static func fileName(_ title: String) -> String {
        String(title.map { "/:".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func notifyNotesReady(id: String, title: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            await refreshPermissions()
            guard allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Notes ready")
            content.body = title
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    // MARK: Categories

    /// A new category, under a name none has, saved at once for the user to rename.
    @discardableResult
    func addCategory(named name: String? = nil) -> ConversationCategory {
        let category = ConversationCategory(name: categories.freeName(name ?? String(localized: "New Category")), color: categories.nextColor)
        categories.append(category)
        saveCategories()
        return category
    }

    /// Leaves the name as it is when it's empty or another category has it.
    func renameCategory(_ id: UUID, to name: String) {
        guard let index = categories.firstIndex(where: { $0.id == id }), let name = categories.usableName(name, renaming: id) else { return }
        categories[index].name = name
        saveCategories()
    }

    func setColor(_ color: CategoryColor, of id: UUID) {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[index].color = color
        saveCategories()
    }

    /// Its Conversations stay, without a category.
    func deleteCategory(_ id: UUID) {
        categories.removeAll { $0.id == id }
        saveCategories()
        for info in conversations where info.category == id {
            update(info.id) {
                $0.category = nil
                $0.categorySuggested = nil
            }
        }
        if categoryFilter == .category(id) { categoryFilter = .all }
    }

    private func saveCategories() {
        do {
            try categoryStore.save(categories)
        } catch {
            alert = String(localized: "Couldn't save the categories: \(error.localizedDescription)")
        }
        adoptNewCategories()
    }

    /// A category made under a name Bekitzur suggested making, however it was made, is suggested for the Conversations it
    /// was suggested for.
    private func adoptNewCategories() {
        for info in conversations where categories.of(info) == nil {
            guard let name = info.newCategory, let category = categories.named(name) else { continue }
            update(info.id) {
                $0.category = category.id
                $0.categorySuggested = true
                $0.newCategory = nil
            }
        }
    }

    func category(of info: ConversationInfo) -> ConversationCategory? {
        categories.of(info)
    }

    /// The Conversations in what the categories column picked, which the People menu and search narrow.
    var conversationsInCategory: [ConversationInfo] {
        categoryFilter == .all ? conversations : conversations.filter { categoryFilter.matches($0, among: categories) }
    }

    /// The user's choice, which is no longer a suggestion; nil for none, which also turns down a category to make.
    func setCategory(_ id: UUID?, of conversation: String) {
        update(conversation) {
            $0.category = id
            $0.categorySuggested = nil
            $0.newCategory = nil
        }
    }

    /// Makes the category Bekitzur suggested making for a Conversation, as the user's choice for it.
    func addNewCategory(of conversation: String) {
        guard let name = conversations.first(where: { $0.id == conversation })?.newCategory else { return }
        let category = categories.named(name) ?? addCategory(named: name)
        setCategory(category.id, of: conversation)
    }

    /// The categories Bekitzur suggests making, each once, for the next suggestions to give again where they fit.
    private var newCategoryNames: [String] {
        var names: [String] = []
        for info in conversations where categories.of(info) == nil {
            if let name = info.newCategory, !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                names.append(name)
            }
        }
        return names
    }

    /// The language the app is shown in, which the categories Bekitzur suggests are named in.
    private var namingLanguage: ConversationLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("he") == true ? .hebrew : .english
    }

    func keepCategory(of conversation: String) {
        update(conversation) { $0.categorySuggested = nil }
    }

    /// Bekitzur's pick, as a suggestion, for a Conversation still without a category, or the category it suggests making
    /// when none fits. Re-checking, it replaces a category that's still only a suggestion.
    private func suggestCategory(_ pick: CategoryPick, for id: String, rechecking: Bool = false) {
        guard let info = conversations.first(where: { $0.id == id }), awaitsCategory(info, rechecking: rechecking) else { return }
        // One made meanwhile under the name it suggests making is the user's now.
        let category = pick.category.flatMap { categories.named($0) } ?? pick.newCategory.flatMap { categories.named($0) }
        let names = newCategoryNames
        let newCategory = category != nil ? nil : pick.newCategory.map { name in
            names.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
        }
        let suggested: Bool? = category == nil ? nil : true
        guard info.category != category?.id || info.categorySuggested != suggested || info.newCategory != newCategory else { return }
        update(id) {
            $0.category = category?.id
            $0.categorySuggested = suggested
            $0.newCategory = newCategory
        }
    }

    /// Without a category or, re-checking once there are more categories, with only Bekitzur's suggestion.
    private func awaitsCategory(_ info: ConversationInfo, rechecking: Bool) -> Bool {
        categories.of(info) == nil || (rechecking && info.categorySuggested == true)
    }

    private func awaitingCategory(rechecking: Bool) -> [ConversationInfo] {
        conversations.filter { ($0.status == .unreviewed || $0.status == .reviewed) && awaitsCategory($0, rechecking: rechecking) }
    }

    /// The Conversations Categorize would suggest a category for: those with Notes and without a category.
    var toCategorize: [ConversationInfo] {
        awaitingCategory(rechecking: false)
    }

    var canCategorize: Bool {
        !categories.isEmpty && BekitzurPaths.modelStore.usable([.languageModel])
    }

    /// Suggests a category for each Conversation without one, from its title and Notes, one at a time with the model loaded
    /// once. What it picks comes in as a suggestion; one it can't place stays without a category.
    /// - Parameter rechecking: Also the Conversations whose category is still only a suggestion, for categories just added.
    func categorize(rechecking: Bool = false) {
        guard categorizeTask == nil, canCategorize else { return }
        let ids = awaitingCategory(rechecking: rechecking).map(\.id)
        guard !ids.isEmpty else { return }
        categorizing = (0, ids.count)
        AppLog.write("Categorizing \(ids.count) Conversations")
        let started = Date()
        let library = self.library
        categorizeTask = Task { [weak self] in
            var placed = 0
            for (index, id) in ids.enumerated() {
                guard let self, !Task.isCancelled else { break }
                // Processing loads its own copy of the language model, and two don't fit a 32 GB Mac.
                if self.processingID != nil || !self.waiting.isEmpty {
                    await self.assistant.unloadPicker()
                    while self.processingID != nil || !self.waiting.isEmpty, !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
                if let info = self.conversations.first(where: { $0.id == id }), self.awaitsCategory(info, rechecking: rechecking), !Task.isCancelled,
                   let result = await Task.detached(operation: { library.result(for: id) }).value {
                    let pick = (try? await self.assistant.category(
                        for: info.title ?? result.notes.title,
                        notes: result.notes,
                        turns: result.turns,
                        among: self.categories.map(\.name),
                        suggested: self.newCategoryNames,
                        in: self.namingLanguage
                    )) ?? CategoryPick()
                    self.suggestCategory(pick, for: id, rechecking: rechecking)
                    if self.conversations.first(where: { $0.id == id })?.categorySuggested == true { placed += 1 }
                }
                self.categorizing = (index + 1, ids.count)
            }
            AppLog.write(String(format: "Categorized %d of %d Conversations in %.0f s", placed, ids.count, Date().timeIntervalSince(started)))
            self?.categorizing = nil
            self?.categorizeTask = nil
            // The model takes about 16 GB; it stays loaded for a while, not for good.
            try? await Task.sleep(for: .seconds(300))
            await self?.assistant.unload(ifIdleFor: 290)
        }
    }

    func stopCategorizing() {
        categorizeTask?.cancel()
    }

    var canSuggestCategories: Bool {
        BekitzurPaths.modelStore.usable([.languageModel]) && conversations.count { $0.status == .unreviewed || $0.status == .reviewed } >= 2
    }

    /// Suggests categories by what the Conversations are mostly about, besides the user's own, from the most recent 200,
    /// since the model reads a line for each.
    func suggestCategories() {
        guard suggestTask == nil, canSuggestCategories else { return }
        categorySuggestions = .reading
        let recent = conversations.filter { $0.status == .unreviewed || $0.status == .reviewed }.sorted { $0.startedAt > $1.startedAt }.prefix(200)
        let titles = recent.map { ($0.id, $0.title) }
        let names = categories.map(\.name)
        let language = namingLanguage
        let library = self.library
        let assistant = self.assistant
        let started = Date()
        suggestTask = Task { [weak self] in
            // Processing loads its own copy of the language model, and two don't fit a 32 GB Mac.
            while let self, self.processingID != nil || !self.waiting.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
            }
            let entries = await Task.detached {
                titles.compactMap { id, title in
                    library.result(for: id).map { CategorySuggester.Entry(title: title ?? $0.notes.title, notes: $0.notes, turns: $0.turns) }
                }
            }.value
            guard !Task.isCancelled else { return }
            do {
                let suggestions = try await assistant.suggestCategories(for: entries, besides: names, in: language)
                guard !Task.isCancelled else { return }
                AppLog.write(String(format: "Suggested %d categories from %d Conversations in %.0f s", suggestions.count, entries.count, Date().timeIntervalSince(started)))
                self?.categorySuggestions = .ready(suggestions.map { suggestion in
                    SuggestedCategory(name: suggestion.name, count: suggestion.conversations.count, examples: suggestion.conversations.prefix(3).map { entries[$0].title })
                })
            } catch {
                guard !Task.isCancelled else { return }
                self?.categorySuggestions = .failed(String(localized: "Couldn't suggest categories: \(error.localizedDescription)"))
            }
            self?.suggestTask = nil
            try? await Task.sleep(for: .seconds(300))
            await assistant.unload(ifIdleFor: 290)
        }
    }

    func stopSuggesting() {
        suggestTask?.cancel()
        suggestTask = nil
        categorySuggestions = nil
    }

    /// Adds the suggestions the user kept, then suggests one of them for each Conversation without a category, and for each
    /// whose category is still only a suggestion, since a new one may fit it better.
    func addSuggestedCategories(_ names: [String]) {
        categorySuggestions = nil
        let added = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !added.isEmpty else { return }
        for name in added where categories.named(name) == nil {
            addCategory(named: name)
        }
        categorize(rechecking: true)
    }

    // MARK: Review

    func loadResult(_ id: String) {
        if results[id] == nil { results[id] = library.result(for: id) }
    }

    func markReviewed(_ id: String) {
        update(id) { $0.status = .reviewed }
    }

    func markUnreviewed(_ id: String) {
        update(id) { $0.status = .unreviewed }
    }

    /// Names a Speaker in one Conversation and remembers their voice for the next ones.
    func nameSpeaker(_ label: String, as name: String, in id: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let result = results[id] ?? library.result(for: id),
              let speaker = result.speakers.first(where: { $0.label == label }) else { return }
        let renamed = result.renamingSpeaker(label, to: name)
        let old = speaker.displayName
        do {
            try library.save(renamed, for: id)
            results[id] = renamed
            changeFlags(id) { flags in
                for i in flags.words.indices where flags.words[i].saidBy == old { flags.words[i].saidBy = name }
            }
            try VoiceprintStore(url: BekitzurPaths.voiceprints).add(speaker.embedding, to: name)
            reloadPeople()
        } catch {
            alert = String(localized: "Couldn't save the name: \(error.localizedDescription)")
        }
    }

    /// The user said a suggested name is wrong.
    func rejectSuggestion(_ label: String, in id: String) {
        guard var result = results[id], let index = result.speakers.firstIndex(where: { $0.label == label }) else { return }
        result.speakers[index].naming = .unknown
        try? library.save(result, for: id)
        results[id] = result
    }

    /// Saves the user's changes to a Conversation's Notes; a new title renames the Conversation too.
    func saveNotes(_ notes: Notes, for id: String) {
        guard var result = results[id] ?? library.result(for: id) else { return }
        let renamed = notes.title != result.notes.title
        result.notes = notes
        result.notesEdited = true
        do {
            try library.save(result, for: id)
            results[id] = result
        } catch {
            alert = String(localized: "Couldn't save the Notes: \(error.localizedDescription)")
            return
        }
        if renamed {
            update(id) {
                $0.title = notes.title
                $0.renamed = true
            }
        }
    }

    /// Checks an Action Item off, or back on.
    func setActionItem(_ index: Int, done: Bool, in id: String) {
        guard var result = results[id] ?? library.result(for: id), result.notes.actionItems.indices.contains(index) else { return }
        result.notes.actionItems[index].done = done ? true : nil
        do {
            try library.save(result, for: id)
            results[id] = result
        } catch {
            alert = String(localized: "Couldn't save the Action Item: \(error.localizedDescription)")
        }
    }

    /// How long Not now puts off asking again to delete a Conversation whose Action Items are all done.
    static let deletingAskedAgain: TimeInterval = 7 * 24 * 3_600

    /// Every Action Item in the Conversation is done, and the user hasn't put off deleting it.
    func suggestsDeleting(_ info: ConversationInfo) -> Bool {
        guard info.status == .unreviewed || info.status == .reviewed, results[info.id]?.notes.actionItemsDone == true else { return false }
        return (info.suggestDeletingAfter ?? .distantPast) <= Date()
    }

    func notNowForDeleting(_ id: String) {
        update(id) { $0.suggestDeletingAfter = Date().addingTimeInterval(Self.deletingAskedAgain) }
    }

    /// Runs `write`, which writes a Conversation's Notes again, at once, or once the user agrees when it would replace
    /// their changes to the Notes or which Action Items they checked off.
    func replaceNotes(of id: String, _ write: @escaping @MainActor () -> Void) {
        let result = results[id] ?? library.result(for: id)
        if result?.notesEdited == true || result?.notes.actionItems.contains(where: { $0.done == true }) == true {
            replacingNotes = NotesReplacement(id: id, write: write)
        } else {
            write()
        }
    }

    /// Gives a Conversation a title of the user's, in the list and in its Notes.
    func rename(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        update(id) {
            $0.title = title
            $0.renamed = true
        }
        guard var result = results[id] ?? library.result(for: id) else { return }
        result.notes.title = title
        do {
            try library.save(result, for: id)
            results[id] = result
        } catch {
            alert = String(localized: "Couldn't save the title: \(error.localizedDescription)")
        }
    }

    func copyNotes(_ id: String) {
        guard let info = conversations.first(where: { $0.id == id }), let result = results[id] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(NotesMarkdown.render(result.notes, startedAt: info.startedAt, endedAt: info.endedAt), forType: .string)
    }

    /// The Transcript as it shows, with the user's fixes.
    func copyTranscript(_ id: String) {
        guard let info = conversations.first(where: { $0.id == id }), let result = results[id] else { return }
        let together = TranscriptRow.together(in: result)
        let rows = TranscriptRow.rows(from: result.transcript, flags: flags[id] ?? library.flags(for: id), together: together).map { row -> TranscriptMarkdown.Row in
            let lines = row.lines.map { TranscriptMarkdown.Line(speaker: $0.speaker, start: $0.start, text: $0.text) }
            return TranscriptMarkdown.Row(lines: lines, atOnce: row.atOnce)
        }
        let markdown = TranscriptMarkdown.render(
            rows, title: info.displayTitle, startedAt: info.startedAt, endedAt: info.endedAt, language: result.notes.language ?? .english
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    func delete(_ id: String) {
        guard id != recordingID, id != processingID else { return }
        waiting.removeAll { $0 == id }
        dropSeparation(id)
        do {
            try library.delete(id)
        } catch {
            alert = String(localized: "Couldn't delete the Conversation: \(error.localizedDescription)")
        }
        results[id] = nil
        searchEntries[id] = nil
        flags[id] = nil
        liveTranscripts[id] = nil
        liveStopped.remove(id)
        yourNotes[id] = nil
        if selection == id { selection = nil }
        conversations = library.all()
    }

    func loadYourNotes(_ id: String) {
        guard yourNotes[id] == nil else { return }
        yourNotes[id] = library.yourNotes(for: id)
    }

    /// Saved as they change: the Notes are written from what's saved, and take what the user adds until then.
    func setYourNotes(_ notes: [UserNote], for id: String) {
        yourNotes[id] = notes
        do {
            try library.save(notes.filter { !$0.words.isEmpty }, for: id)
        } catch {
            AppLog.write("\(id): your notes not saved: \(error)")
        }
    }

    /// Your notes can change until the Notes are being written, which is when they're read.
    func takesYourNotes(_ info: ConversationInfo) -> Bool {
        info.status == .recording || info.status == .processing && info.step != ProcessingStep.writingNotes.rawValue
    }

    /// Reads the Conversations folder again, for Conversations added, changed, or removed outside the app; one left
    /// recording or processing there is processed, as at launch.
    func refresh() {
        conversations = library.all()
        let ids = Set(conversations.map(\.id))
        results = Dictionary(uniqueKeysWithValues: results.keys.filter(ids.contains).compactMap { id in library.result(for: id).map { (id, $0) } })
        flags = Dictionary(uniqueKeysWithValues: flags.keys.filter(ids.contains).map { ($0, library.flags(for: $0)) })
        separationsFound = separationsFound.filter { ids.contains($0.key) }
        if let selected = selection, !ids.contains(selected) { selection = nil }
        for info in conversations.reversed() where (info.status == .recording || info.status == .processing) && info.id != recordingID && info.id != processingID {
            enqueue(info.id)
        }
        indexConversations()
        AppLog.write("Read the Conversations folder again: \(conversations.count) Conversations")
    }

    // MARK: Chat

    /// Reads a Conversation again after an AI app changed its Notes, which its chat shows with Undo.
    private func changedByAIApp(_ id: String?) {
        guard let id, conversations.contains(where: { $0.id == id }) else { return }
        conversations = library.all()
        if results[id] != nil { results[id] = library.result(for: id) }
        if exchanges[id] != nil { exchanges[id] = library.chat(for: id) }
        AppLog.write("\(id): Notes changed by an AI app")
    }

    func loadChat(_ id: String) {
        if exchanges[id] == nil { exchanges[id] = library.chat(for: id) }
    }

    /// Past about two hours of Transcript, the model stops finding what a message asks about.
    func chatTooLong(_ id: String) -> Bool {
        (results[id]?.transcript.segments.last?.end ?? 0) >= Chat.longestConversation
    }

    /// A Conversation is processing or waiting to, which needs the language model's memory, so the chat waits.
    var isProcessing: Bool {
        conversations.contains { $0.status == .processing }
    }

    /// The other Conversations a chat can bring in, newest first: those with Notes, with who was there.
    func chatCandidates(for id: String) -> [ChatCandidate] {
        var candidates: [ChatCandidate] = []
        for info in conversations where info.id != id && (info.status == .unreviewed || info.status == .reviewed) {
            let people = (searchEntries[info.id]?.people ?? []).sorted()
            candidates.append(ChatCandidate(id: info.id, title: info.displayTitle, date: info.startedAt, people: people))
        }
        return candidates.sorted { $0.date > $1.date }
    }

    private func chatReference(to other: String) -> ChatReference? {
        guard let info = conversations.first(where: { $0.id == other }), let result = results[other] ?? library.result(for: other) else { return nil }
        let people = (searchEntries[other]?.people ?? []).sorted()
        return ChatReference(ChatCandidate(id: other, title: info.displayTitle, date: info.startedAt, people: people), notes: result.notes)
    }

    /// Sends a message to a Conversation's chat, answered from its Transcript with the user's fixes and its Notes,
    /// which the reply can change, and from another Conversation's Notes, picked or named in the message; nothing
    /// outside them. Not while a Conversation is processing, which needs the language model's memory.
    func send(_ message: String, about id: String, bringing other: String? = nil) {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, replyingID == nil, !isProcessing, !chatTooLong(id),
              let result = results[id], let info = conversations.first(where: { $0.id == id }) else { return }
        loadChat(id)
        let transcript = result.transcript.applying(flags[id] ?? library.flags(for: id))
        let earlier = exchanges[id] ?? []
        let notes = result.notes
        let attached = other.flatMap(chatReference(to:))
        let library = self.library
        let others = OtherConversations(candidates: other == nil ? chatCandidates(for: id) : []) { candidate in
            library.result(for: candidate)?.notes
        }
        exchanges[id, default: []].append(ChatExchange(message: message))
        replyingID = id
        let assistant = self.assistant
        Task {
            let started = Date()
            var reply: ChatReply?
            var failure: String?
            do {
                reply = try await assistant.send(
                    message, about: id, transcript: transcript, notes: notes, date: info.startedAt, language: result.transcript.language, after: earlier,
                    bringing: attached, from: others
                )
            } catch {
                failure = error.localizedDescription
            }
            if let last = exchanges[id]?.indices.last {
                exchanges[id]?[last].answer = reply?.answer
                exchanges[id]?[last].reply = reply?.raw
                exchanges[id]?[last].reference = reply?.reference
                exchanges[id]?[last].failure = failure
                if let reply, let changed = reply.notes {
                    if results[id]?.notes == notes {
                        exchanges[id]?[last].edits = reply.edits
                        exchanges[id]?[last].notesBefore = notes
                        exchanges[id]?[last].notesAfter = changed
                        saveNotes(changed, for: id)
                    } else {
                        exchanges[id]?[last].failure = String(localized: "The Notes changed while the chat was replying, so it didn't change them.")
                    }
                }
            }
            replyingID = nil
            saveChat(id)
            var outcome = failure.map { "failed: \($0)" }
                ?? "\(reply?.edits.count ?? 0) changes, \(reply?.answer.text == nil ? "no answer" : "\(reply?.answer.evidence.count ?? 0) quotes")"
            if let reference = reply?.reference { outcome += ", from \(reference.id)" }
            AppLog.write(String(format: "%@: chat replied in %.1f s (%@)", id, Date().timeIntervalSince(started), outcome))
            // The model takes about 16 GB; it stays loaded for follow-up messages, not for good.
            try? await Task.sleep(for: .seconds(300))
            await assistant.unload(ifIdleFor: 290)
        }
    }

    /// The last change the chat made to the Notes, while they're still as it left them.
    func canUndo(_ exchange: ChatExchange, in id: String) -> Bool {
        guard !exchange.undone, let after = exchange.notesAfter, results[id]?.notes == after else { return false }
        return exchanges[id]?.last(where: { !$0.edits.isEmpty && !$0.undone })?.id == exchange.id
    }

    func undo(_ exchange: ChatExchange, in id: String) {
        guard canUndo(exchange, in: id), let before = exchange.notesBefore,
              let index = exchanges[id]?.firstIndex(where: { $0.id == exchange.id }) else { return }
        saveNotes(before, for: id)
        exchanges[id]?[index].undone = true
        saveChat(id)
    }

    private func saveChat(_ id: String) {
        do {
            try library.save(exchanges[id] ?? [], for: id)
        } catch {
            alert = String(localized: "Couldn't save the chat: \(error.localizedDescription)")
        }
    }

    // MARK: Marking the Transcript

    func loadFlags(_ id: String) {
        if flags[id] == nil { flags[id] = library.flags(for: id) }
    }

    func toggleFlag(_ word: TranscriptWord, in id: String) {
        changeFlags(id) { $0.toggle(word) }
    }

    /// Marks words as said by `speaker`, each with the Speaker it was transcribed as.
    func assign(_ words: [(word: TranscriptWord, transcribedAs: String?)], to speaker: String, in id: String) {
        changeFlags(id) { flags in
            for item in words { flags.assign(item.word, to: speaker, transcribedAs: item.transcribedAs) }
        }
    }

    /// Records what was said instead of words in a row, as one phrase. An English term typed for a word transcribed in
    /// Hebrew letters also teaches the Vocabulary that spelling, so later Transcripts get it right; over several words,
    /// only when each got one typed word, since otherwise which spelling goes with which term is a guess.
    func correct(_ words: [TranscriptWord], as said: String, in id: String) {
        changeFlags(id) { $0.correct(words, as: said) }
        let parts = said.split(whereSeparator: \.isWhitespace).map(String.init)
        let pairs = words.count == 1 ? [(words[0], said)] : parts.count == words.count ? Array(zip(words, parts)) : []
        do {
            var learnedAny = false
            for (word, part) in pairs {
                guard let learned = try vocabularyStore.learn(transcribed: word.transcribed ?? word.text, correction: part) else { continue }
                learnedAny = true
                AppLog.write("Vocabulary learned \(learned.spelling) → \(learned.term)")
            }
            if learnedAny { vocabulary = vocabularyStore.load() }
        } catch {
            alert = String(localized: "Couldn't save the Vocabulary: \(error.localizedDescription)")
        }
    }

    /// Marks words wrong, or takes every mark off them.
    func mark(_ words: [TranscriptWord], wrong: Bool, in id: String) {
        changeFlags(id) { $0.mark(words, wrong: wrong) }
    }

    // MARK: Vocabulary

    func addTerm(_ term: String) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !vocabulary.terms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        changeVocabulary { $0.terms.append(term) }
    }

    /// Removes a term, with the spellings learned for it.
    func removeTerm(_ term: String) {
        changeVocabulary { vocabulary in
            vocabulary.terms.removeAll { $0 == term }
            vocabulary.spellings = vocabulary.spellings.filter { $0.value != term }
        }
    }

    func forgetSpelling(_ spelling: String) {
        changeVocabulary { $0.spellings[spelling] = nil }
    }

    private func changeVocabulary(_ change: (inout Vocabulary) -> Void) {
        var current = vocabularyStore.load()
        change(&current)
        do {
            try vocabularyStore.save(current)
            vocabulary = current
        } catch {
            alert = String(localized: "Couldn't save the Vocabulary: \(error.localizedDescription)")
        }
    }

    func toggleSpeakerFlag(lineStartingAt start: Double, speaker: String, in id: String) {
        changeFlags(id) { $0.toggleSpeaker(lineStartingAt: start, speaker: speaker) }
    }

    func noteListened(until time: Double, in id: String) {
        guard time > (flags[id]?.listenedUntil ?? 0) else { return }
        changeFlags(id) { $0.listenedUntil = time }
    }

    private func changeFlags(_ id: String, _ change: (inout TranscriptFlags) -> Void) {
        var current = flags[id] ?? library.flags(for: id)
        change(&current)
        flags[id] = current
        do {
            try library.save(current, for: id)
        } catch {
            alert = String(localized: "Couldn't save the marks: \(error.localizedDescription)")
        }
    }

    func showInFinder(_ id: String) {
        NSWorkspace.shared.activateFileViewerSelecting([library.folder(for: id)])
    }

    // MARK: People

    func recordVoiceSample() async {
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isRecording else { return }
        guard await MicrophoneRecorder.requestAccess() else {
            voiceSample = .failed(String(localized: "Bekitzur needs the microphone. Allow it in System Settings → Privacy & Security → Microphone."))
            return
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "bekitzur-voice-sample.m4a")
        try? FileManager.default.removeItem(at: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let microphone = MicrophoneRecorder()
        do {
            try microphone.start(writingTo: url, device: microphoneForRecording())
        } catch {
            voiceSample = .failed(String(localized: "Couldn't record: \(error.localizedDescription)"))
            return
        }
        voiceSample = .recording(until: Date().addingTimeInterval(Self.voiceSampleSeconds))
        try? await Task.sleep(for: .seconds(Self.voiceSampleSeconds))
        microphone.stop()
        voiceSample = .learning
        do {
            let voiceprint = try await Self.learnVoiceprint(named: name, from: url)
            try VoiceprintStore(url: BekitzurPaths.voiceprints).save(voiceprint)
            voiceSample = .learned(name)
            AppLog.write("Voice sample learned")
        } catch {
            AppLog.write("Voice sample failed: \(error)")
            voiceSample = .failed(error.localizedDescription)
        }
        reloadPeople()
    }

    @concurrent
    private nonisolated static func learnVoiceprint(named name: String, from url: URL) async throws -> Voiceprint {
        try await ConversationProcessor.voiceprint(named: name, from: url)
    }

    func forget(_ name: String) {
        try? VoiceprintStore(url: BekitzurPaths.voiceprints).delete(named: name)
        reloadPeople()
    }

    /// Gives a person in People a new name: their Voiceprint, merged with someone already under it, and every finished
    /// Conversation they're named or suggested in, with the user's own name when it's them.
    func renamePerson(_ name: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name else { return }
        do {
            try VoiceprintStore(url: BekitzurPaths.voiceprints).rename(name, to: newName)
        } catch {
            alert = String(localized: "Couldn't rename \(name): \(error.localizedDescription)")
            return
        }
        if userName == name { userName = newName }
        filter.people = filter.people.reduce(into: []) { names, picked in
            let renamed = picked == name ? newName : picked
            if !names.contains(renamed) { names.append(renamed) }
        }
        reloadPeople()
        let library = self.library, loaded = results
        let ids = conversations.filter { $0.status == .unreviewed || $0.status == .reviewed }.map(\.id)
        Task {
            let changed = await Task.detached(priority: .userInitiated) {
                var changed: [String: ProcessedConversation] = [:]
                for id in ids {
                    guard let result = loaded[id] ?? library.result(for: id) else { continue }
                    let renamed = result.renamingPerson(name, to: newName)
                    guard renamed != result, (try? library.save(renamed, for: id)) != nil else { continue }
                    changed[id] = renamed
                }
                return changed
            }.value
            for (id, result) in changed where results[id] != nil { results[id] = result }
            for id in ids where (flags[id] ?? library.flags(for: id)).words.contains(where: { $0.saidBy == name }) {
                changeFlags(id) { flags in
                    for i in flags.words.indices where flags.words[i].saidBy == name { flags.words[i].saidBy = newName }
                }
            }
            indexConversations()
            AppLog.write("Renamed a person in People, and in \(changed.count) Conversations")
        }
    }

    private func reloadPeople() {
        people = ((try? VoiceprintStore(url: BekitzurPaths.voiceprints).load()) ?? []).map(\.name).sorted()
    }

    // MARK: Windows

    func showMainWindow(selecting id: String? = nil) {
        if let id { selection = id }
        mainWindow.show()
    }

    func showSettings() {
        if hasNewSettings {
            newSettingsShown = NewSetting.added
            hasNewSettings = false
            UserDefaults.standard.set(NewSetting.revision, forKey: "seenSettingsRevision")
        }
        settingsWindow.show()
    }

    private func update(_ id: String, _ change: (inout ConversationInfo) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        change(&conversations[index])
        try? library.save(conversations[index])
    }
}

/// An AppKit window around a SwiftUI view, so the menu bar and notifications can open it.
///
/// The app has a Dock icon only while one of these windows is open; otherwise it lives in the menu bar.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
    private static var open = Set<ObjectIdentifier>()

    private let title: String
    private let autosaveName: String
    private let size: NSSize
    private let content: () -> AnyView
    private var window: NSWindow?

    init(title: String, autosaveName: String, size: NSSize, @ViewBuilder content: @escaping () -> some View) {
        self.title = title
        self.autosaveName = autosaveName
        self.size = size
        self.content = { AnyView(content()) }
    }

    func show() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            let hosting = NSHostingController(rootView: content())
            hosting.sceneBridgingOptions = [.toolbars]
            window.contentViewController = hosting
            window.title = title
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(size)
            window.center()
            window.setFrameAutosaveName(autosaveName)
            self.window = window
        }
        Self.open.insert(ObjectIdentifier(self))
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.remove(ObjectIdentifier(self))
        if Self.open.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}
