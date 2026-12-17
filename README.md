# Osskil

Local speech-to-text for macOS. Hold a key, speak, and text streams straight to your cursor on Apple Silicon.

## Install

[Download Osskil (DMG)](https://github.com/Aethar01/osskil/releases/latest/download/Osskil-arm64.dmg)

Drag **Osskil** into `/Applications`, open it, grant Accessibility and Microphone access, and download a model (Parakeet TDT v3 is recommended).

If macOS blocks the first launch, go to **System Settings -> Privacy & Security -> Open Anyway**, or run `xattr -cr /Applications/Osskil.app`.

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
- On-device cleanup and in-place selection rewrite
- Personal dictionary with automatic correction learning
- Custom voice snippets and built-in `"scratch that"` undo
- 100% local (no cloud audio, no account)

## Build from Source

```bash
brew install whisper-cpp
./scripts/bundle.sh --install
```

Run tests with `swift test`. [MIT License](LICENSE).
