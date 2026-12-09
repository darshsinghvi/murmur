# Murmur

Hold a key, talk, let go: what you said is typed wherever your cursor is. macOS 26.

- **Hold right ⌘** and speak. Release to type it.
- **Double-tap right ⌘** to lock recording on, hands-free. Press it once more to type.
- **Esc** cancels.
- Pressing another key while holding (e.g. ⌘C) cancels the dictation, so normal shortcuts still work.

Speech recognition runs on-device with Apple's SpeechAnalyzer: free, offline, nothing leaves your Mac.
The text is typed exactly as recognized, with no rewriting.

## Build

```bash
./build.sh            # builds build/Murmur.app
./build.sh --install  # copies to /Applications and launches it
```

On first launch, grant **Microphone** and **Accessibility** (System Settings > Privacy & Security).
The build is ad-hoc signed, so macOS asks for Accessibility again after each rebuild.

## Settings

`~/.murmur/config.json` (menu bar > Open settings file, then Reload settings):

| key | meaning |
| --- | --- |
| `hotkey` | `rightCommand` (default), `leftCommand`, `rightOption` or `fn` |
| `locale` | e.g. `en-US`; empty uses the system locale |
| `avoidBluetoothMic` | `true` (default): if your default mic is Bluetooth headphones, record from the Mac's built-in mic so the headphones don't drop to call-quality audio |
| `dictionary` | names and jargon, used as recognition hints |
| `playSounds` | start/stop sounds |

Each dictation's timing goes to `~/.murmur/timing.log` (recognition time, cursor-check time, total).

## How it works

| file | role |
| --- | --- |
| `Hotkey.swift` | CGEventTap watching the hold key |
| `Transcriber.swift` | AVAudioEngine to SpeechAnalyzer, streamed while you talk; model pre-loaded so results arrive in under a second |
| `Paster.swift` | types at the cursor via clipboard + ⌘V, then restores your clipboard |
| `Overlay.swift` | floating waveform pill |
