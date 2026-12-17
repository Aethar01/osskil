import AVFoundation
import Carbon.HIToolbox
import Foundation
import Testing
@testable import OsskilCore

@Suite("TranscriptCleaner")
struct TranscriptCleanerTests {
    @Test("strips whisper bracket and paren markers and normalizes whitespace")
    func stripsArtifacts() {
        #expect(TranscriptCleaner.clean("  [BLANK_AUDIO]  ") == "")
        #expect(TranscriptCleaner.clean("(wind blowing) Hello   world! [MUSIC]") == "Hello world!")
        #expect(TranscriptCleaner.clean("Hello (cough) there\n\t [inaudible] friend.") == "Hello there friend.")
        #expect(TranscriptCleaner.clean("Clean text.") == "Clean text.")
    }
}

@Suite("HoldKeyStateMachine")
struct HoldKeyStateMachineTests {
    @Test("drops taps shorter than minHold")
    func shortTapIsCancelled() {
        var sm = HoldKeyStateMachine()
        #expect(sm.handleHoldModifierChanged(isDown: true, now: 10.0, minHold: 0.3) == .startRecording)
        #expect(sm.phase == .recording)

        #expect(sm.handleHoldModifierChanged(isDown: false, now: 10.15, minHold: 0.3) == .cancel)
        #expect(sm.phase == .idle)
        #expect(sm.isHolding == false)
    }

    @Test("long hold stops and transcribes")
    func longHoldTranscribes() {
        var sm = HoldKeyStateMachine()
        #expect(sm.handleHoldModifierChanged(isDown: true, now: 1.0, minHold: 0.3) == .startRecording)
        #expect(sm.handleHoldModifierChanged(isDown: false, now: 2.2, minHold: 0.3) == .stopAndTranscribe)
        #expect(sm.phase == .transcribing)

        sm.markTranscriptionFinished()
        #expect(sm.phase == .idle)
    }

    @Test("chord with another key cancels hold-to-talk")
    func chordCancelsHold() {
        var sm = HoldKeyStateMachine()
        #expect(sm.handleHoldModifierChanged(isDown: true, now: 5.0, minHold: 0.3) == .startRecording)
        #expect(sm.handleOtherKeyOrModifierPressed() == .cancel)
        #expect(sm.phase == .idle)
        // Releasing the modifier afterwards should do nothing.
        #expect(sm.handleHoldModifierChanged(isDown: false, now: 5.5, minHold: 0.3) == nil)
    }

    @Test("hands-free toggle starts and stops regardless of minHold")
    func handsFreeToggle() {
        var sm = HoldKeyStateMachine()
        #expect(sm.handleToggle(now: 1.0) == .startRecording)
        #expect(sm.phase == .recording)
        #expect(sm.isHolding == false)

        // Pressing keys while in hands-free mode should NOT cancel.
        #expect(sm.handleOtherKeyOrModifierPressed() == nil)
        #expect(sm.phase == .recording)

        #expect(sm.handleToggle(now: 1.05) == .stopAndTranscribe)
        #expect(sm.phase == .transcribing)
    }

    @Test("escape cancels recording and transcribing")
    func escapeCancelsActivePhases() {
        var sm = HoldKeyStateMachine()
        #expect(sm.handleCancel() == nil)

        _ = sm.handleToggle(now: 1.0)
        #expect(sm.handleCancel() == .cancel)
        #expect(sm.phase == .idle)

        _ = sm.handleToggle(now: 2.0)
        _ = sm.handleToggle(now: 3.0)
        #expect(sm.phase == .transcribing)
        #expect(sm.handleCancel() == .cancel)
        #expect(sm.phase == .idle)
    }
}

@Suite("SettingsStore")
@MainActor
struct SettingsStoreTests {
    @Test("persists and reloads user preferences")
    func persistsPreferences() {
        let suiteName = "com.osskil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        store.holdKey = .rightCommand
        store.minHoldSeconds = 0.45
        store.language = "es"
        store.prompt = "Osskil, SwiftUI"
        store.keepClipboard = true

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.holdKey == .rightCommand)
        #expect(reloaded.minHoldSeconds == 0.45)
        #expect(reloaded.language == "es")
        #expect(reloaded.prompt == "Osskil, SwiftUI")
        #expect(reloaded.keepClipboard == true)
    }
}

@Suite("VocabularyStore")
@MainActor
struct VocabularyStoreTests {
    @Test("applies longest-first word-boundary replacements and builds Whisper prompt")
    func replacementsAndPrompt() {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("osskil-dict-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = VocabularyStore(fileURL: tempFile)
        store.add(spoken: "os skill", replacement: "Osskil")
        store.add(spoken: "whisper flow", replacement: "Wispr Flow")
        store.add(replacement: "Hyprland")

        let out = store.applyReplacements(to: "I love OS skill more than Whisper Flow because it's local.")
        #expect(out == "I love Osskil more than Wispr Flow because it's local.")

        let prompt = store.buildWhisperPrompt(basePrompt: "Hammerspoon")
        #expect(prompt.contains("Hammerspoon"))
        #expect(prompt.contains("Osskil"))
        #expect(prompt.contains("Wispr Flow"))
        #expect(prompt.contains("Hyprland"))

        // Verify persistence across reloads.
        let reloaded = VocabularyStore(fileURL: tempFile)
        #expect(reloaded.entries.count == 3)
    }
}

@Suite("CorrectionDetector")
struct CorrectionDetectorTests {
    @Test("detects spelling and capitalization fixes while ignoring unrelated rewrites")
    func detectsRealCorrections() {
        let c1 = CorrectionDetector.detect(
            inserted: "Let's build os skill in Swift",
            edited: "Let's build Osskil in Swift"
        )
        #expect(c1 == DetectedCorrection(spoken: "os skill", replacement: "Osskil"))

        let c2 = CorrectionDetector.detect(
            inserted: "Trying whisper flow style dictation",
            edited: "Trying Wispr Flow style dictation"
        )
        #expect(c2 == DetectedCorrection(spoken: "whisper flow", replacement: "Wispr Flow"))

        let c3 = CorrectionDetector.detect(
            inserted: "Running on hyper land today",
            edited: "Running on Hyprland today"
        )
        #expect(c3 == DetectedCorrection(spoken: "hyper land", replacement: "Hyprland"))

        // Unrelated rephrase should NOT be learned.
        let rephrase = CorrectionDetector.detect(
            inserted: "Let's eat pizza tonight",
            edited: "Let's eat sushi tonight"
        )
        #expect(rephrase == nil)

        // Pure deletion should NOT be learned.
        let deletion = CorrectionDetector.detect(
            inserted: "Hello world friend",
            edited: "Hello friend"
        )
        #expect(deletion == nil)

        // Plain grammatical inflections on lowercase words should NOT be learned.
        #expect(CorrectionDetector.detect(inserted: "Check the file", edited: "Check the files") == nil)
        #expect(CorrectionDetector.detect(inserted: "It work well", edited: "It worked well") == nil)
        #expect(CorrectionDetector.detect(inserted: "We try that", edited: "We tried that") == nil)

        // Proper noun / casing fixes still learn cleanly.
        #expect(CorrectionDetector.detect(inserted: "Hi Elliot", edited: "Hi Elliott") == DetectedCorrection(spoken: "Elliot", replacement: "Elliott"))
    }

    @Test("extracts edited slice from surrounding field context")
    func extractsEditedSlice() {
        let postInsert = "Earlier note. Let's build os skill today. Next line."
        let afterEdit = "Earlier note. Let's build Osskil today. Next line."
        let slice = CorrectionDetector.extractEditedSlice(
            postInsertField: postInsert,
            inserted: "Let's build os skill today.",
            afterField: afterEdit
        )
        #expect(slice == "Let's build Osskil today.")
    }
}

@Suite("AudioDeviceManager")
struct AudioDeviceManagerTests {
    @Test("filters out CADefaultDeviceAggregate internal devices")
    func filtersAggregateDevices() {
        let devices = AudioDeviceManager.listInputDevices()
        #expect(!devices.contains { $0.name.hasPrefix("CADefaultDeviceAggregate") })
    }
}

@Suite("AudioTrimmer")
struct AudioTrimmerTests {
    @Test("trims leading/trailing silence and returns empty on pure silence")
    func trimsSilence() {
        let pureSilence = [Float](repeating: 0, count: 16_000)
        #expect(AudioTrimmer.trimSilence(pureSilence).isEmpty)

        // 1s silence + 0.5s speech tone + 1s silence = 2.5s total
        let lead = [Float](repeating: 0, count: 16_000)
        let speech = (0..<8_000).map { Float(sin(Double($0) * 0.1)) * 0.1 }
        let trail = [Float](repeating: 0, count: 16_000)
        let trimmed = AudioTrimmer.trimSilence(lead + speech + trail)
        // Should be roughly 0.5s speech + ~0.28s padding (well under original 40,000 samples).
        #expect(trimmed.count >= 8_000)
        #expect(trimmed.count < 18_000)
    }
}

@Suite("ContextFormatter")
struct ContextFormatterTests {
    @Test("adds smart spacing, mid-sentence lowercasing, and chat style rules")
    @MainActor
    func smartSpacingAndStyles() {
        #expect(ContextInspector.classifyApp(bundleID: "com.mitchellh.ghostty", appName: "Ghostty") == .code)
        #expect(ContextInspector.classifyApp(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack") == .chat)
        #expect(ContextInspector.classifyApp(bundleID: "com.apple.mail", appName: "Mail") == .prose)

        // Mid-sentence continuation adds space and lowercases normal opening word.
        let ctx = AppContextSnapshot(
            appName: "Notes",
            styleProfile: .prose,
            textBeforeCursor: "We should ship"
        )
        let formatted = ContextFormatter.format(
            "This tomorrow.",
            context: ctx,
            enableSmartSpacing: true,
            enablePerAppStyle: true
        )
        #expect(formatted == " this tomorrow.")

        // Preserves protected dictionary words and acronyms mid-sentence.
        let formattedProtected = ContextFormatter.format(
            "Osskil works great.",
            context: ctx,
            enableSmartSpacing: true,
            enablePerAppStyle: true,
            protectedWords: ["osskil"]
        )
        #expect(formattedProtected == " Osskil works great.")

        // Chat profile strips trailing period on short single-sentence replies.
        let chatCtx = AppContextSnapshot(appName: "Slack", styleProfile: .chat)
        let chatOut = ContextFormatter.format(
            "Sounds good to me.",
            context: chatCtx,
            enableSmartSpacing: true,
            enablePerAppStyle: true
        )
        #expect(chatOut == "Sounds good to me")

        // Window title extracts useful prompt hints.
        let devCtx = AppContextSnapshot(windowTitle: "DictationController.swift — osskil")
        #expect(devCtx.promptHints.contains("DictationController.swift"))
        #expect(devCtx.promptHints.contains("osskil"))
    }
}

@Suite("RuleBasedCleanup")
struct RuleBasedCleanupTests {
    @Test("removes fillers, stutters, self-corrections, and applies spoken newlines")
    func cleansSpeech() {
        #expect(RuleBasedCleanup.clean("Um, let's uh ship this today.") == "Let's ship this today.")
        #expect(RuleBasedCleanup.clean("I went to the the store.") == "I went to the store.")
        #expect(RuleBasedCleanup.clean("Let's meet Tuesday, actually make that Wednesday.") == "Let's meet Wednesday.")
        #expect(RuleBasedCleanup.clean("First line new line second line") == "First line\nsecond line")
    }

    @Test("filters unrelated vocabulary terms and rejects hallucinated extra words")
    func preventsHallucinations() {
        let irrelevant = TextCleanupEngine.filterRelevantTerms(["Osskil", "Kubernetes"], for: "Hello my name is Elliott")
        #expect(irrelevant.isEmpty)

        let relevant = TextCleanupEngine.filterRelevantTerms(["Osskil", "Kubernetes"], for: "Let's test oskil today")
        #expect(relevant == ["Osskil"])

        let hallucinated = TextCleanupEngine.sanitizeCleanupOutput(
            "Hello, my name is Elliot Osskil.",
            original: "Hello, my name is Elliot."
        )
        #expect(hallucinated == nil)

        let validCleanup = TextCleanupEngine.sanitizeCleanupOutput(
            "Hello, my name is Elliott.",
            original: "Hello, my name is Elliot."
        )
        #expect(validCleanup == "Hello, my name is Elliott.")

        // Rejects silent trailing truncation when no filler/self-correction cue was spoken.
        let truncated = TextCleanupEngine.sanitizeCleanupOutput(
            "Please send me the deck.",
            original: "Please send me the deck before Friday afternoon."
        )
        #expect(truncated == nil)

        // Still allows genuine self-corrections that shorten the sentence.
        let selfCorrected = TextCleanupEngine.sanitizeCleanupOutput(
            "Let's meet Wednesday.",
            original: "Let's meet Tuesday, actually make that Wednesday."
        )
        #expect(selfCorrected == "Let's meet Wednesday.")
    }
}

@Suite("SnippetStore & VoiceCommands")
@MainActor
struct SnippetAndCommandTests {
    @Test("matches triggers and detects scratch-that undo command")
    func snippetsAndUndo() {
        #expect(BuiltInVoiceCommand.detect(in: "Scratch that.") == .scratchThat)
        #expect(BuiltInVoiceCommand.detect(in: "undo that!") == .scratchThat)
        #expect(BuiltInVoiceCommand.detect(in: "hello world") == nil)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("osskil-snippets-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = SnippetStore(fileURL: tempFile)
        store.add(trigger: "my email", expansion: "elliott@example.com")
        #expect(store.match(transcript: "My email.") == "elliott@example.com")
        #expect(store.match(transcript: "send my email") == nil)

        #expect(SpeechEngineKind.detect(fromModelPath: "/tmp/ggml-parakeet-tdt-0.6b-v3-q8_0.bin") == .parakeet)
        #expect(SpeechEngineKind.detect(fromModelPath: "/tmp/ggml-large-v3-turbo-q5_0.bin") == .whisper)
    }
}

@Suite("LiveTextDiff")
struct LiveTextDiffTests {
    @Test("computes minimal backspace and append diffs for streaming updates")
    func computesMinimalDiffs() {
        #expect(LiveTextDiff.compute(from: "", to: "Hello") == LiveTextDiff(deleteCount: 0, insertText: "Hello"))
        #expect(LiveTextDiff.compute(from: "Hello", to: "Hello world") == LiveTextDiff(deleteCount: 0, insertText: " world"))
        #expect(LiveTextDiff.compute(from: "Hello my name", to: "Hello, my name is Elliott") == LiveTextDiff(deleteCount: 8, insertText: ", my name is Elliott"))
        #expect(LiveTextDiff.compute(from: "Hello", to: "") == LiveTextDiff(deleteCount: 5, insertText: ""))
        #expect(LiveTextDiff.compute(from: "Same", to: "Same").isEmpty)
    }
}

@Suite("LiveStreamStabilizer")
struct LiveStreamStabilizerTests {
    @Test("holds unstable trailing word until next tick confirms it and slides window past quiet pauses")
    func stabilizesAndSlidesWindow() {
        var stabilizer = LiveStreamStabilizer()

        // Short 1-2 word hypothesis emits immediately.
        #expect(stabilizer.update(windowHypothesis: "Hello world") == "Hello world")

        // Brand-new/changing trailing word waits until confirmed on the next tick.
        #expect(stabilizer.update(windowHypothesis: "Hello world my na") == "Hello world my")
        #expect(stabilizer.update(windowHypothesis: "Hello world my name") == "Hello world my")
        #expect(stabilizer.update(windowHypothesis: "Hello world my name") == "Hello world my name")

        // Simulate 15 seconds of audio ending in a 0.4s quiet pause.
        let speech = (0..<(16_000 * 14 + 9_600)).map { Float(sin(Double($0) * 0.1)) * 0.08 }
        let pause = [Float](repeating: 0, count: 6_400)
        let samples = speech + pause
        stabilizer.commitWindowIfLong(totalSamples: samples, currentWindowText: "First paragraph done.")
        #expect(stabilizer.committedText == "First paragraph done.")
        #expect(stabilizer.committedSampleOffset > 16_000 * 14)
        #expect(stabilizer.combineWithFinalTail("Second sentence.") == "First paragraph done. Second sentence.")
    }
}

@Suite("KeyboardCorrectionEngine")
struct KeyboardCorrectionEngineTests {
    @Test("learns spelling fixes from Backspace + retype and Option+Backspace")
    func learnsFromKeystrokes() {
        var engine = KeyboardCorrectionEngine()
        engine.arm(insertedText: "Hello my name is Elliot")

        // Backspace once and type "tt " -> "Elliot" -> "Elliott"
        _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_Delete), flags: [], characters: ""))
        _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_ANSI_T), flags: [], characters: "t"))
        _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_ANSI_T), flags: [], characters: "t"))
        let learned = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_Space), flags: [], characters: " "))
        #expect(learned == DetectedCorrection(spoken: "Elliot", replacement: "Elliott"))

        // Option+Backspace deletes whole word "oskil", retype "Osskil" and pause.
        engine.arm(insertedText: "Testing oskil")
        _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_Delete), flags: .maskAlternate, characters: ""))
        for ch in "Osskil" {
            _ = engine.handle(KeystrokeEvent(keyCode: 0, flags: [], characters: String(ch)))
        }
        let learnedWord = engine.finalizeOnPause()
        #expect(learnedWord == DetectedCorrection(spoken: "oskil", replacement: "Osskil"))

        // Typing Space right away without editing disarms cleanly without false learning.
        engine.arm(insertedText: "Hello world")
        #expect(engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_Space), flags: [], characters: " ")) == nil)
        #expect(!engine.isArmed)
    }
}

@Suite("SemVer")
struct SemVerTests {
    @Test("compares semantic version strings accurately")
    func comparesVersions() {
        #expect(SemVer.isNewer(remote: "v0.2.0", than: "0.1.0") == true)
        #expect(SemVer.isNewer(remote: "v0.1.1", than: "0.1.0") == true)
        #expect(SemVer.isNewer(remote: "1.0.0", than: "0.9.9") == true)
        #expect(SemVer.isNewer(remote: "v0.1.0", than: "0.1.0") == false)
        #expect(SemVer.isNewer(remote: "v0.0.9", than: "0.1.0") == false)
        #expect(SemVer.isNewer(remote: "v0.2", than: "0.1.9") == true)
    }
}

@Suite("SpeechEngine Integration")
struct SpeechEngineIntegrationTests {
    private static func synthesizeHelloWorld() throws -> [Float] {
        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("osskil-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        proc.arguments = [
            "-o", wavURL.path,
            "--file-format=WAVE",
            "--data-format=LEF32@16000",
            "hello world",
        ]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let audioFile = try AVAudioFile(forReading: wavURL)
        let frameCount = AVAudioFrameCount(audioFile.length)
        let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: frameCount)!
        try audioFile.read(into: buffer)
        let channelData = buffer.floatChannelData![0]
        return Array(UnsafeBufferPointer(start: channelData, count: Int(buffer.frameLength)))
    }

    @Test("loads Whisper model, gates silence, and transcribes speech on Metal GPU")
    func whisperTranscribes() async throws {
        guard let spec = WhisperModelSpec.catalog.first(where: { $0.engine == .whisper }),
              let modelPath = await ModelManager.localPath(for: spec) else {
            return
        }
        let engine = SpeechEngine()
        let kind = try await engine.loadModel(at: modelPath)
        #expect(kind == .whisper)

        let silence = [Float](repeating: 0, count: 16_000)
        #expect(try await engine.transcribe(samples: silence, language: "en").isEmpty)

        let samples = try Self.synthesizeHelloWorld()
        let text = try await engine.transcribe(samples: samples, language: "en")
        #expect(text.lowercased().contains("hello"))
        #expect(text.lowercased().contains("world"))
    }

    @Test("loads Parakeet TDT model and transcribes speech on Metal GPU")
    func parakeetTranscribes() async throws {
        guard let spec = WhisperModelSpec.catalog.first(where: { $0.engine == .parakeet }),
              let modelPath = await ModelManager.localPath(for: spec) else {
            return
        }
        let engine = SpeechEngine()
        let kind = try await engine.loadModel(at: modelPath)
        #expect(kind == .parakeet)

        let silence = [Float](repeating: 0, count: 16_000)
        #expect(try await engine.transcribe(samples: silence, language: "en").isEmpty)

        let samples = try Self.synthesizeHelloWorld()
        let text = try await engine.transcribe(samples: samples, language: "en")
        #expect(text.lowercased().contains("hello"))
        #expect(text.lowercased().contains("world"))
    }
}
