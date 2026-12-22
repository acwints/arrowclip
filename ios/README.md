# Arrowclip for iPhone

Record yourself or the phone screen. When you stop, the captioned video is on the clipboard. iOS 26 or later.

The app shares its caption, edit, trim and storage code with the Mac app (`../Sources`). Screen recording uses the `Broadcast` extension, which leaves its movie in the App Group inbox for the app to mix and caption.

```sh
xcodegen generate
xcodebuild test -project Arrowclip.xcodeproj -scheme Arrowclip -destination 'platform=iOS Simulator,name=iPhone 17'
```

The simulator has no camera or speech model. Launch with `-demoVideo <movie>` and `-demoCaptions "0|2|First line;2|4|Second line"` to use a movie in their place. Test the camera, live captions and screen recording on an iPhone.

## App Store

`AppStore/` holds the listing text and screenshots. `compose.mjs` frames `captures/` (iPhone 17 Pro Max, 1320 × 2868) into `screenshots/`. The person in the captures is from [Mixkit video 28287](https://mixkit.co/free-stock-video/man-talking-head-on-on-a-chroma-background-28287/), used under the Mixkit Stock Video Free License on a plain backdrop.
