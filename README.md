# Murmur

Hold-to-talk dictation for macOS 26. Speak anywhere, and the text appears in the focused field.

- **Hold fn**: dictate, release to insert.
- **fn + Space**: hands-free mode. Press fn again to finish.
- **Control + fn**: command mode. Select text, then say how to change it ("make this friendlier").
- **Esc**: cancel.

Speech recognition runs on-device with Apple's SpeechAnalyzer, so it is free and works offline.
Optional AI cleanup sends the transcript to Claude, which removes fillers, applies
self-corrections ("Friday, actually Thursday"), formats lists and matches the app's tone.

## Build

```bash
./build.sh            # builds build/Murmur.app
./build.sh --install  # copies to /Applications and launches it
```

On first launch, grant **Microphone** and **Accessibility** (System Settings > Privacy & Security).
The build is ad-hoc signed, so macOS asks for Accessibility again after each rebuild.

Set **System Settings > Keyboard > Press 🌐 key to: Do Nothing**, so fn does not open the emoji picker.

## Settings

`~/.murmur/config.json` (menu bar > Open settings file, then Reload settings):

| key | meaning |
| --- | --- |
| `hotkey` | `fn`, `rightOption` or `rightCommand` |
| `locale` | e.g. `en-US`; empty uses the system locale |
| `aiCleanup` | rewrite with Claude |
| `anthropicApiKey` | needed for AI cleanup and command mode |
| `model` | default `claude-haiku-5-5` |
| `dictionary` | names and jargon, used as recognition hints and by the cleanup model |
| `replacements` | `{"wisper": "Whisper"}` literal fixes |
| `snippets` | `{"my email": "me@example.com"}`: say the trigger alone to insert the text |
| `appStyles` | tone per bundle id |

History is kept in `~/.murmur/history.jsonl`.

## How it works

| file | role |
| --- | --- |
| `Hotkey.swift` | CGEventTap: fn hold, Space lock, Esc cancel |
| `Transcriber.swift` | AVAudioEngine to SpeechAnalyzer, streamed while you talk, analyzer pre-warmed |
| `Context.swift` | Accessibility read of app and field text; clipboard paste with restore |
| `Cleanup.swift` | local filler/"scratch that" rules, Claude rewrite and command mode |
| `Overlay.swift` | floating waveform pill |
