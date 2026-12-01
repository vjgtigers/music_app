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

        let localData = try JSONEncoder().encode(library)
        precondition(!String(decoding: localData, as: UTF8.self).contains("driveSource"), "Older local tracks omit the Drive source")
        let restored = try JSONDecoder().decode(LibrarySnapshot.self, from: localData)
        precondition(restored == library, "The saved library should preserve plays and metadata")

        let csv = String(decoding: library.historyCSV(), as: UTF8.self)
        let rows = csv.components(separatedBy: "\r\n")
        precondition(rows.count == 4 && rows.last == "", "Export one CSV row per play plus a header")
        precondition(rows[1] == "\(repeatPlay.play.id.uuidString),\"'=Example\",\"\",\"Walk, Then \"\"Run\"\"\",1970-01-01T00:02:00.000Z,100.00,2.00,false",
                     "Export the latest play first, with escaped tags and UTC timestamps")
        precondition(rows[2].hasSuffix(",100.00,20.00,true"), "Export track length separately from time played")

        var streamed = track
        streamed.driveSource = DriveSource(accountID: "account", fileID: "song", mimeType: "audio/mp4")
        streamed.duration = 0
        library.tracks = [streamed]
        let streamedData = try JSONEncoder().encode(library)
        let restoredStream = try JSONDecoder().decode(LibrarySnapshot.self, from: streamedData)
        precondition(restoredStream == library, "A Drive track must retain its source and plays across launches")
        let streamedRow = String(decoding: library.historyCSV(), as: UTF8.self).components(separatedBy: "\r\n")[1]
        precondition(streamedRow.hasSuffix(",,2.00,false"), "Omit the duration until the player knows it")

        checkDriveRanges()
        print("Listening history and Drive range checks passed.")
    }

    private static func checkDriveRanges() {
        let range = DriveByteRange(offset: 900, before: 10_000, maxLength: 512)!
        precondition(range.header == "bytes=900-1411", "Limit each request to the chunk size")
        let finalChunk = DriveContentRange(header: "bytes 900-999/1000", requested: range)
        precondition(finalChunk?.resourceLength == 1_000 && finalChunk?.byteCount == 100,
                     "Accept a response that ends at the end of the file")
        precondition(DriveContentRange(header: "bytes 899-999/1000", requested: range) == nil,
                     "Reject a response with the wrong starting offset")
        precondition(DriveContentRange(header: "bytes 900-1500/2000", requested: range) == nil,
                     "Reject a response larger than requested")
        precondition(DriveContentRange.lengthAtEnd(header: "bytes */1000", requestedOffset: 1_000) == 1_000,
                     "Recognize an EOF response when the player reads past the file")
        precondition(DriveContentRange.lengthAtEnd(header: "bytes */1000", requestedOffset: 900) == nil,
                     "Reject EOF while audio bytes should remain")
        precondition(DriveByteRange(offset: Int64.max - 2, before: Int64.max, maxLength: 512)?.end == Int64.max - 1,
                     "Cap the range without overflowing at large offsets")
    }
}
