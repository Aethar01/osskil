# Osskil

Fast, local speech-to-text for macOS. Hold a key, speak, and text appears wherever your cursor is. Everything runs on your Mac's Apple Silicon GPU with no accounts, subscriptions, or cloud audio.

## Install

Download the latest `.dmg` from [Releases](https://github.com/Aethar01/osskil/releases/latest), drag **Osskil** into `/Applications`, and open it.

On first launch, Osskil will ask for **Accessibility** and **Microphone** permissions and let you download a speech model (Parakeet TDT v3 is recommended and takes one click).

## Features

- **Push-to-talk & hands-free toggle**: Hold Right Option (configurable) to speak, or use a toggle shortcut. Chords with other keys are ignored, and Escape cancels.
- **Real-time streaming**: Words appear and refine live as you talk using minimal prefix diffs, with zero clipboard clutter.
- **Parakeet TDT & Whisper on Metal GPU**: Runs `libparakeet` and `libwhisper` directly in-process with silence trimming (VAD). Switch models anytime in Settings.
- **On-device cleanup & selection rewrite**: Strips filler words and resolves self-corrections using Apple's on-device model, a local Ollama/OpenAI endpoint, or fast rules. Highlight text and hold your talk key to rewrite it in place.
- **Dictionary, auto-learn & snippets**: Add custom spellings or spoken triggers. When you fix a misheard word right after dictating, Osskil learns the correction automatically. Say `"scratch that"` to undo the last dictation.
- **Native macOS audio & text insertion**: Uses Accessibility insertion with transient clipboard fallback (ignored by clipboard managers), Bluetooth-safe mic pinning with lid-closed fallback, sound cues, and optional media auto-pause.

## Default Shortcuts

| Action | Shortcut |
| --- | --- |
| Push to talk | Hold `Right Option` |
| Hands-free toggle | `⌥ ⇧ Space` |
| Rewrite highlighted text | Highlight text + hold `Right Option` |
| Cancel | `Esc` |
| Undo last dictation | Say `"scratch that"` |

## Build from Source

Requires macOS 14+ on Apple Silicon and `whisper-cpp` via Homebrew:

```bash
brew install whisper-cpp
git clone https://github.com/Aethar01/osskil.git
cd osskil

# Run tests
swift test

# Build signed Osskil.app and install to /Applications
./scripts/bundle.sh --install

# Package a DMG
./scripts/release-dmg.sh
```

## License

[MIT](LICENSE)
