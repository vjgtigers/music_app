# Needle Log

Needle Log plays audio files from an offline library or Google Drive on iPhone. It keeps listening history on the device. A Google account is only needed to use the Drive tab.

- Import multiple audio files through Files and search songs by title, artist, or album.
- **Library → Artists** and **Albums** group songs by their details, and **Never Played** lists songs you haven't listened to yet. An album's songs are ordered by file name, which usually starts with the track number, and an artist's songs are grouped under their albums. Every Library song list has **Play** and **Shuffle** buttons at the top, and a small heart marks favorites.
- In **Drive**, browse folders under My Drive and stream supported audio files in order. **Computers** at the top of My Drive opens folders that Google Drive for desktop backs up from a computer, and shortcuts open the folder or song they point to. The play button at the top of a folder plays, shuffles or queues its songs. Swipe right on a folder, or touch and hold it, to pin it to the top of My Drive. Pull down in a folder to search its folders and songs by name. Drive tracks start playing as the player receives and buffers audio. They don’t add a downloaded copy to the offline library.
- Play, pause, seek, and move through the displayed list. Background audio and Lock Screen controls are configured in the iOS target.
- A song's ⋯ menu in the Library, Drive and playlists has **Play Next**, **Add to Queue**, **Add to Favorites**, and **Song Details**, which shows its plays, skips, time played, recent sessions, and the rides it played on. In the Library, you can also swipe a song right to play it next or left to add it to the queue. In the queue, the menu has **Remove from Queue**, which moves on to the next song when used on the one playing, and in a playlist it has **Remove from Playlist**. The queue's ⋯ button at the top right shuffles or clears everything after the current song, or saves the queue as a playlist.
- The repeat button at the top left of the queue steps through repeating the whole queue, repeating the current song, and off. While the queue repeats, Next and Previous wrap around.
- The button beside the queue's volume slider picks where audio plays, such as a Bluetooth headset or AirPlay.
- While the queue plays, the line under it shows when the last song will end.
- The moon button in the queue sets a sleep timer that fades out and pauses playback after 15 minutes to 2 hours, or when the current song ends.
- **History** groups sessions by day, can be searched by song, artist or album, and totals time played today and this week, with a chart of the last 7 days, the week's top song, and your listening streak. Swipe right on a session to play its song next, or left to add it to the queue.
- Tap a session in **History** for the exact recorded timestamps, the ride it played during, if any, listening time, coverage, and playback timeline. Pause and resume stay in one session. Replaying a track creates a new session.
- In **History**, use the export button for **Play summaries**, **Playback events**, or **Listened segments**. All three CSVs share `play_id`, and timestamps are in UTC.

## What listening history records

The play summary includes the request, actual start, end, last observed position, end reason, and time played. The event timeline includes playback and buffering transitions, pauses and resumes, audio interruptions, skips, and seek requests with their confirmed or cancelled outcomes. Successful seeks include the before and after positions. Skips made before audio starts also appear, with a blank audio start time.

Listened segments use positions reported by the audio player. A replayed section contributes its duration to listening time each time it plays. Coverage measures how much distinct audio was played. Reaching the end records the player's end event even after a seek. Pause and buffering duration totals use intervals that have closed. The app saves action events, plus periodic progress during playback. If iOS terminates the app without an end event, the session keeps its last recorded timestamp and appears as incomplete. Older records keep their original fields.

## Run it

Open `NeedleLog.xcodeproj` on a Mac with Xcode 16 or later. Select the **NeedleLog** scheme and an iPhone simulator running iOS 17 or later, then choose **Run**. In the app, tap **Import music** and choose an MP3, M4A, or WAV file available in the simulator’s Files app.

To run on an iPhone, choose a signing team under **Signing & Capabilities**, set a unique bundle identifier if Xcode asks for one, and select the iPhone as the run destination. The **NeedleLogWidgets** target, which draws a recording ride on the Lock Screen, is built into the app. Give it the same team. Its bundle identifier is the app's with `.Widgets` added, and its version and build numbers must match the app's. See [Apple’s device and simulator instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

## Record a ride

Open **Rides**, tap **Start Ride** before leaving, and allow location while using the app with Precise Location enabled. You can play music or lock the screen during the ride. A red dot on the Rides tab shows that a ride is recording. Rides show miles, mph and feet, or kilometers, km/h and meters. Choose under **Settings › Appearance › Distance Units**, which starts on your region's usual units. Siri, the distance announcements, the Lock Screen and the CSV export follow the same choice. While it records, the ride also shows on the Lock Screen and in the Dynamic Island with its time, distance, speed and the song playing, and a warning when there's been no GPS fix for a while. Tap it to open the Rides tab. Once the ride is saved, its time and distance stay there for 15 minutes. Turn this off under **Live Activities** in the iPhone's **Settings › Needle Log**. Tap **Finish Ride** when you’re done, then open the saved entry to see the route, distance, elapsed and moving time, average moving speed, top GPS speed, and tracks played during the ride. Music time only includes the portion that overlaps the ride.

- The **Start Ride** and **Finish Ride** shortcuts work from Siri ("Start a ride in Needle Log"), the Shortcuts app, or the Action Button. Start Ride opens Needle Log on the Rides tab, so you can see the ride recording. **Ride Controls** ("Open Ride Controls in Needle Log") opens straight to Ride Controls, which suits the Action Button. Finish Ride asks first, which needs iOS 18 or later, then says the distance, time and top speed. **Shuffle Songs** ("Shuffle Favorites in Needle Log") plays all your songs or your favorites in a random order, and **Favorite Song** ("Favorite this song in Needle Log") adds the playing song to Favorites without opening the app. Two more answer out loud without opening the app: **Ride Status** ("How's my ride in Needle Log") gives the distance, time and top speed so far, and **What’s Playing** ("What's playing in Needle Log") names the song. **Settings › Siri & Shortcuts** lists a phrase for each shortcut and opens Needle Log’s page in the Shortcuts app. Each shortcut accepts several wordings, such as "Shuffle my favorite songs in Needle Log" or "End my ride in Needle Log".
- **Recording Options**, under Ride Controls on the Rides page, holds what happens while a ride records: opening Ride Controls, keeping the screen on, and these:
  - **Play Music When Recording Starts** carries on with what was paused when a ride starts, or shuffles your library if nothing is queued.
  - **Pause Music When Recording Finishes** pauses the music once a ride is saved, whether you finished it in the app or from Siri.
  - **Announce Songs While Recording** reads out each new song's title and artist during a ride, with the music lowered for a moment.
  - **Announce Distance** reads out the distance and time every 1, 5, 10 or 25 miles or kilometers during a ride, such as "5 miles in 12 minutes", the same way.
- **Ride Controls** opens very large Previous, Play and Next buttons with your current speed, the time, and the next song, for a phone on the bike's mount. You can start or finish a ride from it too. The screen stays on while it's open, and a setting opens it whenever recording starts.
- **Totals across rides**, at the top of the list, adds up distance, moving time and top speed for every saved ride, opens the longest and fastest rides, charts the distance ridden each of the last 12 weeks, and shows this year's distance. It also ranks songs by your average moving speed while they played, across every ride, and **Play These Songs** plays the top ten, fastest first.
- Saved rides are grouped by month with each month's distance, and you can search them by name or date. Swipe left on a saved ride, or use the trash button on its page, to delete it. On a ride's page, tap the pencil to name it, and **View on Map** to see the route on a map with the spot where you reached top speed. A ride's statistics include time stopped once it reaches a minute.
- **Export route (GPX)** on a ride shares its route as a GPX file, which most mapping and ride apps can open. **Export all routes (GPX)**, under Ride history, shares every ride's route at once, which also makes a copy of your rides off the phone. **Export ride summaries (CSV)** shares one spreadsheet row per ride with its date, name, distance, times and speeds.
- **Share summary** sends the ride's distance, times and speeds as text.
- **Play These Songs**, under the ride's music, plays the songs from that ride in the order they first played.

**Acceleration and braking** shows the hardest braking and acceleration, when each happened, and how many times either reached 0.3 g or more. The values come from changes in GPS speed measured over about 3 seconds, so rides recorded earlier have them too, and short, sharp stops read lower than their peak. A song's screen compares braking and acceleration during that song with the rest of the ride, and **Replay ride** shows the value at each moment.

**More graphs**, under the route, is meant for a future subscription. Until then, turn on **Assume More Graphs Unlocked** under **Settings › Testing** to open it. It shows speed with the songs that played, a music timeline with pauses, skips and seeks, songs compared by speed or braking, the route colored by speed or braking, time at each speed, stops of 10 seconds or more, g-force, cornering against braking, an estimated lean angle for each corner, and elevation. Cornering and lean are estimated from how fast the GPS direction of travel turns, so they're rough. Everything except elevation comes from data every ride already saves; elevation is saved on rides recorded from this version on. Every graph has **View on Map**, which colors the route on a map by what that graph shows, with a legend and markers such as where each song started, each stop, the hardest braking, the deepest corners, or the highest point.

Tap a song under **Music during the ride** to highlight the corresponding GPS route and see its playback windows. Speed compares time-weighted moving GPS readings while that song played with the rest of the same ride, including other music or silence. Both ends of a speed interval need usable moving speed readings no more than 10 seconds apart. The screen shows how much GPS data each average uses. The result is an observation, since route and traffic can also affect speed.

On the song screen, **Compare across rides** compares short GPS intervals to completed rides with no recorded play of that song. It matches within 20 meters and 25 degrees of travel direction, and reports a result for a song ride once it has at least 15 seconds of matched moving data. The typical difference is the median of the per-ride differences. This is GPS matching and can mix parallel roads close together.

**Replay ride** lets you scrub through the speed chart, move the route marker, and see which song and playback position matched that moment. Tap a pause, rewind, resume, or skip to jump there. **Rides → Explore a demo ride** provides sample GPS and music history for both features. The sample is separate from your library and ride history.

Needle Log stores routes on the device and stops location updates when the ride finishes. Long GPS gaps are excluded from distance and moving time. If iOS or the user terminates the app during recording, the next launch shows the saved portion as an incomplete ride. To verify background behavior, start a short test ride with music on a physical iPhone, lock the screen, then finish and confirm that location fixes and listening data were saved while locked.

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
swiftc NeedleLog/ListeningHistory.swift NeedleLog/ListeningTelemetry.swift NeedleLog/DriveRanges.swift NeedleLog/RideHistory.swift NeedleLog/RoadComparison.swift NeedleLog/RideReplay.swift NeedleLog/RideDemo.swift NeedleLog/DistanceUnit.swift Tests/HistoryChecks.swift -o /tmp/needle-log-history-checks
/tmp/needle-log-history-checks
```

On an iPhone, import two tracks, pause and resume the first, seek forward and back, then let it finish. Check the session in History for the exact seek positions, time played, and `finished` end reason. Skip the next track, use the Lock Screen controls, and confirm the event origins and skip reason. Export the three CSVs and join them by `play_id`. Reopen the app to check persistence.

For Drive, sign in with a configured test user and browse a nested folder containing at least two audio files. Start a large track, seek in both directions, and move to the next track. Check that buffering and seeks don’t increase listening time. Reopen the app to check session restore, then sign out while streaming and confirm the player stops and past plays stay in History.
