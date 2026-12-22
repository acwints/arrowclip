# Contributing

Requires Xcode 16 or later (Xcode 26 for the macOS 26 caption path) on Apple Silicon.

```sh
./build.sh       # build, sign, install to ~/Applications and replace the running copy
swift test       # must pass before a pull request
```

The log is `~/Library/Application Support/Arrowclip/arrowclip.log`.

| Path | Contents |
|---|---|
| `Sources/Arrowclip` | The app: recording session, recorder, webcam bubble, captions, hotkeys, settings |
| `Sources/ArrowclipCore` | Testable pieces: the recording lifecycle state machine, recording folder layout, keyframe selection, transcript assembly, video size, drawing, contact sheet |
| `Tests/ArrowclipCoreTests` | Unit tests |

- The recording folder layout in `RecordingStore` is read by other apps. Changing a file name or a `recording.json` key is a breaking change.
- Keep local recording offline and free of Accessibility / Input Monitoring requirements. Hosted requests start from an explicit share action.
- Code adapted from other projects must be MIT-compatible and credited in `THIRD_PARTY_NOTICES.md`.

Recording start, stop, discard and capture results all go through `RecordingLifecycle` (in `ArrowclipCore`). Change behaviour there and cover it with a test; `RecordingSession` only carries out the effects it returns.
