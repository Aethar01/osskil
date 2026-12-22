# Osskil

Local speech-to-text for macOS. Hold a key, speak, and text streams straight to your cursor on Apple Silicon.

## Install

**Homebrew (recommended):**

```bash
brew install --cask aethar01/tap/osskil
```

Or download directly: [Download Osskil (DMG)](https://github.com/Aethar01/osskil/releases/latest/download/Osskil-arm64.dmg)

Open **Osskil** and follow the 60-second setup guide to grant Microphone & Accessibility access and download a speech model (Parakeet TDT v3 is recommended).

If macOS blocks an unsigned build on first launch, go to **System Settings -> Privacy & Security -> Open Anyway**, or run `xattr -cr /Applications/Osskil.app`.

## Shortcuts

| Action | Key |
| --- | --- |
| Push to talk | Hold `Right Option` |
| Hands-free toggle | `⌥ ⇧ Space` |
| Rewrite selection | Highlight text + hold `Right Option` |
| Cancel / Undo | `Esc` / say `"scratch that"` |

## Features

- Real-time streaming insertion as you speak
- Parakeet TDT v3 and Whisper models on Metal GPU
- On-device cleanup and in-place selection rewrite (Apple Intelligence, or Ollama / LM Studio on your Mac)
- Personal dictionary with automatic correction learning
- Custom voice snippets and built-in `"scratch that"` undo
- 100% local: audio and text never leave your Mac, and there is no account. The only network use is downloading models and checking GitHub for updates.

## Build from Source

```bash
brew install whisper-cpp
./scripts/bundle.sh --install
```

Run tests with `swift test`. [MIT License](LICENSE).
