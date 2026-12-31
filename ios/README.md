# Arrowclip for iPhone

Record yourself or the phone screen. When you stop, the captioned video is on the clipboard. iOS 26 or later.

The app shares its caption, edit, trim and storage code with the Mac app (`../Sources`). Screen recording uses the `Broadcast` extension, which leaves its movie in the App Group inbox for the app to mix and caption.

```sh
xcodegen generate
xcodebuild test -project Arrowclip.xcodeproj -scheme Arrowclip -destination 'platform=iOS Simulator,name=iPhone 17'
```

The simulator has no camera or speech model. Launch with `-demoVideo <movie>` and `-demoCaptions "0|2|First line;2|4|Second line"` to use a movie in their place. Test the camera, live captions and screen recording on an iPhone.

The app opens on a splash, then asks for sign-in (`WelcomeView.swift`) with Apple (`SignInWithAppleButton`) or Google (`ASWebAuthenticationSession` with PKCE), keeps the session in the Keychain, and uses the Mac app's sharing code to upload. To test links against a local server, launch a debug build with `-hostedOrigin http://127.0.0.1:55439 -hostedToken <signed session>` and run the API with `BETTER_AUTH_URL` set to the same origin.

## Widget

`Widget/` draws the latest video, its views and the Camera and Screen buttons, plus two Control Center controls. The app writes a snapshot with a small thumbnail to the shared keychain group (`WidgetSync.swift`) and clears it on sign out; the widget never goes online. Views refresh when the app opens and in a background refresh, at most hourly.

## App Store

To send a build to TestFlight, raise `CURRENT_PROJECT_VERSION`, run `xcodegen generate`, archive for `generic/platform=iOS`, export with `ExportOptions.plist` and upload the IPA.

`AppStore/` holds the listing text and screenshots. `compose.mjs` frames `captures/` (iPhone 17 Pro Max, 1320 × 2868) into `screenshots/`. The person in the captures is from [Mixkit video 28287](https://mixkit.co/free-stock-video/man-talking-head-on-on-a-chroma-background-28287/), used under the Mixkit Stock Video Free License on a plain backdrop.
