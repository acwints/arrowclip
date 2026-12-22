# Arrowclip

An open-source screen recorder with on-screen drawing and live captions on macOS. [arrowclip.com](https://arrowclip.com)

## Arrowclip Hosted

The optional hosted beta provides a private workspace library, browser playback, and revocable viewing links. On Mac, press **⌥⇧L** after recording, or choose **Copy Link** from the Arrowclip menu or the Library. The unlisted viewing link is copied right away and the video uploads in the background, so anyone who opens the link early sees that it’s still uploading. The first time, Arrowclip asks you to sign in. You can also upload an MP4 or WebM and a plain-text transcript from the browser. The planned subscription is **US$7.95 per seat per month**.

[Open Hosted Workspace](https://arrowclip.com/app/) · [Run Hosted Locally](hosted/README.md) · [Product Plan](HOSTED_PLAN.md)

## Windows

Requires Windows 11 on a 64-bit Intel or AMD PC. Download [Arrowclip 0.3.7 for Windows](https://github.com/acwints/arrowclip/releases/download/v0.3.7/Arrowclip-0.3.7-windows-x64.zip), extract the whole ZIP, and open `Arrowclip.exe` inside `Arrowclip-win32-x64`. The Arrowclip icon appears in the system tray. Windows may show a SmartScreen warning because the executable is unsigned.

- Use **Start Recording** or `Alt+Shift+A` to record the display under the pointer. The tray menu has microphone and webcam toggles.
- Use **Draw on Screen** or `Alt+Shift+D` while recording, then click and drag to draw. Use the same shortcut to return to the normal pointer. Undo and clear are in the tray menu.
- When you stop, Arrowclip saves the video in your Videos folder and copies the file to your clipboard. Choose **Copy Last Audio** to paste the separate mic track as an attachment in apps that accept pasted files. Use **Open Recordings Folder** to find both files.
- Recordings stay on your PC. Arrowclip saves MP4 video and M4A audio when those encoders are available, with WebM as a fallback. Live captions, transcripts, and webcam effects are macOS features.

### Build from source on Windows

Install Node.js 22 or later, then run these commands from the repository root.

```sh
npm --prefix windows ci
npm --prefix windows start
npm --prefix windows test
npm --prefix windows run smoke
npm --prefix windows run package
```

The local portable build is in `dist/Arrowclip-win32-x64`. The release signing workflow requires a configured Microsoft Artifact Signing identity.

## macOS

- Wide and 9:16 Portrait screen and microphone recording to `.mp4`
- Webcam bubble in the bottom-right corner, with optional studio light, black background and logo
- Hold `⇧` and move the pointer to draw freehand, or hold `⇧⌘` to draw a Spotlight rectangle (dimming everything outside the selection; toggle Spotlight off in the recording controls for an outline only). Each drawing and its Spotlight disappear three seconds after release.
- Live captions, transcribed on your Mac
- When you stop, the video is copied to the clipboard: `⌘V` attaches it in Slack, Messages, Mail, GitHub and anywhere else that takes files

### Requirements

- macOS 15 or later on an Apple Silicon Mac
- Captions use Apple's on-device speech recognition; on macOS 26 they are faster and more accurate

### Install

1. Download [Arrowclip 0.5.1 for Mac](https://github.com/acwints/arrowclip/releases/download/v0.5.1/Arrowclip-0.5.1.zip) and double-click the ZIP to extract the signed, notarized app.
2. Drag `Arrowclip.app` into your `Applications` folder.
3. Open Arrowclip from `Applications`, then look for the arrow icon in the menu bar.

### First recording

Press `⌥⇧A` to record Desktop, `⌥⇧S` to record Portrait (9:16), or `⌥⇧D` for a Custom area. Desktop and Portrait start a two-second countdown immediately; Custom lets you drag to draw or resize any ratio and starts the two-second countdown as soon as you release (or press `Return` to start right away).

macOS asks for each permission the first time:

1. **Screen Recording.** Allow it in System Settings, then quit Arrowclip from its menu bar icon and open it again. macOS only applies this permission after a relaunch.
2. **Microphone**, then **Camera**. Click Allow.
3. On macOS 15, **Speech Recognition** for captions. Click Allow.

Press `⌥⇧A` again to start recording. **Settings… → Permissions** shows which permissions are granted, with buttons to open the right System Settings page.

To start Arrowclip when you log in, choose **Open at Login** from its menu.

### Update

Quit the old app, replace it in `Applications` with `Arrowclip.app`, and open Arrowclip. Your recordings and settings stay in their existing folders. If macOS asks for Screen Recording permission, grant it and reopen the app.

### Uninstall

Quit Arrowclip, delete `/Applications/Arrowclip.app`, and delete `~/Library/Application Support/Arrowclip` to remove recordings and settings. Remove Arrowclip from **System Settings → Privacy & Security** under Screen Recording, Microphone and Camera.

## Shortcuts

| Shortcut | Action |
|---|---|
| `⌥⇧A` | Start Desktop recording countdown (or switch to Desktop during countdown, or stop recording) |
| `⌥⇧S` | Start Portrait (9:16) recording countdown (or switch to Portrait during countdown, or stop recording) |
| `⌥⇧D` | Open Custom area framing when idle (or toggle click-and-drag Draw Mode while recording) |
| `⌃⇧A` or `esc` | Cancel countdown or stop recording |
| `⇧` + move pointer | Draw freehand while recording |
| `⇧⌘` + move pointer | Draw a Spotlight rectangle while recording |

`esc` is taken over only during framing, countdown, and recording. In Portrait and Custom, the outline stays up while you record and the area outside the video is dimmed. The outline, countdown, and recording controls are left out of the video. If macOS ends the screen capture itself, for example when you stop sharing from the menu bar, Arrowclip saves what was recorded so far.

The menu bar icon also has **Copy Last Transcript** and **Open Recordings Folder**.

### Layouts and captions

Every recording has the same layouts and editable captions. During a shortcut countdown, pick a layout next to the format; the countdown restarts. **Record…** in the menu bar or **Record** in the Library opens the same controls without a countdown. In Portrait, drag the frame into place; the dashed guide marks the area clear of social app controls.

- **Screen** records the selected area without a camera.
- **Bubble** adds a round webcam. Drag it anywhere in the frame; when you let go it settles against a nearby edge and clear of the captions. It is the default when the camera is on in Settings.
- **Split** places the webcam across the upper 36% of the portrait frame. Keep the screen content you want visible below it.
- **Framed** adds an inset and a color background.

When you stop, the video is on your clipboard with its captions and background. Arrowclip keeps a clean original beside it, so you can change them later: choose **Edit** on any recording in the Library, or **Edit Last Recording…** in the menu. Select a line’s play icon to seek, edit the text or times in seconds, or use **Add** at the playhead to create a line or divide its time range. **Save** copies the updated video. **Reset** restores the initial captions and background. Camera placement and drawings are part of the original.

**Copy File** and **Copy Link** use a compact copy with your edits and trim. **Export** renders them from the higher-quality original. Open **More actions** (…) to export SRT or WebVTT files. Recordings made with 0.4.0 or earlier have their captions in the video itself, so those captions can’t be changed.

### Library

Choose **Open Library** in the Arrowclip menu. Filter by **All** or **Kept**, or press **⌘F** to search titles, apps, window names and transcripts. Right-click a recording to rename it, keep it, copy its transcript or show the original in Finder. **Record** (⌘N) opens the recording controls.

Open a recording and press **Space** to play or pause. Use **⌥↑** and **⌥↓** to move through the results and **⌘[** to return to the grid. Choose **Trim** (⌘T), move the start and end handles, then apply the trim. **Export** (⌘E) saves the selected range as an MP4. **Copy Link** (⌘L) shares that range. If you edit a recording after sharing it, copy a new link; the old one keeps playing the earlier version. Choose **More actions** (…) → **Reset Trim** to restore full-length playback. The original file stays intact.

## Permissions

| Permission | Used for |
|---|---|
| Screen Recording | Recording the screen; required |
| Microphone | Recording your voice and captions |
| Speech Recognition | Captions on macOS 15 |
| Camera | The webcam bubble |

Arrowclip does not need Accessibility or Input Monitoring.

## Privacy

Recording and transcription run locally. If your language has no on-device speech model, there are no captions. macOS may download its speech model the first time. Arrowclip uploads a recording only when you copy its link, and keeps the local copy. Anyone with the link can watch it until you turn the link off in your workspace. From the browser, you can separately choose to upload a transcript with your video.

## Recordings

Each recording is saved to `~/Library/Application Support/Arrowclip/Recordings/<yyyyMMdd-HHmmss>/`:

| File | Contents |
|---|---|
| `recording.mp4` | The original, without captions or background |
| `arrowclip.mp4` | The copy you paste and share, with captions, background and trim |
| `arrowclip.json` | The edits used to make that copy |
| `transcript.txt` | What you said |
| `contact-sheet.jpg` | Up to 6 keyframes in one image |
| `recording.json` | `createdAt`, `durationSeconds`, `sourceApp`, `sourceBundleID`, `sourceWindowTitle`, `transcript` |

Arrowclip retains the 20 most recent recordings eligible for cleanup, plus recordings that you keep, trim or customize in the Library. Library edits are saved separately in `library.json`. The recorder writes `recording.json` last, so other apps can treat a folder as complete once it exists.

## Settings

Menu bar → **Settings…**. **Camera → Preset → Use WON.ai** turns on the black background with the WON.ai logo in one click; **Logo → Choose…** uses your own image instead.

Settings are stored in `~/Library/Application Support/Arrowclip/config.json`:

| Key | Default | Effect |
|---|---|---|
| `camera` | `true` | Show the webcam bubble |
| `studioLight` | `true` | Brighten you and dim the room behind you |
| `blackBackground` | `false` | Replace the room behind you with black |
| `logoPath` | none | Image drawn near the top of the bubble (a light logo on a transparent background works best); `preset:won-ai` is the bundled WON.ai logo |
| `liveCaptions` | `true` | Show captions while recording and add them to the video |

## Build from source

Requires Xcode 16 or later; Xcode 26 to build the macOS 26 caption path.

```sh
git clone https://github.com/acwints/arrowclip.git
cd arrowclip
./build.sh                 # builds, signs, installs to ~/Applications/Arrowclip.app
open ~/Applications/Arrowclip.app
```

`build.sh` signs with your Apple Development certificate if you have one, otherwise ad-hoc. With ad-hoc signing macOS may ask for Screen Recording permission again after each build.

```sh
swift test                           # unit tests
scripts/release.sh 0.3.0             # dist/Arrowclip-0.3.0.zip; see the script for Developer ID signing and notarization
swift scripts/generate-icon.swift    # regenerates Resources/Arrowclip.icns
xcrun actool Resources/Arrowclip.icon --compile Resources --app-icon Arrowclip --platform macosx \
  --minimum-deployment-target 15.0 --output-partial-info-plist /tmp/icon.plist   # Resources/Assets.car (macOS 26 and later); then restore Arrowclip.icns
```

Release candidates require explicit publication. For a Mac distribution ZIP, set `DEVELOPER_ID` and either `NOTARY_PROFILE` or `NOTARIZE_WITH_ASC=1` before running `scripts/release.sh`. The script validates the stapled ticket and Gatekeeper assessment before writing the checksum.

On a matching version tag, the [release workflow](.github/workflows/release.yml) tests the Mac app and builds a signed Windows artifact when Microsoft Artifact Signing is configured. Use an Azure federated identity restricted to release tags with signing permission on the certificate profile. Set repository variables `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `SIGNING_ENDPOINT`, `SIGNING_ACCOUNT` and `SIGNING_PROFILE`. The workflow checks Authenticode and the timestamp before archiving the Windows build. Test on Windows 11 before publishing. Use the hosted smoke tests in [hosted/README.md](hosted/README.md) to check pairing, playback and team access.

## License

MIT; see [LICENSE](./LICENSE). Includes code adapted from [Scrawl](https://github.com/kitlangton/scrawl) (MIT). The bundled WON.ai logo is a trademark and is not covered by the MIT License. See [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md).
