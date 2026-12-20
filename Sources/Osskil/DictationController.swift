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
    private var stabilizer = LiveStreamStabilizer()
    private var transcriptionTask: Task<Void, Never>?
    private var liveStreamTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var permissionPollTask: Task<Void, Never>?
    private var recordingStartedAt: Date?
    private var activeContext = AppContextSnapshot()
    private var targetAppPID: pid_t?
    private var isRewriteSession = false
    private var lastStreamedText = ""
    private var lastInsertedText = ""
    private var lastInsertedAppPID: pid_t?
    private var lastInsertedAt: Date?
    private var lastInsertedViaPaste = false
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

    public func copyRecord(_ record: TranscriptRecord) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(record.text, forType: .string)
    }

    // MARK: - Setup

    private func setupBindings() {
        hotkeyMonitor.isDictationActive = { [weak self] in
            guard let self else { return false }
            return self.phase != .idle
        }

        hotkeyMonitor.onEvent = { [weak self] event in
            self?.handleHotkeyEvent(event)
        }

        hotkeyMonitor.shouldTrackKeystrokes = { [weak self] in
            self?.keyboardLearner.isArmed ?? false
        }

        hotkeyMonitor.onKeystroke = { [weak self] keystroke in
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
                }
            }
        }
    }

    // MARK: - State Machine Execution

    private func handleHotkeyEvent(_ event: HotkeyEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let action: DictationAction?
        switch event {
        case .holdModifierChanged(let isDown):
            action = stateMachine.handleHoldModifierChanged(
                isDown: isDown,
                now: now,
                minHold: settings.minHoldSeconds
            )
        case .otherKeyOrModifierPressed:
            action = stateMachine.handleOtherKeyOrModifierPressed()
        case .toggleTriggered:
            action = stateMachine.handleToggle(now: now)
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
        case .cancel:
            abortEverything(playSound: phase == .recording)
        }
    }

    private func beginRecording() {
        noticeTask?.cancel()
        learner.cancel()
        keyboardLearner.cancel()
        stabilizer.reset()

        guard case .ready = modelState else {
            stateMachine.markRecordingFailed()
            phase = .idle
            switch modelState {
            case .loading:
                showNotice("Model still loading…")
            case .missing:
                showNotice("No speech model found. Open Settings.")
            default:
                showNotice("Speech model unavailable")
            }
            return
        }

        if Permissions.microphoneStatus == .notDetermined {
            stateMachine.markRecordingFailed()
            phase = .idle
            Task {
                let granted = await Permissions.requestMicrophoneAccess()
                self.refreshPermissions()
                if !granted {
                    self.showNotice("Microphone access denied")
                }
            }
            return
        }

        activeContext = ContextInspector.capture(enableDevContext: settings.enableDevContext)
        targetAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        lastStreamedText = ""
        isRewriteSession = settings.enableSelectionRewrite
            && (activeContext.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) >= 2

        let deviceUID = AudioDeviceManager.resolveDeviceUID(
            preferredName: settings.inputDeviceName,
            fallbackOnClamshell: settings.fallbackOnClamshell
        )

        do {
            if settings.autoPauseMedia {
                mediaDucking.pauseIfPlaying()
            }
            if settings.enableSoundEffects {
                soundFeedback.play(isRewriteSession ? .rewriteStart : .start)
            }

            try recorder.start(deviceUID: deviceUID) { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .recording else { return }
                    self.audioLevel = self.audioLevel * 0.35 + level * 0.65
                    self.pillController.updateLevel(self.audioLevel)
                }
            }
            recordingStartedAt = Date()
            phase = .recording
            audioLevel = 0
            let mode: PillMode = isRewriteSession ? .rewriting : .listening
            pillMode = mode
            pillController.show(mode: mode)

            if settings.enableLiveStreaming && !isRewriteSession {
                startLiveStreamingLoop()
            }
        } catch {
            mediaDucking.resumeIfPausedByUs()
            stateMachine.markRecordingFailed()
            phase = .idle
            showNotice(error.localizedDescription)
        }
    }

    private func recentInsertedText(for pid: pid_t?) -> String? {
        guard !lastInsertedText.isEmpty,
              let insertedAt = lastInsertedAt,
              Date().timeIntervalSince(insertedAt) <= 90 else {
            return nil
        }
        if let pid, let lastPID = lastInsertedAppPID, pid != lastPID {
            return nil
        }
        return lastInsertedText
    }

    private func recordInserted(text: String, appPID: pid_t?, viaPaste: Bool) {
        lastInsertedText = text
        lastInsertedAppPID = appPID
        lastInsertedAt = Date()
        lastInsertedViaPaste = viaPaste
    }

    private func clearRecentInserted() {
        lastInsertedText = ""
        lastInsertedAppPID = nil
        lastInsertedAt = nil
        lastInsertedViaPaste = false
    }

    private func startLiveStreamingLoop() {
        liveStreamTask?.cancel()
        let context = activeContext
        let expectedPID = targetAppPID
        let language = settings.language
        let trimSilence = settings.enableVADTrimming
        let smartSpacing = settings.enableSmartSpacing
        let perAppStyle = settings.enablePerAppStyle
        let removeFillers = settings.removeFillers
        let resolveSelfCorrections = settings.resolveSelfCorrections
        let phoneticEnabled = settings.enablePhoneticMatching
        let voiceCommandsEnabled = settings.enableVoiceCommands
        let hasRecent = recentInsertedText(for: expectedPID) != nil

        let vocabPrompt = vocabulary.buildWhisperPrompt(basePrompt: settings.prompt)
        let contextHints = (settings.enableContextPrompt && context.bundleID != Bundle.main.bundleIdentifier)
            ? context.promptHints
            : []
        let fullPrompt = ([vocabPrompt] + contextHints).filter { !$0.isEmpty }.joined(separator: ", ")
        let vocabTerms = vocabulary.entries.map(\.replacement)
        let codeIdents = (settings.enableDevContext && context.bundleID != Bundle.main.bundleIdentifier)
            ? context.codeIdentifiers
            : []
        let protectedWords = Set((vocabTerms + contextHints + codeIdents).map { $0.lowercased() })

        // Parakeet runs ~50ms per tick; Whisper needs slightly more breathing room.
        let pollIntervalMs = (speechEngine.activeKind == .parakeet) ? 340 : 750

        liveStreamTask = Task { @MainActor [weak self] in
            var lastSampleCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(pollIntervalMs))
                guard let self, !Task.isCancelled, self.phase == .recording else { return }

                // Stop streaming into the field if the user switched apps mid-recording.
                if let expectedPID,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                    continue
                }

                let snap = self.recorder.snapshot()
                let windowStart = self.stabilizer.committedSampleOffset
                let windowLen = snap.count - windowStart
                // Wait for at least ~0.45s in the active window and ~0.22s of new audio since last pass.
                guard windowLen >= 7_200, snap.count - lastSampleCount >= 3_500 else { continue }
                lastSampleCount = snap.count

                let windowSamples = windowStart > 0 ? Array(snap[windowStart...]) : snap

                do {
                    let raw = try await self.speechEngine.transcribe(
                        samples: windowSamples,
                        language: language,
                        prompt: fullPrompt.isEmpty ? nil : fullPrompt,
                        trimSilence: trimSilence
                    )
                    guard !Task.isCancelled, self.phase == .recording else { return }
                    if let expectedPID,
                       NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
                        continue
                    }

                    // Don't stream partial voice commands into the text box.
                    if voiceCommandsEnabled && VoiceCommandEngine.looksLikeCommandPrefix(raw, hasRecentDictation: hasRecent) {
                        continue
                    }

                    var processed = self.vocabulary.applyReplacements(to: raw)
                    if phoneticEnabled {
                        processed = PhoneticVocabularyMatcher.apply(
                            to: processed,
                            vocabularyTerms: vocabTerms,
                            contextIdentifiers: codeIdents
                        )
                    }
                    let ruleCleaned = RuleBasedCleanup.clean(
                        processed,
                        removeFillers: removeFillers,
                        resolveSelfCorrections: resolveSelfCorrections
                    )
                    let stabilized = self.stabilizer.update(windowHypothesis: ruleCleaned)
                    self.stabilizer.commitWindowIfLong(
                        totalSamples: snap,
                        currentWindowText: ruleCleaned
                    )

                    let formatted = ContextFormatter.format(
                        stabilized,
                        context: context,
                        enableSmartSpacing: smartSpacing,
                        enablePerAppStyle: perAppStyle,
                        protectedWords: protectedWords
                    )

                    guard formatted != self.lastStreamedText else { continue }
                    let previous = self.lastStreamedText
                    self.lastStreamedText = formatted
                    await self.injector.applyLiveDiff(from: previous, to: formatted)
                } catch {
                    // Ignore cancellation or transient live pass errors; final pass handles the full clip.
                }
            }
        }
    }

    private func finishRecordingAndTranscribe() {
        liveStreamTask?.cancel()
        liveStreamTask = nil
        speechEngine.cancelCurrent()

        let alreadyStreamed = lastStreamedText
        lastStreamedText = ""
        let finalStabilizer = stabilizer
        stabilizer.reset()

        let elapsed = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        recordingStartedAt = nil
        audioLevel = 0

        if settings.enableSoundEffects {
            soundFeedback.play(.stop)
        }

        phase = .transcribing
        pillMode = .transcribing
        pillController.show(mode: .transcribing)

        let context = activeContext
        let expectedPID = targetAppPID
        let rewriteMode = isRewriteSession
        let language = settings.language
        let trimSilence = settings.enableVADTrimming
        let insertionMode = settings.insertionMode
        let keepClipboard = settings.keepClipboard
        let autoLearn = settings.autoLearnCorrections
        let autoLearnWindow = settings.autoLearnWindowSeconds
        let cleanupConfig = settings.cleanupConfig
        let smartSpacing = settings.enableSmartSpacing
        let perAppStyle = settings.enablePerAppStyle
        let phoneticEnabled = settings.enablePhoneticMatching
        let voiceCommandsEnabled = settings.enableVoiceCommands
        let recentDictation = recentInsertedText(for: expectedPID)
        let recentWasPaste = lastInsertedViaPaste

        var promptParts: [String] = []
        let vocabPrompt = vocabulary.buildWhisperPrompt(basePrompt: settings.prompt)
        if !vocabPrompt.isEmpty { promptParts.append(vocabPrompt) }
        let contextHints = (settings.enableContextPrompt && context.bundleID != Bundle.main.bundleIdentifier)
            ? context.promptHints
            : []
        if !contextHints.isEmpty { promptParts.append(contextHints.joined(separator: ", ")) }
        let fullPrompt = promptParts.joined(separator: ", ")

        let extraPromptTerms = settings.prompt
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Only pass user-configured vocabulary (never window titles) to LLM cleanup,
        // and only when a similar word actually appears in the transcript.
        let vocabTerms = vocabulary.entries.map(\.replacement) + extraPromptTerms
        let codeIdents = (settings.enableDevContext && context.bundleID != Bundle.main.bundleIdentifier)
            ? context.codeIdentifiers
            : []
        let protectedWords = Set((vocabTerms + contextHints + codeIdents).map { $0.lowercased() })

        transcriptionTask?.cancel()
        transcriptionTask = Task { [weak self] in
            guard let self else { return }

            // Brief 160ms trailing capture buffer so final syllables spoken right as the key
            // is released finish arriving through CoreAudio before stopping the recorder.
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, self.phase == .transcribing else {
                self.recorder.stopAndDiscard()
                self.mediaDucking.resumeIfPausedByUs()
                return
            }

            let samples = self.recorder.stop()
            self.mediaDucking.resumeIfPausedByUs()

            guard !samples.isEmpty else {
                self.finishIdle()
                if alreadyStreamed.isEmpty {
                    self.showNotice("No audio captured (check mic)")
                }
                return
            }

            let tailOffset = min(finalStabilizer.committedSampleOffset, samples.count)
            let tailSamples = tailOffset > 0 ? Array(samples[tailOffset...]) : samples

            do {
                let tailRaw = tailSamples.isEmpty
                    ? ""
                    : try await self.speechEngine.transcribe(
                        samples: tailSamples,
                        language: language,
                        prompt: fullPrompt.isEmpty ? nil : fullPrompt,
                        trimSilence: trimSilence
                    )
                guard !Task.isCancelled, self.phase == .transcribing else { return }
                let rawText = finalStabilizer.combineWithFinalTail(tailRaw)

                let stillSameApp = expectedPID == nil
                    || NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID

                guard !rawText.isEmpty else {
                    if !alreadyStreamed.isEmpty && stillSameApp {
                        await self.injector.applyLiveDiff(from: alreadyStreamed, to: "")
                    }
                    self.finishIdle()
                    return
                }

                // Select + Speak Rewrite Mode.
                if rewriteMode, let selected = context.selectedText, !selected.isEmpty {
                    guard TextCleanupEngine.hasUsableLLM(config: cleanupConfig) else {
                        self.finishIdle()
                        self.showNotice("Set up AI Cleanup in Settings to use Rewrite")
                        return
                    }
                    let instruction = self.vocabulary.applyReplacements(to: rawText)
                    if let rewritten = await TextCleanupEngine.rewrite(
                        selectedText: selected,
                        instruction: instruction,
                        style: context.styleProfile,
                        config: cleanupConfig
                    ), !rewritten.isEmpty {
                        guard !Task.isCancelled, self.phase == .transcribing else { return }
                        self.finishIdle()
                        self.injector.insert(rewritten, mode: insertionMode, keepClipboard: keepClipboard)
                        self.recordInserted(
                            text: rewritten,
                            appPID: expectedPID,
                            viaPaste: insertionMode != .unicodeTyping
                        )
                        self.showNotice("Rewritten · say \"undo that\" to revert")
                        self.history.append(
                            TranscriptRecord(
                                text: rewritten,
                                durationSeconds: elapsed,
                                appName: context.appName,
                                wasRewrite: true
                            )
                        )
                        return
                    } else {
                        guard !Task.isCancelled, self.phase == .transcribing else { return }
                        self.finishIdle()
                        self.showNotice("Rewrite failed · check AI Cleanup settings")
                        return
                    }
                }

                // Intent-based Voice Commands (natural phrasing, offline + optional LLM routing).
                if voiceCommandsEnabled,
                   let commandIntent = await VoiceCommandEngine.resolve(
                       transcript: rawText,
                       lastDictation: recentDictation,
                       cleanupConfig: cleanupConfig
                   ) {
                    guard !Task.isCancelled, self.phase == .transcribing else { return }
                    if !alreadyStreamed.isEmpty && stillSameApp {
                        await self.injector.applyLiveDiff(from: alreadyStreamed, to: "")
                    }
                    await self.executeVoiceCommand(
                        commandIntent,
                        recentDictation: recentDictation,
                        recentWasPaste: recentWasPaste,
                        context: context,
                        expectedPID: expectedPID,
                        elapsed: elapsed,
                        vocabTerms: vocabTerms,
                        codeIdents: codeIdents,
                        protectedWords: protectedWords,
                        phoneticEnabled: phoneticEnabled,
                        smartSpacing: smartSpacing,
                        perAppStyle: perAppStyle,
                        insertionMode: insertionMode,
                        keepClipboard: keepClipboard,
                        cleanupConfig: cleanupConfig
                    )
                    return
                }

                // Voice snippet exact match.
                if let snippetExpansion = self.snippets.match(transcript: rawText) {
                    self.finishIdle()
                    if !alreadyStreamed.isEmpty && stillSameApp {
                        await self.injector.applyLiveDiff(from: alreadyStreamed, to: snippetExpansion)
                        self.recordInserted(text: snippetExpansion, appPID: expectedPID, viaPaste: false)
                    } else {
                        self.injector.insert(snippetExpansion, mode: insertionMode, keepClipboard: keepClipboard)
                        self.recordInserted(
                            text: snippetExpansion,
                            appPID: expectedPID,
                            viaPaste: insertionMode != .unicodeTyping
                        )
                    }
                    self.history.append(
                        TranscriptRecord(
                            text: snippetExpansion,
                            durationSeconds: elapsed,
                            appName: context.appName
                        )
                    )
                    return
                }

                // Standard dictation pipeline: dictionary -> phonetic/dev match -> cleanup -> dictionary -> phonetic/dev match -> context spacing/style.
                var dictApplied = self.vocabulary.applyReplacements(to: rawText)
                if phoneticEnabled {
                    dictApplied = PhoneticVocabularyMatcher.apply(
                        to: dictApplied,
                        vocabularyTerms: vocabTerms,
                        contextIdentifiers: codeIdents
                    )
                }
                let cleaned = await TextCleanupEngine.cleanup(
                    dictApplied,
                    style: context.styleProfile,
                    vocabularyTerms: vocabTerms,
                    config: cleanupConfig
                )
                guard !Task.isCancelled, self.phase == .transcribing else { return }

                var postDict = self.vocabulary.applyReplacements(to: cleaned)
                if phoneticEnabled {
                    postDict = PhoneticVocabularyMatcher.apply(
                        to: postDict,
                        vocabularyTerms: vocabTerms,
                        contextIdentifiers: codeIdents
                    )
                }
                let finalText = ContextFormatter.format(
                    postDict,
                    context: context,
                    enableSmartSpacing: smartSpacing,
                    enablePerAppStyle: perAppStyle,
                    protectedWords: protectedWords
                )

                self.finishIdle()

                guard !finalText.isEmpty else {
                    if !alreadyStreamed.isEmpty && stillSameApp {
                        await self.injector.applyLiveDiff(from: alreadyStreamed, to: "")
                    }
                    return
                }

                if !alreadyStreamed.isEmpty && stillSameApp {
                    await self.injector.applyLiveDiff(from: alreadyStreamed, to: finalText)
                    if keepClipboard {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(finalText, forType: .string)
                    }
                    self.recordInserted(text: finalText, appPID: expectedPID, viaPaste: false)
                } else {
                    self.injector.insert(finalText, mode: insertionMode, keepClipboard: keepClipboard)
                    self.recordInserted(
                        text: finalText,
                        appPID: expectedPID,
                        viaPaste: insertionMode != .unicodeTyping
                    )
                }

                self.history.append(
                    TranscriptRecord(
                        text: finalText,
                        durationSeconds: elapsed,
                        appName: context.appName
                    )
                )

                if autoLearn {
                    let learnTarget = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let handleLearned: @MainActor (DetectedCorrection) -> Void = { [weak self] correction in
                        guard let self else { return }
                        self.learner.cancel()
                        self.keyboardLearner.cancel()
                        self.vocabulary.add(
                            spoken: correction.spoken,
                            replacement: correction.replacement,
                            source: .learned
                        )
                        self.showNotice("Learned: \(correction.spoken) → \(correction.replacement)")
                    }
                    self.learner.observePostInsertion(
                        insertedText: learnTarget,
                        windowSeconds: autoLearnWindow,
                        onLearned: handleLearned
                    )
                    self.keyboardLearner.arm(
                        insertedText: learnTarget,
                        windowSeconds: autoLearnWindow,
                        onLearned: handleLearned
                    )
                }
            } catch WhisperEngineError.cancelled {
                // Already reset by abortEverything().
            } catch {
                guard !Task.isCancelled else { return }
                self.finishIdle()
                self.showNotice("Transcription failed")
            }
        }
    }

    private func executeVoiceCommand(
        _ intent: VoiceCommandIntent,
        recentDictation: String?,
        recentWasPaste: Bool,
        context: AppContextSnapshot,
        expectedPID: pid_t?,
        elapsed: TimeInterval,
        vocabTerms: [String],
        codeIdents: [String],
        protectedWords: Set<String>,
        phoneticEnabled: Bool,
        smartSpacing: Bool,
        perAppStyle: Bool,
        insertionMode: TextInsertionMode,
        keepClipboard: Bool,
        cleanupConfig: CleanupConfig
    ) async {
        switch intent {
        case .undoLast:
            finishIdle()
            if let recent = recentDictation, !recentWasPaste, recent.count <= 600 {
                await injector.deleteBackward(count: recent.count)
            } else {
                injector.sendUndo()
            }
            clearRecentInserted()
            showNotice("Undid last dictation")

        case .replaceLast(let newText):
            var dictApplied = vocabulary.applyReplacements(to: newText)
            if phoneticEnabled {
                dictApplied = PhoneticVocabularyMatcher.apply(
                    to: dictApplied,
                    vocabularyTerms: vocabTerms,
                    contextIdentifiers: codeIdents
                )
            }
            let cleaned = await TextCleanupEngine.cleanup(
                dictApplied,
                style: context.styleProfile,
                vocabularyTerms: vocabTerms,
                config: cleanupConfig
            )
            guard !Task.isCancelled, phase == .transcribing else { return }
            var postDict = vocabulary.applyReplacements(to: cleaned)
            if phoneticEnabled {
                postDict = PhoneticVocabularyMatcher.apply(
                    to: postDict,
                    vocabularyTerms: vocabTerms,
                    contextIdentifiers: codeIdents
                )
            }
            let formatted = ContextFormatter.format(
                postDict,
                context: context,
                enableSmartSpacing: false,
                enablePerAppStyle: perAppStyle,
                protectedWords: protectedWords
            )
            finishIdle()
            guard !formatted.isEmpty else { return }

            let leadingSpace = (recentDictation?.hasPrefix(" ") == true) && !formatted.hasPrefix(" ") ? " " : ""
            let finalReplacement = leadingSpace + formatted

            if let recent = recentDictation, !recentWasPaste, recent.count <= 600 {
                await injector.applyLiveDiff(from: recent, to: finalReplacement)
                recordInserted(text: finalReplacement, appPID: expectedPID, viaPaste: false)
            } else {
                injector.sendUndo()
                try? await Task.sleep(for: .milliseconds(40))
                injector.insert(finalReplacement, mode: insertionMode, keepClipboard: keepClipboard)
                recordInserted(
                    text: finalReplacement,
                    appPID: expectedPID,
                    viaPaste: insertionMode != .unicodeTyping
                )
            }
            history.append(
                TranscriptRecord(
                    text: finalReplacement.trimmingCharacters(in: .whitespacesAndNewlines),
                    durationSeconds: elapsed,
                    appName: context.appName,
                    wasRewrite: true
                )
            )
            showNotice("Replaced last dictation")

        case .rewriteLast(let instruction):
            guard let recent = recentDictation, !recent.isEmpty else {
                finishIdle()
                showNotice("Nothing recent to rewrite")
                return
            }
            guard TextCleanupEngine.hasUsableLLM(config: cleanupConfig) else {
                finishIdle()
                showNotice("Set up AI Cleanup in Settings to rewrite")
                return
            }
            let leadingSpace = recent.hasPrefix(" ") ? " " : ""
            let sourceText = recent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rewritten = await TextCleanupEngine.rewrite(
                selectedText: sourceText,
                instruction: instruction,
                style: context.styleProfile,
                config: cleanupConfig
            ), !rewritten.isEmpty else {
                guard !Task.isCancelled, phase == .transcribing else { return }
                finishIdle()
                showNotice("Rewrite failed · check AI Cleanup settings")
                return
            }
            guard !Task.isCancelled, phase == .transcribing else { return }
            finishIdle()

            let finalReplacement = leadingSpace + rewritten
            if !recentWasPaste, recent.count <= 600 {
                await injector.applyLiveDiff(from: recent, to: finalReplacement)
                recordInserted(text: finalReplacement, appPID: expectedPID, viaPaste: false)
            } else {
                injector.sendUndo()
                try? await Task.sleep(for: .milliseconds(40))
                injector.insert(finalReplacement, mode: insertionMode, keepClipboard: keepClipboard)
                recordInserted(
                    text: finalReplacement,
                    appPID: expectedPID,
                    viaPaste: insertionMode != .unicodeTyping
                )
            }
            history.append(
                TranscriptRecord(
                    text: rewritten,
                    durationSeconds: elapsed,
                    appName: context.appName,
                    wasRewrite: true
                )
            )
            showNotice("Rewritten · say \"undo that\" to revert")

        case .deleteLastWord:
            finishIdle()
            injector.deleteLastWord()
            clearRecentInserted()
            showNotice("Deleted last word")

        case .deleteLastSentence:
            finishIdle()
            let count: Int
            if let before = context.textBeforeCursor, !before.isEmpty {
                count = TextInjector.lastSentenceLength(in: before)
            } else if let recent = recentDictation {
                count = recent.count
            } else {
                count = 0
            }
            if count > 0 && count <= 600 {
                await injector.deleteBackward(count: count)
            } else {
                injector.sendUndo()
            }
            clearRecentInserted()
            showNotice("Deleted last sentence")

        case .selectLast:
            finishIdle()
            if let recent = recentDictation, !recent.isEmpty, recent.count <= 600 {
                await injector.selectBackward(count: recent.count)
                showNotice("Selected last dictation")
            } else {
                showNotice("Nothing recent to select")
            }

        case .selectLastSentence:
            finishIdle()
            let count: Int
            if let before = context.textBeforeCursor, !before.isEmpty {
                count = TextInjector.lastSentenceLength(in: before)
            } else if let recent = recentDictation {
                count = recent.count
            } else {
                count = 0
            }
            if count > 0 && count <= 600 {
                await injector.selectBackward(count: count)
                showNotice("Selected last sentence")
            } else {
                showNotice("No sentence found to select")
            }

        case .insertBullet(let payload):
            let prefix: String
            if let before = context.textBeforeCursor,
               !before.isEmpty,
               !before.hasSuffix("\n") {
                prefix = "\n- "
            } else {
                prefix = "- "
            }
            var body = ""
            if let payload, !payload.isEmpty {
                var processed = vocabulary.applyReplacements(to: payload)
                if phoneticEnabled {
                    processed = PhoneticVocabularyMatcher.apply(
                        to: processed,
                        vocabularyTerms: vocabTerms,
                        contextIdentifiers: codeIdents
                    )
                }
                let cleaned = await TextCleanupEngine.cleanup(
                    processed,
                    style: context.styleProfile,
                    vocabularyTerms: vocabTerms,
                    config: cleanupConfig
                )
                guard !Task.isCancelled, phase == .transcribing else { return }
                body = vocabulary.applyReplacements(to: cleaned)
                if phoneticEnabled {
                    body = PhoneticVocabularyMatcher.apply(
                        to: body,
                        vocabularyTerms: vocabTerms,
                        contextIdentifiers: codeIdents
                    )
                }
            }
            let finalText = prefix + body
            finishIdle()
            injector.insert(finalText, mode: insertionMode, keepClipboard: keepClipboard)
            recordInserted(
                text: finalText,
                appPID: expectedPID,
                viaPaste: insertionMode != .unicodeTyping
            )
            if !body.isEmpty {
                history.append(
                    TranscriptRecord(
                        text: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
                        durationSeconds: elapsed,
                        appName: context.appName
                    )
                )
            }

        case .insertNewParagraph:
            finishIdle()
            let text = "\n\n"
            injector.insert(text, mode: insertionMode, keepClipboard: keepClipboard)
            recordInserted(text: text, appPID: expectedPID, viaPaste: insertionMode != .unicodeTyping)
        }
    }

    private func finishIdle() {
        stateMachine.markTranscriptionFinished()
        phase = .idle
        isRewriteSession = false
        targetAppPID = nil
        pillMode = .hidden
        pillController.hide()
    }

    private func abortEverything(playSound: Bool) {
        liveStreamTask?.cancel()
        liveStreamTask = nil
        let streamedToErase = lastStreamedText
        lastStreamedText = ""
        let expectedPID = targetAppPID
        targetAppPID = nil

        recorder.stopAndDiscard()
        mediaDucking.resumeIfPausedByUs()
        speechEngine.cancelCurrent()
        transcriptionTask?.cancel()
        transcriptionTask = nil
        recordingStartedAt = nil
        isRewriteSession = false
        audioLevel = 0
        phase = .idle
        pillMode = .hidden
        pillController.hide()

        if !streamedToErase.isEmpty,
           expectedPID == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID {
            Task { @MainActor in
                await self.injector.applyLiveDiff(from: streamedToErase, to: "")
            }
        }
        if playSound && settings.enableSoundEffects {
            soundFeedback.play(.cancel)
        }
    }

    private func showNotice(_ message: String) {
        noticeTask?.cancel()
        pillMode = .notice(message)
        pillController.show(mode: .notice(message))
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self, !Task.isCancelled else { return }
            if case .notice = self.pillMode {
                self.pillMode = .hidden
                self.pillController.hide()
            }
        }
    }
}
