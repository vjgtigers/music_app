# Needle Log

Needle Log plays audio files from an offline library or Google Drive on iPhone. It keeps listening history on the device. A Google account is only needed to use the Drive tab.

- Import multiple audio files through Files and search songs by title, artist, or album.
- In **Drive**, browse folders under My Drive and stream supported audio files in order. Drive tracks start playing as the player receives and buffers audio. They don’t add a downloaded copy to the offline library.
- Play, pause, seek, and move through the displayed list. Background audio and Lock Screen controls are configured in the iOS target.
- See the total play count, when each play started, and how long it lasted. Pause and resume continue the same entry. Starting the track again creates a separate entry.
- In **History**, use the share button to save a CSV to Files. Each row includes a play ID, the artist, album, title, UTC start time, track length, seconds played, and whether playback reached the end.

Playback time is measured from the positions reported by the audio player. Seeking adds no listening time. Replaying a section adds the time it plays again. Reaching the end records where the play ended, even if you sought forward. History is saved periodically during playback and when pausing or changing tracks.

## Run it

Open `NeedleLog.xcodeproj` on a Mac with Xcode 16 or later. Select the **NeedleLog** scheme and an iPhone simulator running iOS 17 or later, then choose **Run**. In the app, tap **Import music** and choose an MP3, M4A, or WAV file available in the simulator’s Files app.

To run on an iPhone, choose a signing team under **Signing & Capabilities**, set a unique bundle identifier if Xcode asks for one, and select the iPhone as the run destination. See [Apple’s device and simulator instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

## Connect Google Drive

1. In a Google Cloud project, [enable the Google Drive API](https://developers.google.com/workspace/guides/enable-apis).
2. In **Google Auth Platform**, set up [Branding, Audience, and Data Access](https://developers.google.com/workspace/guides/configure-oauth-consent). Add the `https://www.googleapis.com/auth/drive.readonly` scope. For an external project in Testing, add your Google account as a test user.
3. Under **Clients**, create an OAuth client of type **iOS**. Use the app’s bundle ID from Xcode. The default is `local.needlelog.iphone`. Copy the **Client ID** and **iOS URL scheme** from the Google client. [Google’s iOS setup guide](https://developers.google.com/identity/sign-in/ios/start-integrating).
4. Create `Config/GoogleDrive.local.xcconfig` next to `Config/GoogleDrive.xcconfig`. The local file is ignored by Git. Paste the real values from Google in place of the examples below. If you chose a different bundle ID in step 3, also set `NEEDLELOG_BUNDLE_ID` here to the same value.

   ```xcconfig
   GOOGLE_IOS_CLIENT_ID = 123-example.apps.googleusercontent.com
   GOOGLE_REVERSED_CLIENT_ID = com.googleusercontent.apps.123-example
   ```

5. Build and run again in Xcode. Open **Drive**, tap **Sign in with Google**, and grant read access. Open a folder and tap a song. Use the account menu to sign out and stop any Drive stream.

Xcode resolves the Google Sign-In package when opening the project. The SDK handles Google credentials and stores the session in the device Keychain. Google considers `drive.readonly` a restricted scope because it can read all Drive files. Account-wide browsing uses this scope, so a public release needs [Google’s restricted-scope verification](https://developers.google.com/workspace/drive/api/guides/api-specific-auth).

## Verify playback and history

The Foundation-only history and Drive range checks can run with Swift on a Mac.

```sh
swiftc NeedleLog/ListeningHistory.swift NeedleLog/DriveRanges.swift Tests/HistoryChecks.swift -o /tmp/needle-log-history-checks
/tmp/needle-log-history-checks
```

On an iPhone, import two tracks, pause and resume the first, seek forward and back, then let it finish. Check that the next track starts and History shows separate entries for each play. Replay the first track, export the CSV, and reopen the app to check persistence. Lock the screen during playback and confirm that play, pause, and next work there.

For Drive, sign in with a configured test user and browse a nested folder containing at least two audio files. Start a large track, seek in both directions, and move to the next track. Check that buffering and seeks don’t increase listening time. Reopen the app to check session restore, then sign out while streaming and confirm the player stops and past plays stay in History.
