import Charts
import SwiftUI
import UniformTypeIdentifiers

struct HistoryView: View {
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController
    @ScaledMetric(relativeTo: .body) private var songTitleSize = SongListLabel.titlePointSize
    @ScaledMetric(relativeTo: .caption) private var songDetailSize = SongListLabel.detailPointSize

    @State private var exportDocument: HistoryDocument?
    @State private var exportName = "Needle Log History"
    @State private var presentsExporter = false
    @State private var exportFailed = false
    @State private var search = ""

    var body: some View {
        NavigationStack {
            let snapshot = library.snapshot
            let tracks = Dictionary(uniqueKeysWithValues: snapshot.tracks.map { ($0.id, $0) })
            let shownPlays = snapshot.plays.reversed().filter { play in
                guard !search.isEmpty else { return true }
                guard let track = tracks[play.trackID] else { return false }
                return [track.title, track.artist, track.album].compactMap { $0 }.contains { $0.localizedStandardContains(search) }
            }
            List {
                if let issue = library.storageIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if !snapshot.plays.isEmpty && search.isEmpty {
                    Section("Listening totals") {
                        LabeledContent("Plays", value: snapshot.plays.filter { $0.secondsListened > 0 }.count.formatted())
                        let seconds = snapshot.plays.reduce(0.0) { $0 + $1.secondsListened }
                        LabeledContent("Time played", value: playbackTime(seconds))
                        // Sessions count toward the day and week they started in.
                        let calendar = Calendar.current
                        let today = snapshot.plays.filter { $0.recordDate.map(calendar.isDateInToday) == true }
                        LabeledContent("Played today", value: playbackTime(today.reduce(0.0) { $0 + $1.secondsListened }))
                        let thisWeek = snapshot.plays.filter {
                            $0.recordDate.map { calendar.isDate($0, equalTo: .now, toGranularity: .weekOfYear) } == true
                        }
                        LabeledContent("Played this week", value: playbackTime(thisWeek.reduce(0.0) { $0 + $1.secondsListened }))
                        if let top = Self.topTrack(thisWeek), let track = tracks[top.id] {
                            NavigationLink {
                                SongDetailsView(library: library, track: track)
                            } label: {
                                LabeledContent {
                                    Text(top.plays == 1 ? "1 play" : "\(top.plays.formatted()) plays")
                                } label: {
                                    Text("Top song this week")
                                    Text(track.title)
                                }
                            }
                        }
                        let streak = Self.streak(snapshot.plays)
                        if streak >= 2 {
                            LabeledContent("Listening streak", value: "\(streak.formatted()) days")
                        }
                        let days = Self.dailyListening(snapshot.plays, dayCount: 7)
                        Chart(days) { day in
                            BarMark(x: .value("Day", day.start, unit: .day), y: .value("Minutes", day.seconds / 60))
                                .foregroundStyle(.teal)
                        }
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .day)) { _ in
                                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                            }
                        }
                        .chartYAxisLabel("Minutes")
                        .frame(height: 120)
                        .accessibilityLabel("Minutes played on each of the last 7 days")
                        let skips = snapshot.plays.filter { $0.details?.end?.cause?.isSkip == true }.count
                        LabeledContent("Track skips", value: skips.formatted())
                    }
                }
                ForEach(Self.groupedByDay(shownPlays)) { group in
                    Section {
                        ForEach(group.plays) { play in
                            NavigationLink {
                                PlayDetailView(library: library, player: player, playID: play.id)
                            } label: {
                                historyRow(play, track: tracks[play.trackID])
                            }
                            .listRowInsets(SongListLabel.rowInsets)
                            .swipeActions(edge: .leading) {
                                if let track = tracks[play.trackID] {
                                    Button("Play Next", systemImage: "text.insert") { player.playAfterCurrent([track]) }
                                        .tint(.indigo)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                if let track = tracks[play.trackID] {
                                    Button("Add to Queue", systemImage: "text.append") { player.addToQueue([track]) }
                                        .tint(.teal)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(Self.dayTitle(group.day))
                            Spacer()
                            Text(playbackTime(group.plays.reduce(0) { $0 + $1.secondsListened }))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .overlay {
                if snapshot.plays.isEmpty && library.storageIssue == nil {
                    ContentUnavailableView(
                        "No listening history", systemImage: "clock",
                        description: Text("Songs you play will appear here.")
                    )
                } else if !search.isEmpty && shownPlays.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .navigationTitle("History")
            .searchable(text: $search, prompt: "Songs, artists, albums")
            .popsToRoot()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(ListeningCSV.allCases, id: \.rawValue) { export in
                            Button(export.name + " (CSV)") {
                                player.checkpoint()
                                exportDocument = HistoryDocument(data: library.snapshot.historyCSV(export))
                                exportName = "Needle Log " + export.name
                                presentsExporter = true
                            }
                        }
                    } label: {
                        Label("Export history as CSV", systemImage: "square.and.arrow.up")
                    }
                    .disabled(snapshot.plays.isEmpty)
                }
            }
        }
        .fileExporter(
            isPresented: $presentsExporter, document: exportDocument,
            contentType: .commaSeparatedText, defaultFilename: exportName
        ) { result in
            if case .failure = result { exportFailed = true }
        }
        .alert("History export failed", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try saving the CSV to a different location in Files.")
        }
    }

    /// The song played most often among `plays`, by plays that count, and how many times.
    private static func topTrack(_ plays: [ListeningPlay]) -> (id: UUID, plays: Int)? {
        var counts: [UUID: Int] = [:]
        for play in plays where play.countsAsPlay { counts[play.trackID, default: 0] += 1 }
        // Ties go the same way every time, so the row doesn't flip between songs as the screen updates.
        return counts.max { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }.map { (id: $0.key, plays: $0.value) }
    }

    /// How many days in a row, through today or yesterday, have some listening.
    private static func streak(_ plays: [ListeningPlay]) -> Int {
        let calendar = Calendar.current
        let days = Set(plays.lazy.filter { $0.secondsListened > 0 }.compactMap(\.recordDate).map(calendar.startOfDay))
        var day = calendar.startOfDay(for: .now)
        if !days.contains(day), let yesterday = calendar.date(byAdding: .day, value: -1, to: day) { day = yesterday }
        var count = 0
        while days.contains(day), let previous = calendar.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = previous
        }
        return count
    }

    /// Time played on one day.
    private struct DayListening: Identifiable {
        let start: Date
        let seconds: TimeInterval
        var id: Date { start }
    }

    /// Time played on each of the last `dayCount` days, oldest first, counted toward the day each session started.
    private static func dailyListening(_ plays: [ListeningPlay], dayCount: Int) -> [DayListening] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let starts = (0..<dayCount).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        var seconds: [Date: TimeInterval] = [:]
        for play in plays {
            guard let date = play.recordDate else { continue }
            seconds[calendar.startOfDay(for: date), default: 0] += play.secondsListened
        }
        return starts.map { DayListening(start: $0, seconds: seconds[$0] ?? 0) }
    }

    /// Sessions from one day, or a session without a date.
    private struct DayGroup: Identifiable {
        let day: Date?
        var plays: [ListeningPlay]
        /// Its first session's, which no other group has.
        let id: UUID
    }

    /// Splits sessions, newest first, into runs from the same day. A session without a date gets a run of its own.
    private static func groupedByDay(_ plays: [ListeningPlay]) -> [DayGroup] {
        var groups: [DayGroup] = []
        for play in plays {
            let day = play.recordDate.map { Calendar.current.startOfDay(for: $0) }
            if let last = groups.last, last.day == day, day != nil {
                groups[groups.count - 1].plays.append(play)
            } else {
                groups.append(DayGroup(day: day, plays: [play], id: play.id))
            }
        }
        return groups
    }

    private static func dayTitle(_ day: Date?) -> String {
        guard let day else { return "Date unknown" }
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: .now, toGranularity: .year)
        return sameYear
            ? day.formatted(.dateTime.weekday(.wide).month(.wide).day())
            : day.formatted(.dateTime.month(.wide).day().year())
    }

    private func historyRow(_ play: ListeningPlay, track: Track?) -> some View {
        let artist = track?.artist ?? "Unknown artist"
        let source = track?.driveSource == nil ? artist : artist + " · Google Drive"
        // The day is in the section header.
        let date = play.recordDate?.formatted(date: .omitted, time: .shortened)
        let summary = [listeningSummary(for: play), date].compactMap { $0 }.joined(separator: " · ")

        return HStack(spacing: SongListLabel.artworkSpacing) {
            TrackThumbnail(track: track)
            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? "Unknown track")
                    .font(.system(size: songTitleSize))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(source).font(.system(size: songDetailSize)).foregroundStyle(.secondary)
                Text(summary)
                    .font(.system(size: songDetailSize).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: SongListLabel.minimumHeight)
        .accessibilityElement(children: .combine)
    }

    private func listeningSummary(for play: ListeningPlay) -> String {
        if play.startedAt != nil { return "\(listeningTime(play.secondsListened)) played" }
        return player.recordingPlayID == play.id ? "Waiting for audio" : "Playback didn’t start"
    }
}

/// One song's details and how it has been listened to, counted as Most Played and Most Skipped count them.
struct SongDetailsView: View {
    @ObservedObject var library: MusicLibrary
    let track: Track
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let plays = library.snapshot.plays.filter { $0.trackID == track.id }
        let playedDates = plays.filter { $0.secondsListened > 0 }.compactMap(\.recordDate)
        List {
            Section("Song") {
                LabeledContent("Title", value: track.title)
                if let artist = track.artist { LabeledContent("Artist", value: artist) }
                if let album = track.album { LabeledContent("Album", value: album) }
                if track.duration > 0 { LabeledContent("Length", value: playbackTime(track.duration)) }
                LabeledContent("Source", value: track.driveSource == nil ? "Offline library" : "Google Drive")
            }
            Section("Listening") {
                LabeledContent("Plays", value: plays.filter(\.countsAsPlay).count.formatted())
                LabeledContent("Time played", value: playbackTime(plays.reduce(0) { $0 + $1.secondsListened }))
                LabeledContent("Skips", value: plays.filter(\.countsAsSkip).count.formatted())
                if let first = playedDates.min() {
                    LabeledContent("First played", value: first.formatted(date: .abbreviated, time: .shortened))
                }
                if let last = playedDates.max() {
                    LabeledContent("Last played", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if let rides = RideRecorder.current?.rides, !rides.isEmpty {
                    let songRides = rides.filter { !$0.musicTracks(from: plays, through: $0.lastRecordedAt).isEmpty }
                    if songRides.isEmpty {
                        LabeledContent("Rides it played on", value: "None")
                    } else {
                        NavigationLink {
                            SongRidesView(rides: songRides, allRides: rides, history: library.snapshot)
                        } label: {
                            LabeledContent("Rides it played on", value: songRides.count.formatted())
                        }
                    }
                }
            }
            let recent = plays.compactMap { play in play.recordDate.map { (play, $0) } }
                .sorted { $0.1 > $1.1 }
                .prefix(Self.recentSessionCount)
            if !recent.isEmpty {
                Section("Recent sessions") {
                    ForEach(recent, id: \.0.id) { play, date in
                        LabeledContent(date.formatted(date: .abbreviated, time: .shortened),
                                       value: Self.sessionSummary(play))
                    }
                }
            }
            ListEndNote("A play counts once the song plays for 30 seconds or reaches its end. "
                        + "A skip is pressing Next before most of the song has played.")
        }
        .navigationTitle("Song Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private static let recentSessionCount = 5

    /// How long a session played, and whether it finished or was skipped.
    private static func sessionSummary(_ play: ListeningPlay) -> String {
        let outcome = play.reachedEnd ? "Finished" : play.countsAsSkip ? "Skipped" : nil
        return [playbackTime(play.secondsListened), outcome].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct PlayDetailView: View {
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController
    let playID: UUID

    var body: some View {
        if let play = library.snapshot.plays.first(where: { $0.id == playID }) {
            let track = library.snapshot.tracks.first { $0.id == play.trackID }
            List {
                Section("Session") {
                    LabeledContent("Source", value: track?.driveSource == nil ? "Offline library" : "Google Drive")
                    if let details = play.details {
                        LabeledContent("Requested", value: dateTime(details.requestedAt))
                    }
                    let start = play.startedAt.map(dateTime) ?? (player.recordingPlayID == play.id ? "Pending" : "Audio didn’t start")
                    LabeledContent("Started", value: start)
                    if let end = play.details?.end {
                        LabeledContent("Ended", value: dateTime(end.time))
                    } else if let details = play.details {
                        LabeledContent("Last recorded", value: dateTime(details.lastRecordedAt))
                    }
                    LabeledContent("Result", value: result(for: play))
                    LabeledContent("Time played", value: listeningTime(play.secondsListened))
                    // Rides are listed newest first, and a play overlaps at most one of them.
                    if let rides = RideRecorder.current?.rides,
                       let ride = rides.first(where: { !$0.musicTracks(from: [play], through: $0.lastRecordedAt).isEmpty }) {
                        NavigationLink {
                            RideDetailView(ride: ride, rides: rides, history: library.snapshot, play: { tracks in
                                if let first = tracks.first { player.play(first, in: tracks) }
                            })
                        } label: {
                            LabeledContent("During a ride",
                                           value: ride.name ?? ride.startedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }

                if let details = play.details {
                    metrics(details)
                    Section("Timeline") {
                        ForEach(Array(details.events.enumerated()), id: \.offset) { _, event in
                            eventRow(event)
                        }
                    }
                    if !details.segments.isEmpty {
                        Section("Listened sections") {
                            ForEach(Array(details.segments.enumerated()), id: \.offset) { _, segment in
                                LabeledContent(
                                    "\(playbackTime(segment.startPosition)) → \(playbackTime(segment.endPosition))",
                                    value: listeningTime(segment.endPosition - segment.startPosition)
                                )
                            }
                        }
                    }
                } else {
                    Text("This play was recorded before detailed timelines were available.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(track?.title ?? "Listening session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let track {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Play Song", systemImage: "play.fill") { player.play(track, in: [track]) }
                            Button("Play Next", systemImage: "text.insert") { player.playAfterCurrent([track]) }
                            Button("Add to Queue", systemImage: "text.append") { player.addToQueue([track]) }
                        } label: {
                            Label("Play options", systemImage: "play.circle")
                        }
                        .menuOrder(.fixed)
                    }
                }
            }
            .onAppear { player.checkpoint() }
        }
    }

    private func metrics(_ details: ListeningDetails) -> some View {
        let totals = details.totals
        return Section("Listening behavior") {
            if let startup = totals.startupSeconds {
                LabeledContent("Time to start", value: listeningTime(startup))
            }
            LabeledContent("Unique audio played", value: listeningTime(totals.uniqueSeconds))
            if let duration = details.duration, duration > 0 {
                let coverage = min(1, totals.uniqueSeconds / duration).formatted(.percent.precision(.fractionLength(1)))
                LabeledContent("Track coverage", value: coverage)
            }
            LabeledContent("Fast-forwarded", value: "\(listeningTime(totals.forwardSeconds)) · \(totals.forwardCount)")
            LabeledContent("Rewound", value: "\(listeningTime(totals.rewindSeconds)) · \(totals.rewindCount)")
            LabeledContent("Paused", value: "\(listeningTime(totals.pausedSeconds)) · \(totals.pauseCount)")
            LabeledContent("Buffering", value: "\(listeningTime(totals.bufferSeconds)) · \(totals.bufferCount)")
        }
    }

    private func eventRow(_ event: ListeningEvent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.kind.title).font(.headline)
            Text(dateTime(event.time)).font(.caption).foregroundStyle(.secondary)
            if let destination = event.destination {
                let positions = "\(listeningTime(event.position)) → \(listeningTime(destination))"
                let delta = destination - event.position
                if event.kind == .seekCompleted, delta != 0 {
                    Text("\(positions) · \(delta > 0 ? "+" : "−")\(listeningTime(abs(delta)))")
                        .font(.subheadline.monospacedDigit())
                } else {
                    Text(positions).font(.subheadline.monospacedDigit())
                }
            } else {
                Text("At \(playbackTime(event.position))").font(.subheadline.monospacedDigit())
            }
            let source = [event.origin.title, event.cause?.title, event.elapsed.map(listeningTime)].compactMap { $0 }
            Text(source.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func result(for play: ListeningPlay) -> String {
        if let end = play.details?.end {
            switch end.cause {
            case .next?: return "Skipped to next track"
            case .previous?: return "Skipped to previous track"
            default: return end.cause?.title ?? "Ended"
            }
        }
        if play.reachedEnd { return "Reached track end" }
        if play.details == nil { return "Unknown" }
        return player.recordingPlayID == play.id ? "In progress" : "Incomplete record"
    }

    private func dateTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }
}

private func listeningTime(_ seconds: TimeInterval) -> String {
    if seconds >= 60 { return playbackTime(seconds) }
    return seconds.formatted(.number.precision(.fractionLength(0...1))) + " s"
}

private extension ListeningEventKind {
    var title: String {
        switch self {
        case .requested: "Playback requested"
        case .started: "Audio started"
        case .paused: "Paused"
        case .resumed: "Audio resumed"
        case .ended: "Playback ended"
        case .resumeRequested: "Resume requested"
        case .pauseEnded: "Pause ended"
        case .seekRequested: "Seek requested"
        case .seekCompleted: "Seek completed"
        case .seekCancelled: "Seek cancelled"
        case .bufferingStarted: "Buffering started"
        case .bufferingEnded: "Buffering ended"
        case .positionJumped: "Unexpected position change"
        }
    }
}

private extension ListeningCause {
    var title: String {
        switch self {
        case .selection: "Track selection"
        case .next: "Next track"
        case .previous: "Previous track or restart"
        case .autoplay: "Automatic advance"
        case .replay: "Track replay"
        case .retry: "Playback retry"
        case .scrubber: "Playback position control"
        case .finished: "Reached track end"
        case .signedOut: "Signed out of Drive"
        case .interrupted: "Audio interruption"
        case .routeLost: "Audio device disconnected"
        case .playbackError: "Playback error"
        case .removed: "Song removed from library"
        case .resumedSession: "Resumed from last session"
        }
    }
}

private extension ListeningOrigin {
    var title: String {
        switch self {
        case .app: "Needle Log"
        case .remote: "iOS media controls"
        case .system: "Automatic or system event"
        }
    }
}

private struct HistoryDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
