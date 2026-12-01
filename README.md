# Needle Log

Needle Log is an iPhone player for audio files you own. It copies tracks selected in Files into an offline library and keeps a listening history on the device. The app has no account or tracking service.

- Import multiple audio files through Files and search songs by title, artist, or album.
- Play, pause, seek, and move through the displayed list. Background audio and Lock Screen controls are configured in the iOS target.
- See the total play count, when each play started, and how long it lasted. Pause and resume continue the same entry. Starting the track again creates a separate entry.
- In **History**, use the share button to save a CSV to Files. Each row includes a play ID, the artist, album, title, UTC start time, track length, seconds played, and whether playback reached the end.

Playback time is measured from the positions reported by the audio player. Seeking adds no listening time. Replaying a section adds the time it plays again. Reaching the end records where the play ended, even if you sought forward. History is saved periodically during playback and when pausing or changing tracks.

## Run it

Open `NeedleLog.xcodeproj` on a Mac with Xcode 16 or later. Select the **NeedleLog** scheme and an iPhone simulator running iOS 17 or later, then choose **Run**. In the app, tap **Import music** and choose an MP3, M4A, or WAV file available in the simulator’s Files app.

To run on an iPhone, choose a signing team under **Signing & Capabilities**, set a unique bundle identifier if Xcode asks for one, and select the iPhone as the run destination. See [Apple’s device and simulator instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

## Verify playback and history

The Foundation-only history checks can run with Swift on a Mac.

```sh
swiftc NeedleLog/ListeningHistory.swift Tests/HistoryChecks.swift -o /tmp/needle-log-history-checks
/tmp/needle-log-history-checks
```

On an iPhone, import two tracks, pause and resume the first, seek forward and back, then let it finish. Check that the next track starts and History shows separate entries for each play. Replay the first track, export the CSV, and reopen the app to check persistence. Lock the screen during playback and confirm that play, pause, and next work there.
