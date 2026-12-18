import ClaudeEngine
import Cortana
import Foundation
import NeurovaDomain
import NeurovaReader
import NeurovaStore
import Observation
import os

/// Claude Code connection state as shown in the UI.
struct ClaudeStatus: Equatable {
    enum State: Equatable { case unknown, checking, notInstalled, notLoggedIn, ready, error(String) }
    var state: State = .unknown
    var executablePath: String?
    var version: String?
    var auth: ClaudeAuthStatus?
}

/// App-wide state and the bridge between SwiftUI and NeurovaKit services.
/// Heavy work (DB open, backups, process calls) always runs off the main actor.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case loading, ready, failed(String) }

    private static let log = Logger(subsystem: "app.neurova", category: "app")

    private(set) var phase: Phase = .loading
    private(set) var database: AppDatabase?
    let paths: AppPaths?

    /// Persian by default (user request); "System" is still available in Settings.
    var language: AppLanguage = .persian { didSet { persist(.language, language) } }
    var appearance: AppAppearance = .system { didSet { persist(.appearance, appearance) } }
    private(set) var selectedModel = ModelCatalog.preferredDefault
    private(set) var modelValidations: [String: ModelValidation] = [:]
    private(set) var validatingModel: String?
    var claudeBinaryOverride: String = "" { didSet { persist(.claudeBinaryOverride, claudeBinaryOverride) } }
    var readerPreferences = ReaderPreferences() { didSet { persist(.readerPreferences, readerPreferences) } }
    var autoStartShift = true { didSet { persist(.autoStartShift, autoStartShift) } }

    // CORTANA (agent, shifts, chat)
    var shiftManager: ShiftManager?
    var chatService: ChatService?
    var activeShift: Shift?
    var shiftEnding = false
    var briefing: ShiftBriefing?
    var presentedReport: ShiftReport?
    var taskLines: [TaskLine] = []
    var taskOutlines: [String: TaskOutline] = [:]
    var runningTaskId: String?
    /// Both lanes (D71): the student's work and CORTANA's teaching can run at the same time.
    var runningTaskIds: [String] = []
    var memories: [MemoryItem] = []
    var shifts: [Shift] = []
    var cortanaTab: CortanaTab = .overview
    /// Set before opening a lesson so the reader scrolls to this element ("b-…", "e-…", "n-…").
    var pendingAnchor: String?
    var agentObservers: [Task<Void, Never>] = []
    private var libraryLock: LibraryLock?
    /// Open study sheet (review session, quiz, card list, generator).
    var studyRoute: StudyRoute?
    /// An item waiting for the student's "Add" before anything touches Calendar/Reminders.
    var pendingExport: ExportDraft?
    var searchText = ""
    var indexTask: Task<Void, Never>?
    var indexObserver: Task<Void, Never>?

    private(set) var claude = ClaudeStatus()
    private(set) var library = LibrarySnapshot()
    var route: Route = .dashboard
    var editor: EditorRoute?
    var pendingTrash: PendingTrash?
    var alertMessage: String?
    var inbox: [ImportSummary] = []
    /// Set before navigating to a campus so CampusView opens this subject.
    var pendingSubjectId: String?
    var pendingLessonId: String?
    var pipeline: ImportPipeline?
    var claudeAI: DynamicClaudeAI?
    var inboxTask: Task<Void, Never>?
    private(set) var backups: [BackupInfo] = []
    private(set) var openReport: OpenReport?
    private(set) var lastError: String?

    private var loadingSettings = false
    private var libraryTask: Task<Void, Never>?

    var strings: Strings { Strings(language: language.resolved()) }

    init(paths: AppPaths? = try? AppPaths.standard()) {
        self.paths = paths
    }

    // MARK: Startup

    func bootstrap() async {
        guard phase == .loading else { return }
        guard let paths else { phase = .failed("Application Support is unavailable."); return }
        do {
            // One NEUROVA per library, held for the app's lifetime (released by the OS on exit or crash).
            libraryLock = try LibraryLock.acquire(paths)
        } catch {
            phase = .failed(strings("startup.alreadyOpen"))
            return
        }
        do {
            let (db, report) = try await Task.detached(priority: .userInitiated) {
                try AppDatabase.open(paths: paths)
            }.value
            database = db
            openReport = report
            loadSettings(db)
            phase = .ready
            observeLibrary(db)
            AppModel.current = self
            startPipeline()
            await startAgent()
            startSearchIndexer(db)
            await runDailyBackup()
            await refreshClaude()
        } catch StoreError.integrityCheckFailed(let details) {
            Self.log.error("integrity check failed: \(details, privacy: .private)")
            phase = .failed(strings("startup.corrupt"))
        } catch {
            Self.log.error("database open failed: \(String(describing: error), privacy: .private)")
            phase = .failed(strings("startup.failed"))
        }
    }

    private func loadSettings(_ db: AppDatabase) {
        loadingSettings = true
        defer { loadingSettings = false }
        let repo = SettingsRepository(db)
        language = (try? repo.value(.language, as: AppLanguage.self)) ?? .persian
        appearance = (try? repo.value(.appearance, as: AppAppearance.self)) ?? .system
        selectedModel = (try? repo.value(.selectedModel, as: String.self)) ?? ModelCatalog.preferredDefault
        modelValidations = (try? repo.value(.modelValidations, as: [String: ModelValidation].self)) ?? [:]
        claudeBinaryOverride = (try? repo.value(.claudeBinaryOverride, as: String.self)) ?? ""
        readerPreferences = (try? repo.value(.readerPreferences, as: ReaderPreferences.self)) ?? ReaderPreferences()
        autoStartShift = (try? repo.value(.autoStartShift, as: Bool.self)) ?? true
    }

    private func persist<T: Codable & Sendable>(_ key: SettingKey, _ value: T) {
        guard !loadingSettings, let database else { return }
        do { try SettingsRepository(database).set(key, value) }
        catch { Self.log.error("failed to save setting \(key.rawValue, privacy: .public)") }
    }

    private func observeLibrary(_ db: AppDatabase) {
        libraryTask?.cancel()
        libraryTask = Task { [weak self] in
            do {
                for try await snapshot in LibraryRepository(db).observeSnapshot() {
                    guard let self else { return }
                    self.library = snapshot
                    // Leave a campus page whose campus was trashed or deleted.
                    if case .campus(let id) = self.route, snapshot.campus(id) == nil { self.route = .dashboard }
                }
            } catch {
                Self.log.error("library observation ended")
            }
        }
    }

    // MARK: Backups

    func runDailyBackup() async {
        guard let database, let paths else { return }
        let manager = BackupManager(directory: paths.backups)
        do {
            _ = try await Task.detached(priority: .utility) { try manager.backupIfNeeded(from: database.writer) }.value
        } catch {
            lastError = strings("backup.failed")
        }
        backups = manager.list()
    }

    func backupNow() async {
        guard let database, let paths else { return }
        let manager = BackupManager(directory: paths.backups)
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try manager.backup(from: database.writer, reason: .manual)
            }.value
            lastError = nil
        } catch {
            lastError = strings("backup.failed")
        }
        backups = manager.list()
    }

    // MARK: Claude Code

    var engine: ClaudeEngine? {
        ClaudeLocator.locate(override: claudeBinaryOverride.isEmpty ? nil : claudeBinaryOverride)
            .map { ClaudeEngine(executable: $0) }
    }

    var jobsDirectory: URL {
        (paths?.jobs ?? FileManager.default.temporaryDirectory).appendingPathComponent("probe", isDirectory: true)
    }

    func refreshClaude() async {
        guard let engine else {
            claude = ClaudeStatus(state: .notInstalled)
            return
        }
        claude.state = .checking
        claude.executablePath = engine.executable.path
        do {
            async let version = engine.version()
            async let auth = engine.authStatus()
            let (v, a) = try await (version, auth)
            claude = ClaudeStatus(state: a.loggedIn ? .ready : .notLoggedIn,
                                  executablePath: engine.executable.path, version: v, auth: a)
        } catch ClaudeFailure.notInstalled {
            claude = ClaudeStatus(state: .notInstalled)
        } catch {
            claude.state = .error(strings("claude.statusError"))
        }
        if claude.state == .ready, modelValidations[selectedModel]?.isFresh() != true {
            _ = await validate(model: selectedModel, select: false)
        }
        claudeStatusChanged()
    }

    var selectedModelValidation: ModelValidation? { modelValidations[selectedModel] }

    /// Probes a model. When `select` is true the model becomes the default only if the probe succeeds;
    /// otherwise the previous model is kept and the reason is shown.
    @discardableResult
    func validate(model: String, select: Bool) async -> Bool {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeArguments.isValidModelId(model) else {
            record(ModelValidation(modelId: model, available: false, message: strings("model.malformed"), checkedAt: .now))
            return false
        }
        guard let engine else {
            record(ModelValidation(modelId: model, available: false, message: strings("claude.notInstalled"), checkedAt: .now))
            return false
        }
        validatingModel = model
        defer { validatingModel = nil }
        let outcome = await engine.probeModel(model, workingDirectory: jobsDirectory)
        try? FileManager.default.removeItem(at: jobsDirectory)   // no temp folders left behind
        let validation: ModelValidation
        switch outcome {
        case .success:
            validation = ModelValidation(modelId: model, available: true, message: nil, checkedAt: .now)
        case .failure(let failure):
            validation = ModelValidation(modelId: model, available: false, message: describe(failure), checkedAt: .now)
        }
        record(validation)
        if select, validation.available {
            selectedModel = model
            persist(.selectedModel, model)
        }
        return validation.available
    }

    private func record(_ v: ModelValidation) {
        guard !v.modelId.isEmpty, ClaudeArguments.isValidModelId(v.modelId) else {
            lastError = v.message
            return
        }
        modelValidations[v.modelId] = v
        persist(.modelValidations, modelValidations)
    }

    /// Plain-language explanation of an engine failure.
    func describe(_ failure: ClaudeFailure) -> String {
        switch failure {
        case .notInstalled: strings("claude.notInstalled")
        case .notLoggedIn: strings("claude.notLoggedIn")
        case .usageLimited(let reset):
            reset.map { strings("claude.usageLimitedUntil", strings.date($0)) } ?? strings("claude.usageLimited")
        case .modelUnavailable: strings("model.unavailable")
        case .offline: strings("claude.offline")
        case .timeout: strings("claude.timeout")
        case .crashed: strings("claude.crashed")
        case .invalidOutput: strings("claude.invalidOutput")
        case .cancelled: strings("claude.cancelled")
        case .apiError(_, let message): strings("claude.apiError", String(message.prefix(160)))
        case .policyViolation: strings("claude.policyViolation")
        case .invalidRequest: strings("claude.invalidOutput")
        }
    }
}
