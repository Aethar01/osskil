import AppKit
import Combine
import Foundation
import OsskilCore

public enum ModelLoadState: Equatable {
    case idle
    case loading(String)
    case ready(String, SpeechEngineKind)
    case missing(String)
    case failed(String)

    public var shortLabel: String {
        switch self {
        case .idle: "Not loaded"
        case .loading(let name): "Loading \(name)…"
        case .ready(let name, let kind): "\(kind.displayName) · \(name)"
        case .missing: "Model missing"
        case .failed: "Model load failed"
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum PillMode: Equatable {
    case hidden
    case listening
    case rewriting
    case transcribing
    case notice(String)
}

/// System-wide count of mouse clicks. Comparing two readings shows whether the user clicked in
/// between, and so may have moved the caret. Don't use a global `NSEvent` monitor for this: it
/// stopped Osskil's own windows from receiving clicks.
private func currentClickCount() -> UInt32 {
    [CGEventType.leftMouseDown, .rightMouseDown].reduce(0) {
        $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
    }
}

/// One dictation, from key press until its text is in place.
@MainActor
private final class DictationSession {
    var context: AppContextSnapshot
    let pipeline: TextPipeline
    let isRewrite: Bool
    let startedAt = Date()
    /// App that receives the text.
    var targetPID: pid_t?
    /// An earlier dictation was still processing, so `context` may predate its text.
    var needsFreshContext: Bool

    var stabilizer = LiveStreamStabilizer()
    /// Live preview text currently in the target field, ending at the caret.
    var streamedText = "" {
        didSet {
            if oldValue.isEmpty { clicksAtFirstStream = currentClickCount() }
        }
    }
    private var clicksAtFirstStream: UInt32 = 0
    /// The user typed after live text appeared.
    var userTyped = false
    /// The user typed or clicked after live text appeared, so the caret may have moved.
    var userInterfered: Bool {
        !streamedText.isEmpty && (userTyped || currentClickCount() != clicksAtFirstStream)
    }

    var duration: TimeInterval = 0
    var samples: [Float]?
    var liveTask: Task<Void, Never>?
    var finalTask: Task<Void, Never>?
    var isCancelled = false
    /// Shown once the session ends.
    var notice: String?

    init(
        context: AppContextSnapshot,
        pipeline: TextPipeline,
        isRewrite: Bool,
        targetPID: pid_t?,
        needsFreshContext: Bool
    ) {
        self.context = context
        self.pipeline = pipeline
        self.isRewrite = isRewrite
        self.targetPID = targetPID
        self.needsFreshContext = needsFreshContext
    }
}

/// The last text Osskil put in a field, which voice commands can undo or replace.
private struct RecentInsertion {
    let text: String
    /// What `text` replaced, restored by "undo that".
    let replaced: String
    let appPID: pid_t?
    let method: TextInjector.InsertionMethod
    let insertedAt = Date()
    private let clicksAtInsertion = currentClickCount()
    /// The user typed, or we moved the caret, since.
    var caretMoved = false
    /// No typing or clicking since, so `text` still ends at the caret.
    var isUntouched: Bool { !caretMoved && currentClickCount() == clicksAtInsertion }
}

@MainActor
public final class DictationController: ObservableObject {
    public let settings: SettingsStore
    public let modelManager: ModelManager
    public let vocabulary: VocabularyStore
    public let snippets: SnippetStore
    public let history: HistoryStore
    public let updater: UpdateManager

    @Published public private(set) var phase: DictationPhase = .idle
    @Published public private(set) var modelState: ModelLoadState = .idle
    @Published public private(set) var audioLevel: Float = 0
    @Published public private(set) var pillMode: PillMode = .hidden
    @Published public private(set) var availableDevices: [AudioInputDevice] = []
    @Published public private(set) var accessibilityTrusted: Bool = Permissions.isAccessibilityTrusted
    @Published public private(set) var microphoneAuthorized: Bool = Permissions.microphoneStatus == .authorized
    @Published public private(set) var hotkeyActive: Bool = false

    private let recorder = AudioRecorder()
    private let speechEngine = SpeechEngine()
    private let injector = TextInjector()
    private let learner = CorrectionLearner()
    private let keyboardLearner = KeyboardCorrectionTracker()
    private let mediaDucking = MediaDuckingController()
    private let soundFeedback = SoundFeedback()
    private let hotkeyMonitor: HotkeyMonitor
    private let pillController = PillPanelController()
    private var deviceWatcher: AudioDeviceWatcher?
    private var wakeObserver: NSObjectProtocol?


    private var stateMachine = HoldKeyStateMachine()
    private var noticeTask: Task<Void, Never>?
    private var permissionPollTask: Task<Void, Never>?

    private var recordingSession: DictationSession?
    /// Released, but the recorder is still capturing the last syllable.
    private var trailingSession: DictationSession?
    /// Finished recordings still being transcribed or inserted, oldest first.
    private var pendingSessions: [DictationSession] = []
    private var recentInsertion: RecentInsertion?
    private var didReportCleanupFailure = false
    private var cancellables: Set<AnyCancellable> = []

    public init(
        settings: SettingsStore = SettingsStore(),
        modelManager: ModelManager = ModelManager(),
        vocabulary: VocabularyStore = VocabularyStore(),
        snippets: SnippetStore = SnippetStore(),
        history: HistoryStore = HistoryStore(),
        updater: UpdateManager = UpdateManager()
    ) {
        self.settings = settings
        self.modelManager = modelManager
        self.vocabulary = vocabulary
        self.snippets = snippets
        self.history = history
        self.updater = updater
        self.hotkeyMonitor = HotkeyMonitor(
            config: HotkeyConfiguration(
                holdKey: settings.holdKey,
                toggleEnabled: settings.toggleEnabled,
                toggleShortcut: settings.toggleShortcut
            )
        )

        setupBindings()
        refreshDevices()
        refreshPermissions()
        prewarmRecorder()
        startDeviceWatcher()
        startWakeWatcher()
        startHotkeyMonitorIfTrusted()
        startPermissionWatcher()
        updater.startBackgroundChecks()
        reloadModel(announceWhenReady: true)
    }

    public func setHotkeyCapturePaused(_ paused: Bool) {
        hotkeyMonitor.isPaused = paused
    }

    public func refreshDevices() {
        availableDevices = AudioDeviceManager.listInputDevices()
    }

    public func refreshPermissions() {
        accessibilityTrusted = Permissions.isAccessibilityTrusted
        microphoneAuthorized = Permissions.microphoneStatus == .authorized
        if accessibilityTrusted && !hotkeyMonitor.isRunning {
            startHotkeyMonitorIfTrusted()
        }
    }

    public func requestAccessibility() {
        Permissions.requestAccessibilityPrompt()
        refreshPermissions()
    }

    public func requestMicrophone() {
        Task {
            _ = await Permissions.requestMicrophoneAccess()
            refreshPermissions()
        }
    }

    public func reloadModel(path overridePath: String? = nil, announceWhenReady: Bool = false) {
        let rawPath = overridePath ?? settings.modelPath
        let path = NSString(string: rawPath).expandingTildeInPath
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard FileManager.default.fileExists(atPath: path) else {
            modelState = .missing(path)
            Task { await speechEngine.unloadAll() }
            return
        }
        modelState = .loading(name)
        Task {
            do {
                let kind = try await speechEngine.loadModel(at: path)
                // Ignore stale load completions if the user switched models again mid-load.
                let latestExpanded = NSString(string: self.settings.modelPath).expandingTildeInPath
                guard latestExpanded == path else { return }
                self.modelState = .ready(name, kind)
                if announceWhenReady && self.accessibilityTrusted && self.microphoneAuthorized {
                    let hint = self.settings.holdKey != .none
                        ? "Osskil ready (hold \(self.settings.holdKey.displayName))"
                        : "Osskil ready"
                    self.showNotice(hint)
                }
            } catch {
                let latestExpanded = NSString(string: self.settings.modelPath).expandingTildeInPath
                guard latestExpanded == path else { return }
                self.modelState = .failed(error.localizedDescription)
            }
        }
    }

    public func deleteModel(_ spec: WhisperModelSpec) {
        let wasSelected = URL(fileURLWithPath: settings.modelPath).lastPathComponent == spec.filename
        if wasSelected && phase != .idle {
            cancelDictation()
        }
        guard modelManager.delete(spec) else { return }

        if wasSelected {
            if let fallback = ModelManager.discoverDefaultModelPath() {
                settings.modelPath = fallback
            } else {
                let defaultPath = ModelManager.defaultExpectedModelPath
                if settings.modelPath == defaultPath {
                    reloadModel(path: defaultPath)
                } else {
                    settings.modelPath = defaultPath
                }
            }
        }
    }

    public func toggleDictation() {
        let now = ProcessInfo.processInfo.systemUptime
        if let action = stateMachine.handleToggle(now: now) {
            perform(action)
        }
    }

    public func cancelDictation() {
        if let action = stateMachine.handleCancel() {
            perform(action)
        }
    }

    /// Stops everything and frees the speech model. Call right before the app exits.
    public func shutDown() {
        cancelDictation()
        hotkeyMonitor.stop()
        speechEngine.unloadAllAndWait()
    }

    public func copyRecord(_ record: TranscriptRecord) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(record.text, forType: .string)
    }

    // MARK: - Setup

    private func setupBindings() {
        hotkeyMonitor.onEvent = { [weak self] event, time in
            self?.handleHotkeyEvent(event, at: time)
        }

        hotkeyMonitor.onKeystroke = { [weak self] keystroke in
            self?.noteTyping()
            self?.keyboardLearner.handleKeystroke(keystroke)
        }

        Publishers.CombineLatest3(
            settings.$holdKey,
            settings.$toggleEnabled,
            settings.$toggleShortcut
        )
        .dropFirst()
        .sink { [weak self] holdKey, toggleEnabled, toggleShortcut in
            self?.hotkeyMonitor.updateConfiguration(
                HotkeyConfiguration(
                    holdKey: holdKey,
                    toggleEnabled: toggleEnabled,
                    toggleShortcut: toggleShortcut
                )
            )
        }
        .store(in: &cancellables)

        settings.$inputDeviceName
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newName in
                guard let self else { return }
                let uid = AudioDeviceManager.resolveDeviceUID(
                    preferredName: newName,
                    fallbackOnClamshell: self.settings.fallbackOnClamshell
                )
                self.recorder.prepare(deviceUID: uid)
            }
            .store(in: &cancellables)

        settings.$modelPath
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newPath in
                self?.reloadModel(path: newPath)
            }
            .store(in: &cancellables)
    }

    private func prewarmRecorder() {
        guard microphoneAuthorized else { return }
        let uid = AudioDeviceManager.resolveDeviceUID(
            preferredName: settings.inputDeviceName,
            fallbackOnClamshell: settings.fallbackOnClamshell
        )
        recorder.prepare(deviceUID: uid)
    }

    private func startDeviceWatcher() {
        deviceWatcher = AudioDeviceWatcher { [weak self] in
            guard let self else { return }
            self.refreshDevices()
            if self.phase == .idle {
                self.recorder.invalidatePreparedSession()
                self.prewarmRecorder()
            }
        }
    }

    private func startWakeWatcher() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Give macOS audio and HID subsystems a moment to settle after wake.
                try? await Task.sleep(for: .milliseconds(800))
                guard let self else { return }
                self.refreshPermissions()
                if self.accessibilityTrusted {
                    self.hotkeyActive = self.hotkeyMonitor.restart()
                }
                self.refreshDevices()
                if self.phase == .idle {
                    self.recorder.invalidatePreparedSession()
                    self.prewarmRecorder()
                }
            }
        }
    }

    private func startHotkeyMonitorIfTrusted() {
        hotkeyActive = hotkeyMonitor.start()
    }

    private func startPermissionWatcher() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self else { return }
                let trusted = Permissions.isAccessibilityTrusted
                let mic = Permissions.microphoneStatus == .authorized
                if trusted != self.accessibilityTrusted {
                    self.accessibilityTrusted = trusted
                }
                if mic != self.microphoneAuthorized {
                    self.microphoneAuthorized = mic
                }
                if trusted && !self.hotkeyMonitor.isRunning {
                    self.startHotkeyMonitorIfTrusted()
                } else if !trusted && self.hotkeyMonitor.isRunning {
                    self.hotkeyMonitor.stop()
                    self.hotkeyActive = false
                }
            }
        }
    }

    // MARK: - State Machine Execution

    private func handleHotkeyEvent(_ event: HotkeyEvent, at time: TimeInterval) {
        let action: DictationAction?
        switch event {
        case .holdModifierChanged(let isDown):
            action = stateMachine.handleHoldModifierChanged(
                isDown: isDown,
                now: time,
                minHold: settings.minHoldSeconds
            )
        case .otherKeyOrModifierPressed:
            action = stateMachine.handleOtherKeyOrModifierPressed()
        case .toggleTriggered:
            action = stateMachine.handleToggle(now: time)
        case .escapePressed:
            action = stateMachine.handleCancel()
        }

        if let action {
            perform(action)
        }
    }

    private func perform(_ action: DictationAction) {
        switch action {
        case .startRecording:
            beginRecording()
        case .stopAndTranscribe:
            finishRecordingAndTranscribe()
        case .discardRecording:
            discardRecording()
        case .cancel:
            abortEverything()
        }
    }

    /// The caret may have moved, so text we inserted can no longer be edited by counting backspaces.
    private func noteTyping() {
        recentInsertion?.caretMoved = true
        for session in pendingSessions + [recordingSession].compactMap({ $0 }) where !session.streamedText.isEmpty {
            session.userTyped = true
        }
    }

    private var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    // MARK: - Recording

    private func beginRecording() {
        noticeTask?.cancel()
        learner.cancel()
        keyboardLearner.cancel()
        if let trailingSession {
            // Collect its audio before the recorder is reused.
            captureTrailingAudio(of: trailingSession)
        }

        guard case .ready = modelState else {
            switch modelState {
            case .loading:
                failRecording("Model still loading…")
            case .missing:
                failRecording("No speech model found. Open Settings.")
            default:
                failRecording("Speech model unavailable")
            }
            return
        }

        if Permissions.microphoneStatus == .notDetermined {
            failRecording(nil)
            Task {
                let granted = await Permissions.requestMicrophoneAccess()
                self.refreshPermissions()
                if !granted {
                    self.showNotice("Microphone access denied")
                }
            }
            return
        }

        let context = ContextInspector.capture(enableDevContext: settings.enableDevContext)
        let hasPending = !pendingSessions.isEmpty
        let selection = context.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let session = DictationSession(
            context: context,
            pipeline: TextPipeline(settings: settings, vocabulary: vocabulary, context: context),
            // Pending text is about to land in the field, so its selection won't survive.
            isRewrite: settings.enableSelectionRewrite && selection.count >= 2 && !hasPending,
            targetPID: frontmostPID,
            needsFreshContext: hasPending
        )

        do {
            if settings.autoPauseMedia {
                mediaDucking.pauseIfPlaying()
            }
            if settings.enableSoundEffects {
                soundFeedback.play(session.isRewrite ? .rewriteStart : .start)
            }

            let deviceUID = AudioDeviceManager.resolveDeviceUID(
                preferredName: settings.inputDeviceName,
                fallbackOnClamshell: settings.fallbackOnClamshell
            )
            try recorder.start(deviceUID: deviceUID) { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .recording else { return }
                    self.audioLevel = self.audioLevel * 0.35 + level * 0.65
                    self.pillController.updateLevel(self.audioLevel)
                }
            }
        } catch {
            failRecording(error.localizedDescription)
            return
        }

        recordingSession = session
        audioLevel = 0
        syncPhase()
        if settings.enableLiveStreaming && !session.isRewrite {
            startLiveStreaming(session, after: pendingSessions.last?.finalTask)
        }
    }

    private func failRecording(_ message: String?) {
        mediaDucking.resumeIfPausedByUs()
        stateMachine.markRecordingFailed()
        syncPhase()
        if let message { showNotice(message) }
    }

    private func startLiveStreaming(_ session: DictationSession, after previous: Task<Void, Never>?) {
        let pipeline = session.pipeline
        // Parakeet runs ~50ms per tick; Whisper needs slightly more breathing room.
        let pollInterval = Duration.milliseconds(speechEngine.activeKind == .parakeet ? 340 : 750)

        session.liveTask = Task { @MainActor [weak self] in
            await previous?.value
            var lastSampleCount = 0
            while true {
                try? await Task.sleep(for: pollInterval)
                guard let self, !Task.isCancelled, self.recordingSession === session else { return }
                // Once the user edits by hand, leave the field alone until the final result.
                if session.userInterfered { return }
                // Stop streaming into the field if the user switched apps mid-recording.
                guard self.frontmostPID == session.targetPID else { continue }
                self.refreshContextIfNeeded(session)

                let snapshot = self.recorder.snapshot()
                let windowStart = min(session.stabilizer.committedSampleOffset, snapshot.count)
                // Wait for at least ~0.45s in the active window and ~0.22s of new audio since last pass.
                guard snapshot.count - windowStart >= 7_200, snapshot.count - lastSampleCount >= 3_500 else { continue }
                lastSampleCount = snapshot.count

                // Transient errors are fine: the final pass handles the full clip.
                guard let raw = try? await self.speechEngine.transcribe(
                    samples: Array(snapshot[windowStart...]),
                    language: pipeline.language,
                    prompt: pipeline.prompt,
                    trimSilence: pipeline.trimSilence
                ) else { continue }
                guard !Task.isCancelled, self.recordingSession === session else { return }
                guard !session.userInterfered, self.frontmostPID == session.targetPID else { continue }

                // Don't stream partial voice commands into the text box.
                if pipeline.voiceCommandsEnabled && VoiceCommandEngine.looksLikeCommandPrefix(
                    raw,
                    hasRecentDictation: self.recentInsertion(for: session.targetPID) != nil
                ) {
                    continue
                }

                let cleaned = pipeline.cleanLive(raw)
                let stabilized = session.stabilizer.update(windowHypothesis: cleaned)
                session.stabilizer.commitWindowIfLong(totalSamples: snapshot, currentWindowText: cleaned)

                // Line breaks wait for the final pass so a preview never sends a message early.
                let singleLine = stabilized.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let formatted = pipeline.format(singleLine, context: session.context)
                guard formatted != session.streamedText else { continue }
                let previous = session.streamedText
                session.streamedText = formatted
                await self.injector.applyLiveDiff(from: previous, to: formatted)
            }
        }
    }

    /// Re-reads the text before the caret if an earlier dictation has landed since recording started.
    private func refreshContextIfNeeded(_ session: DictationSession) {
        guard session.needsFreshContext, session.streamedText.isEmpty else { return }
        session.needsFreshContext = false
        session.context = session.context.updating(
            textBeforeCursor: FocusedTextField.textBeforeCaret(limit: 64)
        )
    }

    private func finishRecordingAndTranscribe() {
        guard let session = recordingSession else {
            stateMachine.markTranscriptionFinished()
            syncPhase()
            return
        }
        recordingSession = nil
        trailingSession = session
        session.liveTask?.cancel()
        session.duration = Date().timeIntervalSince(session.startedAt)
        audioLevel = 0

        // Without live text or a selection to replace, follow the user to the app they released the key in.
        let frontmostPID = frontmostPID
        if session.streamedText.isEmpty && !session.isRewrite && session.targetPID != frontmostPID {
            session.targetPID = frontmostPID
            session.needsFreshContext = true
        }

        if settings.enableSoundEffects {
            soundFeedback.play(.stop)
        }

        let previous = pendingSessions.last?.finalTask
        pendingSessions.append(session)
        syncPhase()

        session.finalTask = Task { @MainActor [weak self] in
            // Brief 160ms trailing capture buffer so final syllables spoken right as the key
            // is released finish arriving through CoreAudio before stopping the recorder.
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !session.isCancelled else { return }
            if self.trailingSession === session {
                self.captureTrailingAudio(of: session)
                self.mediaDucking.resumeIfPausedByUs()
            }
            await self.process(session, after: previous)
            self.finish(session)
        }
    }

    private func captureTrailingAudio(of session: DictationSession) {
        session.samples = recorder.stop()
        trailingSession = nil
    }

    private func finish(_ session: DictationSession) {
        guard let index = pendingSessions.firstIndex(where: { $0 === session }) else { return }
        pendingSessions.remove(at: index)
        stateMachine.markTranscriptionFinished()
        syncPhase()
        if let notice = session.notice {
            showNotice(notice)
        }
    }

    // MARK: - Processing

    private func process(_ session: DictationSession, after previous: Task<Void, Never>?) async {
        let pipeline = session.pipeline
        let samples = session.samples ?? []
        guard !samples.isEmpty else {
            if session.streamedText.isEmpty { session.notice = "No audio captured (check mic)" }
            return
        }

        let tail = Array(samples[min(session.stabilizer.committedSampleOffset, samples.count)...])
        let rawText: String
        do {
            let rawTail = tail.isEmpty ? "" : try await speechEngine.transcribe(
                samples: tail,
                language: pipeline.language,
                prompt: pipeline.prompt,
                trimSilence: pipeline.trimSilence
            )
            rawText = session.stabilizer.combineWithFinalTail(rawTail)
        } catch {
            session.notice = "Transcription failed"
            return
        }

        // Insert in the order things were said, and never on top of an unfinished edit.
        await previous?.value
        await injector.waitForPendingEdits()
        guard !session.isCancelled else { return }
        if frontmostPID == session.targetPID {
            refreshContextIfNeeded(session)
        }

        guard !rawText.isEmpty else {
            _ = await eraseStreamedText(of: session)
            return
        }

        // Select + Speak Rewrite Mode.
        if session.isRewrite, let selected = session.context.selectedText {
            await rewriteSelection(selected, instruction: pipeline.correct(rawText), session: session)
            return
        }

        // Intent-based Voice Commands (natural phrasing, offline + optional LLM routing).
        if pipeline.voiceCommandsEnabled {
            let recent = recentInsertion(for: session.targetPID)
            let intent = await VoiceCommandEngine.resolve(
                transcript: rawText,
                lastDictation: recent?.text,
                cleanupConfig: pipeline.cleanupConfig
            )
            guard !session.isCancelled else { return }
            if let intent {
                await executeVoiceCommand(intent, session: session)
                return
            }
        }

        // Voice snippet exact match.
        if let expansion = snippets.match(transcript: rawText) {
            await deliver(expansion, session: session)
            return
        }

        // Standard dictation pipeline: dictionary -> cleanup -> dictionary -> context spacing/style.
        let outcome = await pipeline.clean(rawText, style: session.context.styleProfile)
        guard !session.isCancelled else { return }
        reportCleanupFailure(outcome, session: session)

        let finalText = pipeline.format(outcome.text, context: session.context)
        guard !finalText.isEmpty else {
            _ = await eraseStreamedText(of: session)
            return
        }
        if await deliver(finalText, session: session), settings.autoLearnCorrections {
            watchForCorrections(to: finalText)
        }
    }

    /// Says once that the local LLM isn't working, instead of silently degrading or nagging every time.
    private func reportCleanupFailure(_ outcome: CleanupOutcome, session: DictationSession) {
        guard session.pipeline.cleanupConfig.backend == .localLLM else { return }
        if outcome.usedFallback && !didReportCleanupFailure {
            session.notice = "Local LLM unavailable · used basic cleanup"
        }
        didReportCleanupFailure = outcome.usedFallback
    }

    /// Whether live text can be edited by counting backspaces from the caret.
    private func canEditStreamedText(of session: DictationSession) -> Bool {
        frontmostPID == session.targetPID
            && (!session.userInterfered || caretFollows(session.streamedText))
    }

    private func caretFollows(_ text: String) -> Bool {
        FocusedTextField.textBeforeCaret(limit: text.utf16.count) == text
    }

    /// Removes the live preview. Returns false if that is no longer safe.
    private func eraseStreamedText(of session: DictationSession) async -> Bool {
        guard !session.streamedText.isEmpty else { return frontmostPID == session.targetPID }
        guard canEditStreamedText(of: session) else { return false }
        let streamed = session.streamedText
        session.streamedText = ""
        await injector.applyLiveDiff(from: streamed, to: "")
        return true
    }

    /// Puts `text` in the target field and records it in the history. If the user has moved on, copies
    /// it instead of typing over something else. Returns whether it was inserted.
    @discardableResult
    private func deliver(
        _ text: String,
        session: DictationSession,
        replacing replaced: String = "",
        wasRewrite: Bool = false
    ) async -> Bool {
        record(text, session: session, wasRewrite: wasRewrite)

        guard frontmostPID == session.targetPID else {
            copyInstead(text, session: session, reason: "App changed")
            return false
        }
        let pipeline = session.pipeline
        if session.streamedText.isEmpty {
            let method = await injector.insert(
                text,
                mode: pipeline.insertionMode,
                keepClipboard: pipeline.keepClipboard
            )
            recentInsertion = RecentInsertion(
                text: text, replaced: replaced, appPID: session.targetPID, method: method
            )
            return true
        }
        guard canEditStreamedText(of: session) else {
            copyInstead(text, session: session, reason: "Field changed while dictating")
            return false
        }
        let streamed = session.streamedText
        session.streamedText = ""
        await replaceAtCaret(streamed, with: text, session: session, restoring: replaced)
        return true
    }

    private func replaceAtCaret(
        _ old: String,
        with new: String,
        session: DictationSession,
        restoring replaced: String
    ) async {
        await injector.applyLiveDiff(
            from: old,
            to: new,
            allowPaste: session.pipeline.insertionMode != .unicodeTyping,
            finalClipboard: session.pipeline.keepClipboard ? new : nil
        )
        recentInsertion = RecentInsertion(
            text: new, replaced: replaced, appPID: session.targetPID, method: .typing
        )
    }

    private func copyInstead(_ text: String, session: DictationSession, reason: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text.trimmingCharacters(in: .whitespaces), forType: .string)
        session.notice = "\(reason) · text copied to clipboard"
    }

    private func record(_ text: String, session: DictationSession, wasRewrite: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.append(
            TranscriptRecord(
                text: trimmed,
                durationSeconds: session.duration,
                appName: session.context.appName,
                wasRewrite: wasRewrite
            )
        )
    }

    private func watchForCorrections(to finalText: String) {
        let target = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let handleLearned: @MainActor (DetectedCorrection) -> Void = { [weak self] correction in
            guard let self else { return }
            self.learner.cancel()
            self.keyboardLearner.cancel()
            let isRule = correction.isSafeAsRule
            self.vocabulary.add(
                spoken: isRule ? correction.spoken : nil,
                replacement: correction.replacement,
                source: .learned
            )
            self.showNotice(
                isRule
                    ? "Learned: \(correction.spoken) → \(correction.replacement)"
                    : "Learned: \(correction.replacement)"
            )
        }
        let window = settings.autoLearnWindowSeconds
        learner.observePostInsertion(insertedText: target, windowSeconds: window, onLearned: handleLearned)
        keyboardLearner.arm(insertedText: target, windowSeconds: window, onLearned: handleLearned)
    }

    private func rewriteSelection(_ selected: String, instruction: String, session: DictationSession) async {
        let config = session.pipeline.cleanupConfig
        guard TextCleanupEngine.hasUsableLLM(config: config) else {
            session.notice = "Set up AI Cleanup in Settings to use Rewrite"
            return
        }
        let rewritten = await TextCleanupEngine.rewrite(
            selectedText: selected,
            instruction: instruction,
            style: session.context.styleProfile,
            config: config
        )
        guard !session.isCancelled else { return }
        guard let rewritten, !rewritten.isEmpty else {
            session.notice = "Rewrite failed · check AI Cleanup settings"
            return
        }
        if await deliver(rewritten, session: session, replacing: selected, wasRewrite: true) {
            session.notice = "Rewritten · say \"undo that\" to revert"
        }
    }

    // MARK: - Voice Commands

    private func recentInsertion(for pid: pid_t?) -> RecentInsertion? {
        guard let recent = recentInsertion,
              recent.appPID == pid,
              Date().timeIntervalSince(recent.insertedAt) <= 90 else {
            return nil
        }
        return recent
    }

    /// Longest text edited with individual backspaces.
    private static let maxKeystrokeEdit = 600

    /// Replaces the last dictation with `text` ("" to remove it). Returns false if that isn't safe.
    private func replaceRecent(
        _ recent: RecentInsertion,
        with text: String,
        session: DictationSession,
        restoring replaced: String
    ) async -> Bool {
        guard recent.isUntouched || caretFollows(recent.text) else { return false }

        if recent.method != .paste && recent.text.count <= Self.maxKeystrokeEdit {
            await replaceAtCaret(recent.text, with: text, session: session, restoring: replaced)
        } else {
            await injector.sendUndo()
            if !text.isEmpty {
                try? await Task.sleep(for: .milliseconds(40))
                let method = await injector.insert(
                    text,
                    mode: session.pipeline.insertionMode,
                    keepClipboard: session.pipeline.keepClipboard
                )
                recentInsertion = RecentInsertion(
                    text: text, replaced: replaced, appPID: session.targetPID, method: method
                )
            }
        }
        if text.isEmpty { recentInsertion = nil }
        return true
    }

    private func executeVoiceCommand(_ intent: VoiceCommandIntent, session: DictationSession) async {
        let pipeline = session.pipeline
        // Commands act on whatever is focused, so stop if that is no longer where they were spoken.
        guard await eraseStreamedText(of: session) else {
            session.notice = "Command ignored · field changed"
            return
        }
        let recent = recentInsertion(for: session.targetPID)
        let movedNotice = "Text changed since · nothing was edited"

        switch intent {
        case .undoLast:
            guard let recent else {
                await injector.sendUndo()
                session.notice = "Sent Undo"
                return
            }
            // A paste is undone with ⌘Z, which also brings back what it replaced.
            let original = recent.method == .paste ? "" : recent.replaced
            guard await replaceRecent(recent, with: original, session: session, restoring: "") else {
                session.notice = movedNotice
                return
            }
            recentInsertion = nil
            session.notice = "Undid last dictation"

        case .replaceLast(let newText):
            guard let recent else {
                session.notice = "Nothing recent to replace"
                return
            }
            let outcome = await pipeline.clean(newText, style: session.context.styleProfile)
            guard !session.isCancelled else { return }
            reportCleanupFailure(outcome, session: session)
            let formatted = pipeline.format(outcome.text, context: session.context, atCaret: false)
            guard !formatted.isEmpty else { return }
            await replaceRecent(recent, withEdited: formatted, session: session, notice: "Replaced last dictation")

        case .rewriteLast(let instruction):
            guard let recent else {
                session.notice = "Nothing recent to rewrite"
                return
            }
            guard TextCleanupEngine.hasUsableLLM(config: pipeline.cleanupConfig) else {
                session.notice = "Set up AI Cleanup in Settings to rewrite"
                return
            }
            let rewritten = await TextCleanupEngine.rewrite(
                selectedText: recent.text.trimmingCharacters(in: .whitespacesAndNewlines),
                instruction: instruction,
                style: session.context.styleProfile,
                config: pipeline.cleanupConfig
            )
            guard !session.isCancelled else { return }
            guard let rewritten, !rewritten.isEmpty else {
                session.notice = "Rewrite failed · check AI Cleanup settings"
                return
            }
            await replaceRecent(
                recent,
                withEdited: rewritten,
                session: session,
                notice: "Rewritten · say \"undo that\" to revert"
            )

        case .deleteLastWord:
            await injector.deleteLastWord()
            recentInsertion = nil
            session.notice = "Deleted last word"

        case .deleteLastSentence:
            guard let count = lastSentenceLength(recent: recent) else {
                session.notice = "No sentence found to delete"
                return
            }
            await injector.deleteBackward(count: count)
            recentInsertion = nil
            session.notice = "Deleted last sentence"

        case .selectLast:
            guard let recent, recent.text.count <= Self.maxKeystrokeEdit,
                  recent.isUntouched || caretFollows(recent.text) else {
                session.notice = "Nothing recent to select"
                return
            }
            await injector.selectBackward(count: recent.text.count)
            // The caret now covers the text, so counting backspaces from it would be wrong.
            recentInsertion?.caretMoved = true
            session.notice = "Selected last dictation"

        case .selectLastSentence:
            guard let count = lastSentenceLength(recent: recent) else {
                session.notice = "No sentence found to select"
                return
            }
            await injector.selectBackward(count: count)
            recentInsertion?.caretMoved = true
            session.notice = "Selected last sentence"

        case .insertBullet(let payload):
            let before = session.context.textBeforeCursor ?? ""
            let prefix = before.isEmpty || before.hasSuffix("\n") ? "- " : "\n- "
            var body = ""
            if let payload, !payload.isEmpty {
                let outcome = await pipeline.clean(payload, style: session.context.styleProfile)
                guard !session.isCancelled else { return }
                reportCleanupFailure(outcome, session: session)
                body = outcome.text
            }
            await deliver(prefix + body, session: session)

        case .insertNewParagraph:
            await deliver("\n\n", session: session)
        }
    }

    /// Swaps the last dictation for edited text, keeping its leading space, once the LLM is done.
    private func replaceRecent(
        _ recent: RecentInsertion,
        withEdited edited: String,
        session: DictationSession,
        notice: String
    ) async {
        let text = (recent.text.hasPrefix(" ") && !edited.hasPrefix(" ") ? " " : "") + edited
        record(text, session: session, wasRewrite: true)

        guard frontmostPID == session.targetPID else {
            copyInstead(text, session: session, reason: "App changed")
            return
        }
        // Read again: the user may have typed while the LLM was working.
        guard let current = recentInsertion, current.text == recent.text,
              await replaceRecent(current, with: text, session: session, restoring: recent.text) else {
            copyInstead(text, session: session, reason: "Text changed")
            return
        }
        session.notice = notice
    }

    /// Characters from the caret back to the start of the last sentence, if short enough to edit.
    private func lastSentenceLength(recent: RecentInsertion?) -> Int? {
        let count: Int
        if let before = FocusedTextField.textBeforeCaret(limit: Self.maxKeystrokeEdit), !before.isEmpty {
            count = TextInjector.lastSentenceLength(in: before)
        } else if let recent, recent.isUntouched {
            count = TextInjector.lastSentenceLength(in: recent.text)
        } else {
            return nil
        }
        return count > 0 && count <= Self.maxKeystrokeEdit ? count : nil
    }

    // MARK: - Cancelling

    /// Drops the current recording while earlier dictations keep processing.
    private func discardRecording() {
        if let session = recordingSession {
            recordingSession = nil
            cancel(session)
            recorder.stopAndDiscard()
        }
        mediaDucking.resumeIfPausedByUs()
        audioLevel = 0
        syncPhase()
    }

    private func abortEverything() {
        let wasRecording = recordingSession != nil
        let sessions = pendingSessions + [recordingSession].compactMap { $0 }
        recordingSession = nil
        trailingSession = nil
        pendingSessions = []

        sessions.forEach(cancel)
        recorder.stopAndDiscard()
        mediaDucking.resumeIfPausedByUs()
        audioLevel = 0
        syncPhase()

        if wasRecording && settings.enableSoundEffects {
            soundFeedback.play(.cancel)
        }
    }

    private func cancel(_ session: DictationSession) {
        session.isCancelled = true
        session.liveTask?.cancel()
        session.finalTask?.cancel()
        Task { @MainActor in
            _ = await self.eraseStreamedText(of: session)
        }
    }

    // MARK: - Status

    /// Brings the published phase and the pill in line with the state machine.
    private func syncPhase() {
        phase = stateMachine.phase
        hotkeyMonitor.setDictationActive(phase != .idle)
        switch phase {
        case .recording:
            setPill(recordingSession?.isRewrite == true ? .rewriting : .listening)
        case .transcribing:
            setPill(.transcribing)
        case .idle:
            setPill(.hidden)
        }
    }

    private func setPill(_ mode: PillMode) {
        noticeTask?.cancel()
        guard pillMode != mode else { return }
        pillMode = mode
        if mode == .hidden {
            pillController.hide()
        } else {
            pillController.show(mode: mode)
        }
    }

    private func showNotice(_ message: String) {
        // The waveform is more important than a message while the user is speaking.
        guard phase != .recording else { return }
        setPill(.notice(message))
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self, !Task.isCancelled else { return }
            self.syncPhase()
        }
    }
}
