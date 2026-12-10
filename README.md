# Murmur

Hold a key, talk, let go: what you said is typed wherever your cursor is. macOS 26.

- **Hold right ⌘** and speak. Release to type it.
  To use a different key, click the menu bar icon > **Dictation key**: pick one, or **Record a key…** and press any key (F5, fn, right ⌥, …).
- **Double-tap right ⌘** to lock recording on, hands-free. Press it once more to type.
- **Esc** cancels.
- Pressing another key while holding (e.g. ⌘C) cancels the dictation, so normal shortcuts still work.

Speech recognition runs on-device with Apple's SpeechAnalyzer: free, offline, nothing leaves your Mac.
The text is typed exactly as recognized, with no rewriting.

## Install (download)

Needs macOS 26 (Tahoe) or later. Works on Apple Silicon and Intel Macs.

1. Download `Murmur.zip` from the [latest release](https://github.com/darshsinghvi/murmur/releases/latest) and unzip it.
2. Drag `Murmur.app` into `/Applications`.
3. The app is not notarized by Apple, so macOS blocks it the first time. Run this once in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Murmur.app
   ```
   Or: open it once, then go to System Settings > Privacy & Security and click **Open Anyway**.
4. Open Murmur. Grant **Microphone** and **Accessibility** when asked
   (System Settings > Privacy & Security > Accessibility: turn Murmur on).
5. Wait for the menu bar icon to say **Ready**. The first launch downloads Apple's on-device speech model.

## Updates

Murmur updates itself from this repo's GitHub releases: it checks at launch and every 6 hours,
and installs a new version when you are not dictating. Menu bar > **Check for updates** checks now.
Turn it off with `"autoUpdate": false` in the settings file.

## Build from source

```bash
./build.sh            # builds build/Murmur.app
./build.sh --install  # copies to /Applications and launches it
./release.sh 0.3.1 "What changed"   # publish a release; installed copies update themselves
```

On first launch, grant **Microphone** and **Accessibility** (System Settings > Privacy & Security).
The build is ad-hoc signed, so macOS asks for Accessibility again after each rebuild.

## Settings

`~/.murmur/config.json` (menu bar > Open settings file, then Reload settings):

| key | meaning |
| --- | --- |
| `hotkey` | set from the menu (Dictation key). Preset name like `rightCommand`, `fn`, or `keycode:<n>` for any key |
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
