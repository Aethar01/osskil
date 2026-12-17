# Osskil

Native macOS menu bar app for local speech-to-text, running Parakeet TDT and Whisper in-process on Apple Silicon Metal GPU.

## Features

- **Push-to-talk & hands-free toggle**: Hold Right Option (configurable) to speak, release to finish. Chords and short taps are ignored. Press Escape to cancel, or use a customizable toggle shortcut.
- **Real-time streaming insertion**: Words appear and revise live as you speak using minimal prefix diffs, with word-boundary stabilization and long-form sliding window commits.
- **Parakeet TDT & Whisper on Metal GPU**: Links `libparakeet` and `libwhisper` directly in-process with VAD silence trimming. Switch models in one click from Settings.
- **On-device cleanup & selection rewrite**: Removes fillers, resolves self-corrections, and formats spoken lists via Apple's on-device `FoundationModels`, a local OpenAI/Ollama endpoint, or fast rules. Highlight text and hold your talk key (purple pill) to rewrite selections in place.
- **Personal dictionary, snippets & universal auto-learn**: Automatically learns spelling fixes you make after dictating (via Accessibility and keystroke tracking across browsers, terminals, and native apps). Includes custom voice snippets and `"scratch that"` undo.
- **Smart text insertion & audio polish**: Accessibility insertion with transient clipboard fallback (hidden from clipboard managers), direct Unicode typing option, pre-warmed `AVCaptureSession` capture with Bluetooth-safe mic pinning, clamshell fallback, automatic device hot-swap, sound cues, and media auto-pause.

## Prerequisites

```bash
brew install whisper-cpp
```

## Build, Test & Package

```bash
swift build
swift test

# Build signed Osskil.app (and optionally install to /Applications):
./scripts/bundle.sh
./scripts/bundle.sh --install

# Package a distributable DMG:
./scripts/release-dmg.sh
```
