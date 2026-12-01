import Foundation

@main
struct HistoryChecks {
    static func main() throws {
        let track = Track(
            id: UUID(), fileName: "track.m4a", title: "Walk, Then \"Run\"",
            artist: "=Example", album: nil, duration: 100
        )
        let date = Date(timeIntervalSince1970: 0)
        var library = LibrarySnapshot(tracks: [track])
        var session = ListeningSession(trackID: track.id, startedAt: date)

        library.record(session.play)
        precondition(library.plays.isEmpty, "Starting without playback should not count")

        session.advance(to: 8)
        library.record(session.play)
        session.seek(to: 50)
        session.advance(to: 55)
        session.seek(to: 15)
        session.advance(to: 20)
        session.advance(to: 20)
        session.advance(to: 0)
        precondition(session.play.secondsListened == 18, "Count played segments, including rewinds and replays")

        session.seek(to: 98)
        session.finish(at: track.duration)
        library.record(session.play)
        precondition(library.plays.count == 1 && library.plays[0].secondsListened == 20,
                     "A checkpoint should replace the same play")
        precondition(library.plays[0].reachedEnd, "A clean finish should be recorded")

        var repeatPlay = ListeningSession(trackID: track.id, startedAt: date.addingTimeInterval(120))
        repeatPlay.advance(to: 2)
        library.record(repeatPlay.play)
        precondition(library.plays.count == 2 && library.plays[0].id != library.plays[1].id,
                     "Playing the same track again should create a new entry")

        let restored = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(library))
        precondition(restored == library, "The saved library should preserve plays and metadata")

        let csv = String(decoding: library.historyCSV(), as: UTF8.self)
        let rows = csv.components(separatedBy: "\r\n")
        precondition(rows.count == 4 && rows.last == "", "Export one CSV row per play plus a header")
        precondition(rows[1] == "\(repeatPlay.play.id.uuidString),\"'=Example\",\"\",\"Walk, Then \"\"Run\"\"\",1970-01-01T00:02:00.000Z,100.00,2.00,false",
                     "Export the latest play first, with escaped tags and UTC timestamps")
        precondition(rows[2].hasSuffix(",100.00,20.00,true"), "Export track length separately from time played")
        print("Listening history checks passed.")
    }
}
