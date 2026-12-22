# Arrowclip Hosted

## Product

Price Arrowclip Hosted at **US$7.95 per workspace seat per month**. A solo creator can use a one-seat workspace. The desktop recorder stays free, with local files, clipboard sharing and on-device macOS captions. The subscription pays for a shared video library, access controls and browser playback.

- **Teams** record walkthroughs, feedback and demos with Arrowclip’s on-screen drawing, then share a link people can watch in a browser. Workspace recordings stay with the team when an uploader leaves.
- **Creators** see captions while recording on macOS and leave with a captioned MP4 they can post. Give them timed SRT and WebVTT exports for editors and platforms, plus a hosted video link when a file is inconvenient.

Start with small product teams that already send walkthroughs every week. Cap offers an open-source recorder, hosted viewing links, and captions generated in its Studio editor. Test whether drawing and seeing captions while recording makes the finished Mac MP4 faster to produce. [Cap Studio](https://cap.so/docs/recording/studio-mode)

## Workspace and billing

| Access | What they can do | Seat |
| --- | --- | --- |
| Owner | Manage billing and members, upload, watch, and manage all workspace recordings | Paid |
| Member | Upload, watch workspace recordings, and manage their own recordings and share links | Paid |
| Link viewer | Watch the specific recording while its link is active | Free |

One subscription per workspace, with a one-seat minimum. The owner chooses and prepays for seat capacity. Show the quantity and monthly subtotal before they buy more seats. Send invites only when capacity is available and verify capacity again when an invite is accepted. Pending invitations reserve capacity and count toward the minimum quantity at checkout. Link viewers never consume seats. Member removal ends workspace access and frees the seat for reuse. The owner can schedule unused seats to be removed at renewal. A sole owner transfers ownership or closes the workspace before leaving. One seat is $7.95 per month and five seats are $39.75 per month before tax.

Use Polar Checkout and the Polar Customer Portal (Merchant of Record). Apply verified subscription events idempotently and reconcile paid capacity on the server before granting seats. At the end of paid access, pause uploads and external playback. Give the owner 30 days for export or reactivation, then remove hosted assets according to the published retention policy.

## Recording and sharing

1. Record locally. On Mac, choose **Copy Link** to get an unlisted viewing link right away while the video uploads in the background. The Mac upload sends the MP4, including its visible captions. Browser upload also supports WebM and an optional `transcript.txt` file. Keep capture-window titles, app identifiers, contact sheets and separate audio local by default. Preserve the current recording folder contract and its completion marker. [RecordingStore.swift](Sources/ArrowclipCore/RecordingStore.swift)
2. Open the recording from the workspace library to play, seek and read its transcript if it has one. Live captions baked into the macOS video are visible in playback. Add toggleable closed captions and transcript seeking when timed caption files are available. Leave the optional caption track off by default on videos with visible captions.
3. Restrict new recordings to workspace members. An owner or uploader can create and revoke an unlisted link for outside viewers. The sharing control explains that the uploaded transcript is visible alongside the video to anyone with the active link. Keep other recordings and workspace details behind membership.
4. Authorize video, caption and transcript access on the server. Use private media storage, short-lived access and range playback. Revoke access for new requests when a link is disabled, a recording is deleted or a member is removed, and bound already-issued media access by its expiry. Clean up abandoned uploads and keep incomplete recordings out of the library.

## Rollout

| Milestone | Deliverable | Exit test |
| --- | --- | --- |
| First slice | Email-code sign-in, workspace library and member management, private storage, resumable MP4 or WebM uploads with optional transcripts, recording deletion and revocable unlisted playback | Upload a test clip, play and seek it, open the link in a separate session, and verify a revoked link loses access and a separate workspace cannot fetch any asset |
| Invite-only beta | Vercel site, Railway backend, workspace quota, background cleanup and owner export | Play and seek native macOS and Windows captures in target browsers. Verify paused and interrupted uploads, quota enforcement, cleanup and export |
| Creator workflow | Save timed captions from macOS speech recognition, add SRT and WebVTT exports, and preview the captioned file and share page | Check cue alignment against recorded audio after starting and stopping, including silence, final words and recordings with captions unavailable. Import SRT into an editor and test WebVTT in the player |
| Paid launch | $7.95 seat subscription with a 7-day trial, Polar checkout, customer portal, subscription state and seat changes are built and tested against a stubbed Polar API. Implemented the launch gate, reconciliation, export, and 30-day retention. A real Polar sandbox checkout and verified live credentials remain required | In payment test mode, verify one and five seats, duplicate and out-of-order payment events, failed payment, seat removal, cancellation, export and reactivation. Test local recording and clipboard sharing while offline |

Serve the public site and workspace app on Vercel. Run the Arrowclip API, Postgres, and a private object storage bucket on Railway. Better Auth verifies email codes through the configured mail sender. The API authorizes uploads and playback, and video bytes flow directly between the browser and the bucket. [Deployment setup](hosted/README.md#deploy-on-railway-and-vercel)

Workspaces get a 7-day trial with 5 GiB of storage, then 25 GiB per paid seat, with a 1 GiB limit per video. Arrowclip’s configured macOS bitrate is roughly 12 MB per minute with audio, or about 85 minutes per file at that limit. Measure upload success, time from stop to first successful share, storage and playback cost per seat, repeat workspace sharing and caption exports with pilot teams and creators before setting paid limits. [ScreenRecorder.swift](Sources/Arrowclip/ScreenRecorder.swift)

Start with a small invite-only pilot. Measure whether a guest starts playback and whether the team shares another recording within seven days of that playback. Ask teams about the planned $7.95 per seat per month after they have shared a real recording. Windows 0.4.0 adds tray sharing alongside browser uploads.
