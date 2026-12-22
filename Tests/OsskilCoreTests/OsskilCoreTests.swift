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

@Suite("Local-only LLM")
@MainActor
struct LocalLLMTests {
    @Test("accepts only servers on this Mac")
    func loopbackOnly() {
        for endpoint in [
            "http://127.0.0.1:11434/v1/chat/completions", "http://localhost:1234/v1/chat/completions",
            "http://[::1]:8080/v1", " http://127.0.0.2/v1 ",
        ] {
            #expect(LocalLLMPolicy.localURL(from: endpoint) != nil, "\(endpoint)")
        }
        for endpoint in [
            "https://api.openai.com/v1/chat/completions", "https://api.anthropic.com/v1/messages",
            "http://192.168.1.20:11434/v1", "http://127.0.0.1.example.com/v1", "http://localhost.example.com/v1",
            "http://localhost@example.com/v1", "http://127.example.com", "ftp://localhost/", "localhost:11434", "",
        ] {
            #expect(LocalLLMPolicy.localURL(from: endpoint) == nil, "\(endpoint)")
        }
        #expect(LLMProviderPreset.allCases.allSatisfy { LocalLLMPolicy.localURL(from: $0.defaultEndpoint) != nil })
        #expect(LocalLLMPolicy.isCloudModel("gpt-oss:120b-cloud"))
        #expect(!LocalLLMPolicy.isCloudModel("qwen2.5:3b"))
    }

    @Test("refuses to send text to a remote endpoint")
    func refusesRemote() async {
        let config = CleanupConfig(backend: .localLLM, localEndpoint: "https://api.openai.com/v1/chat/completions")
        #expect(!TextCleanupEngine.hasUsableLLM(config: config))
        guard case .failure(TextCleanupEngine.LLMError.notLocal) = await TextCleanupEngine.testConnection(config: config) else {
            Issue.record("Expected notLocal")
            return
        }
    }

    @Test("drops cloud settings saved by earlier versions and keeps local ones")
    func migratesCloudSettings() {
        let suiteName = "com.osskil.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("openAI", forKey: "osskil.llmProviderPreset")
        defaults.set("https://api.openai.com/v1/chat/completions", forKey: "osskil.localLLMEndpoint")
        defaults.set("gpt-4o-mini", forKey: "osskil.localLLMModel")
        defaults.set("localLLM", forKey: "osskil.cleanupBackend")

        let migrated = SettingsStore(defaults: defaults)
        #expect(migrated.llmProviderPreset == .ollama)
        #expect(migrated.localLLMEndpoint == LLMProviderPreset.ollama.defaultEndpoint)
        #expect(migrated.localLLMModel == LLMProviderPreset.ollama.defaultModel)
        #expect(migrated.cleanupBackend != .localLLM)

        migrated.cleanupBackend = .localLLM
        migrated.applyProviderPreset(.lmStudio)
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.cleanupBackend == .localLLM)
        #expect(reloaded.llmProviderPreset == .lmStudio)
        #expect(reloaded.localLLMEndpoint == LLMProviderPreset.lmStudio.defaultEndpoint)
    }
}

@Suite("Ordinary speech is left alone")
struct PassthroughTests {
    @Test("cleanup keeps every word", arguments: [
        "Call me at 555 555 1234.",
        "I know that that works.",
        "She had had enough.",
        "It was very very good.",
        "Do you know what I mean, it's hard.",
        "That's what I mean by that.",
        "It's good, I mean, it's fine.",
        "I can actually make that work.",
        "I'm sorry I mean no harm.",
        "We launched a new line of products.",
        "Start the new paragraph with a question.",
        "She was taken to the ER last night.",
        "Edit the .env file.",
        "Er ist heute hier.",
        "Eu tenho um carro.",
        "Meet at five thirty, actually make that six.",
    ])
    func cleanupIsLossless(sentence: String) {
        #expect(RuleBasedCleanup.clean(sentence) == sentence)
    }

    @Test("cleanup still removes hesitations and corrects like for like", arguments: [
        ("It was, um, good.", "It was, good."),
        ("It was good, um.", "It was good."),
        ("That works. Um. Then we ship.", "That works. Then we ship."),
        ("Send it to Bob, no wait, Alice.", "Send it to Alice."),
        ("Let's meet Tuesday, I mean Wednesday.", "Let's meet Wednesday."),
        ("Order 5, no wait, 6 boxes.", "Order 6 boxes."),
    ])
    func cleanupStillWorks(input: String, expected: String) {
        #expect(RuleBasedCleanup.clean(input) == expected)
    }

    @Test("messages right after a dictation are typed, not run as commands", arguments: [
        "Say hi to your mom for me.",
        "I meant to call you yesterday.",
        "No, I meant the other file.",
        "Make that button blue.",
        "Make that button more formal.",
        "Make it work on Safari.",
        "Make it quick.",
        "Change it to use Postgres.",
        "Change that to Tuesday.",
        "Rewrite it in Rust.",
        "Forget it.",
        "Clear it.",
        "Cancel that.",
        "Never mind.",
        "Fix it.",
        "Summarize that article for me.",
        "Turn that into a component.",
    ])
    func notCommands(sentence: String) {
        #expect(VoiceCommandEngine.parseOffline(sentence, hasRecentDictation: true) == nil)
    }

    @Test("clear editing requests still work")
    func stillCommands() {
        func parse(_ s: String) -> VoiceCommandIntent? { VoiceCommandEngine.parseOffline(s, hasRecentDictation: true) }
        #expect(parse("Scratch that.") == .undoLast)
        #expect(parse("Delete that.") == .undoLast)
        #expect(parse("No, change that to Tuesday.") == .replaceLast(newText: "Tuesday."))
        #expect(parse("Sorry, I meant to say hello.") == .replaceLast(newText: "hello."))
        for request in [
            "Make that shorter.", "Make it a bit more formal.", "Rephrase that more casually.", "Rewrite that.",
            "Translate that to Spanish.", "Fix that grammar.", "Turn it into a bulleted list.",
            "Shorten what I just said.",
        ] {
            #expect(parse(request) == .rewriteLast(instruction: request), "\(request)")
        }
        // Without a recent dictation this would send a blind ⌘Z.
        #expect(VoiceCommandEngine.parseOffline("Delete that.", hasRecentDictation: false) == nil)
    }

    @Test("changing your mind is not learned as a spelling rule", arguments: [
        ("Let's meet Tuesday at noon", "Let's meet Thursday at noon"),
        ("I can go today", "I can't go today"),
        ("Meet at 15 today", "Meet at 16 today"),
        ("I like their house", "I like there house"),
        ("Do it now please", "Do it not please"),
        ("Tell John about it", "Tell Joan about it"),
        ("See you tomorrow then", "See you tommorow then"),
        ("Give it to us now", "Give it to US now"),
    ])
    func notLearned(inserted: String, edited: String) {
        #expect(CorrectionDetector.detect(inserted: inserted, edited: edited) == nil)
    }

    @Test("a term misheard as a real word is remembered without rewriting that word")
    func realWordsAreNotRules() {
        let correction = CorrectionDetector.detect(inserted: "Ask cloud about it", edited: "Ask Claude about it")
        #expect(correction == DetectedCorrection(spoken: "cloud", replacement: "Claude"))
        #expect(correction?.isSafeAsRule == false)
        #expect(DetectedCorrection(spoken: "oskil", replacement: "Osskil").isSafeAsRule)
        #expect(DetectedCorrection(spoken: "whisper flow", replacement: "Wispr Flow").isSafeAsRule)

        #expect(
            PhoneticVocabularyMatcher.apply(to: "Deploy it to the cloud today.", vocabularyTerms: ["Claude"])
                == "Deploy it to the cloud today."
        )
    }

    @Test("pausing halfway through a correction learns nothing")
    func unfinishedCorrection() {
        var engine = KeyboardCorrectionEngine()
        engine.arm(insertedText: "Hello my name is Elliot")
        _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_Delete), flags: [], characters: ""))
        #expect(engine.finalizeOnPause() == nil)
        #expect(engine.isArmed)

        // Finishing the word afterwards still counts.
        for ch in ["t", "t"] {
            _ = engine.handle(KeystrokeEvent(keyCode: UInt16(kVK_ANSI_T), flags: [], characters: ch))
        }
        #expect(engine.finalizeOnPause() == DetectedCorrection(spoken: "Elliot", replacement: "Elliott"))
    }

    @Test("names keep their capital mid-sentence and stray brackets don't swallow text")
    func casingAndBrackets() {
        let context = AppContextSnapshot(textBeforeCursor: "Yesterday I met")
        #expect(
            ContextFormatter.format("Sarah in London.", context: context, enableSmartSpacing: true, enablePerAppStyle: true)
                == " Sarah in London."
        )
        #expect(TranscriptCleaner.clean("Open paren ( and the rest.") == "Open paren ( and the rest.")
    }

    @Test("LLM output is checked against what was said")
    func llmOutput() {
        let list = "1. Buy milk\n2. Buy eggs\n3. Buy bread"
        #expect(
            TextCleanupEngine.sanitizeCleanupOutput(list, original: "First buy milk, second buy eggs, third buy bread.")
                == list
        )
        #expect(
            TextCleanupEngine.sanitizeCleanupOutput("The capital is Paris.", original: "What's the capital of France?")
                == nil
        )
    }
}

@Suite("Overlapping dictations")
struct OverlappingDictationTests {
    @Test("a new recording can start while the previous one is processing")
    func recordsWhileTranscribing() {
        var sm = HoldKeyStateMachine()
        _ = sm.handleHoldModifierChanged(isDown: true, now: 1, minHold: 0.3)
        _ = sm.handleHoldModifierChanged(isDown: false, now: 2, minHold: 0.3)
        #expect(sm.handleHoldModifierChanged(isDown: true, now: 2.5, minHold: 0.3) == .startRecording)

        // The first one finishing must not interrupt the second.
        sm.markTranscriptionFinished()
        #expect(sm.phase == .recording)
        #expect(sm.handleHoldModifierChanged(isDown: false, now: 4, minHold: 0.3) == .stopAndTranscribe)
        sm.markTranscriptionFinished()
        #expect(sm.phase == .idle)
    }

    @Test("a stray tap while processing doesn't cancel the earlier dictation")
    func tapWhileTranscribing() {
        var sm = HoldKeyStateMachine()
        _ = sm.handleToggle(now: 1)
        _ = sm.handleToggle(now: 2)
        _ = sm.handleHoldModifierChanged(isDown: true, now: 3, minHold: 0.3)
        #expect(sm.handleHoldModifierChanged(isDown: false, now: 3.1, minHold: 0.3) == .discardRecording)
        #expect(sm.phase == .transcribing)
        #expect(sm.handleCancel() == .cancel)
        #expect(sm.phase == .idle)
    }
}

@Suite("Typing and updates")
struct TypingAndUpdateTests {
    @Test("typing chunks never split an emoji")
    func chunksKeepSurrogatePairs() {
        let line = String(repeating: "a", count: 15) + "😀 done"
        let chunks = TextInjector.typingChunks(line)
        #expect(chunks.allSatisfy { !String(decoding: $0, as: UTF16.self).contains("\u{FFFD}") })
        #expect(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == line)
    }

    @Test("finds the checksum for the exact file")
    func parsesChecksums() {
        let zip = String(repeating: "a", count: 64)
        let dmg = String(repeating: "B", count: 64)
        let sums = "\(dmg)  Osskil-arm64.dmg\n\(zip)  Osskil-arm64.zip\n"
        #expect(UpdateManager.checksum(for: "Osskil-arm64.zip", in: sums) == zip)
        #expect(UpdateManager.checksum(for: "Osskil-arm64.dmg", in: sums) == dmg.lowercased())
        #expect(UpdateManager.checksum(for: "other.zip", in: sums) == nil)
        #expect(UpdateManager.checksum(for: "Osskil-arm64.zip", in: "Not Found") == nil)
    }
}

@Suite("PhoneticMatcher & DeveloperContext")
struct PhoneticAndDevContextTests {
    @Test("encodes phonetics and snaps misheard vocabulary and developer identifiers without mangling stopwords")
    func phoneticVocabularyAndIdentifiers() {
        #expect(PhoneticEncoder.encode("Osskil") == PhoneticEncoder.encode("oskil"))
        #expect(PhoneticEncoder.encode("Elliott") == PhoneticEncoder.encode("Elliot"))

        #expect(CodeIdentifierSplitter.split("DictationController") == ["dictation", "controller"])
        #expect(CodeIdentifierSplitter.split("live_stream_stabilizer") == ["live", "stream", "stabilizer"])
        #expect(CodeIdentifierSplitter.split("HTTPSConnection") == ["https", "connection"])

        let vocab = ["Osskil", "SwiftUI", "Kubernetes", "Wispr Flow"]
        let codeIdents = ["DictationController", "LiveStreamStabilizer", "SettingsView.swift"]

        // Single-word phonetic match (Parakeet without initial_prompt)
        #expect(
            PhoneticVocabularyMatcher.apply(to: "Let's test oskil on cubernetis today.", vocabularyTerms: vocab)
                == "Let's test Osskil on Kubernetes today."
        )

        // Multi-word -> single-token snap
        #expect(
            PhoneticVocabularyMatcher.apply(to: "Building os skill with swift u i.", vocabularyTerms: vocab)
                == "Building Osskil with SwiftUI."
        )

        // Spoken code identifiers in dev context
        #expect(
            PhoneticVocabularyMatcher.apply(
                to: "Check dictation controller and live stream stabilizer.",
                vocabularyTerms: vocab,
                contextIdentifiers: codeIdents
            ) == "Check DictationController and LiveStreamStabilizer."
        )

        // Common English stop-words must NOT be overwritten
        #expect(
            PhoneticVocabularyMatcher.apply(
                to: "Make the file work well with time and data.",
                vocabularyTerms: ["Makefile", "Datadog"],
                contextIdentifiers: ["FileManager", "WorkItem"]
            ) == "Make the file work well with time and data."
        )
    }

    @Test("extracts compound code identifiers and resolves project roots")
    @MainActor
    func developerContextExtraction() {
        let snippet = """
        final class DictationController {
            let live_stream = LiveStreamStabilizer()
            // Open SettingsView.swift
        }
        """
        let extracted = DeveloperContextExtractor.extractIdentifiers(from: snippet)
        #expect(extracted.contains("DictationController"))
        #expect(extracted.contains("LiveStreamStabilizer"))
        #expect(extracted.contains("live_stream"))
        #expect(extracted.contains("SettingsView.swift"))
        #expect(extracted.contains("SettingsView"))

        let thisFile = #filePath
        let root = DeveloperContextExtractor.findProjectRoot(from: thisFile)
        #expect(root != nil)
        if let root {
            let projectIdents = DeveloperContextExtractor.scanProjectIdentifiers(at: root)
            #expect(projectIdents.contains("DictationController") || projectIdents.contains("OsskilCoreTests"))
        }
    }
}

@Suite("VoiceCommandEngine")
struct VoiceCommandEngineTests {
    @Test("understands natural-language editing intents rather than exact phrases")
    func naturalIntentResolution() {
        // Undo intents
        #expect(VoiceCommandEngine.parseOffline("Actually never mind, undo what I just said.", hasRecentDictation: true) == .undoLast)
        #expect(VoiceCommandEngine.parseOffline("Oops get rid of that", hasRecentDictation: true) == .undoLast)
        #expect(VoiceCommandEngine.parseOffline("Scratch that.", hasRecentDictation: false) == .undoLast)
        #expect(VoiceCommandEngine.parseOffline("Can you forget what I just wrote?", hasRecentDictation: true) == .undoLast)

        // Replace intents
        #expect(
            VoiceCommandEngine.parseOffline("Wait, replace that with let's ship Friday.", hasRecentDictation: true)
                == .replaceLast(newText: "let's ship Friday.")
        )
        #expect(
            VoiceCommandEngine.parseOffline("Actually change what I just said to good morning", hasRecentDictation: true)
                == .replaceLast(newText: "good morning")
        )

        // Rewrite-last intents (no selection needed)
        if case .rewriteLast(let instr) = VoiceCommandEngine.parseOffline("Can you make what I just said more formal?", hasRecentDictation: true) {
            #expect(instr.lowercased().contains("more formal"))
        } else {
            Issue.record("Expected rewriteLast intent")
        }
        if case .rewriteLast(let instr) = VoiceCommandEngine.parseOffline("Turn that into bullet points", hasRecentDictation: true) {
            #expect(instr.lowercased().contains("bullet points"))
        } else {
            Issue.record("Expected rewriteLast intent")
        }

        // Delete / select intents
        #expect(VoiceCommandEngine.parseOffline("Remove the last word", hasRecentDictation: false) == .deleteLastWord)
        #expect(VoiceCommandEngine.parseOffline("Delete the last sentence", hasRecentDictation: false) == .deleteLastSentence)
        #expect(VoiceCommandEngine.parseOffline("Highlight the last sentence", hasRecentDictation: false) == .selectLastSentence)
        #expect(VoiceCommandEngine.parseOffline("Select what I just wrote", hasRecentDictation: true) == .selectLast)

        // Formatting intents
        #expect(VoiceCommandEngine.parseOffline("New bullet fix the login timeout", hasRecentDictation: false) == .insertBullet(text: "fix the login timeout"))
        #expect(VoiceCommandEngine.parseOffline("Add a bullet point", hasRecentDictation: false) == .insertBullet(text: nil))
        #expect(VoiceCommandEngine.parseOffline("Start a new paragraph", hasRecentDictation: false) == .insertNewParagraph)

        // Normal dictation should NOT trigger contextual commands when there is no recent dictation
        #expect(VoiceCommandEngine.parseOffline("Change that to Tuesday.", hasRecentDictation: false) == nil)
        #expect(VoiceCommandEngine.parseOffline("Let's fix that bug tomorrow.", hasRecentDictation: true) == nil)

        // LLM JSON parser
        #expect(
            VoiceCommandEngine.parseLLMIntentJSON(#"{"intent":"rewrite_last","payload":"make it warmer"}"#)
                == .rewriteLast(instruction: "make it warmer")
        )
        #expect(VoiceCommandEngine.parseLLMIntentJSON(#"{"intent":"dictate","payload":""}"#) == nil)

        // Last sentence length helper
        #expect(TextInjector.lastSentenceLength(in: "First sentence. Second sentence.") == "Second sentence.".count)
        #expect(TextInjector.lastSentenceLength(in: "Line one\nLine two") == "Line two".count)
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

        // Cancelling a live preview must not abort the final pass that follows it.
        let preview = Task { try await engine.transcribe(samples: samples, language: "en") }
        preview.cancel()
        let final = try await engine.transcribe(samples: samples, language: "en")
        #expect(final == text)
        await #expect(throws: WhisperEngineError.self) { try await preview.value }
    }
}
