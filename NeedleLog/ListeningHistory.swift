import Foundation

struct Track: Identifiable, Codable, Equatable {
    let id: UUID
    let fileName: String
    var title: String
    var artist: String?
    var album: String?
    var duration: TimeInterval
    var driveSource: DriveSource? = nil
}

struct DriveSource: Codable, Equatable {
    let accountID: String
    let fileID: String
    let mimeType: String
}

struct ListeningPlay: Identifiable, Codable, Equatable {
    let id: UUID
    let trackID: UUID
    let startedAt: Date
    var secondsListened: TimeInterval = 0
    var reachedEnd = false
}

struct ListeningSession {
    private(set) var play: ListeningPlay
    private var position: TimeInterval

    init(trackID: UUID, startedAt: Date = .now, position: TimeInterval = 0) {
        play = ListeningPlay(id: UUID(), trackID: trackID, startedAt: startedAt)
        self.position = position
    }

    mutating func advance(to newPosition: TimeInterval) {
        guard newPosition.isFinite, newPosition >= position else { return }
        play.secondsListened += newPosition - position
        position = newPosition
    }

    // A seek changes the position used by the next sample without adding time.
    mutating func seek(to newPosition: TimeInterval) {
        position = newPosition
    }

    mutating func finish(at end: TimeInterval) {
        advance(to: end)
        play.reachedEnd = true
    }
}

struct LibrarySnapshot: Codable, Equatable {
    var tracks: [Track] = []
    var plays: [ListeningPlay] = []

    mutating func record(_ play: ListeningPlay) {
        guard play.secondsListened > 0 else { return }

        // Checkpoints update the active play, while replaying a song creates a new ID.
        if plays.last?.id == play.id {
            plays[plays.count - 1] = play
        } else {
            plays.append(play)
        }
    }

    func historyCSV() -> Data {
        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestamp.timeZone = TimeZone(secondsFromGMT: 0)
        let locale = Locale(identifier: "en_US_POSIX")
        var lines = ["play_id,artist,album,track,started_at_utc,track_duration_seconds,seconds_listened,reached_end"]

        for play in plays.reversed() {
            let track = tracksByID[play.trackID]
            let row = [
                play.id.uuidString,
                Self.csvCell(track?.artist ?? ""),
                Self.csvCell(track?.album ?? ""),
                Self.csvCell(track?.title ?? ""),
                timestamp.string(from: play.startedAt),
                track.flatMap { $0.duration > 0 ? String(format: "%.2f", locale: locale, $0.duration) : nil } ?? "",
                String(format: "%.2f", locale: locale, play.secondsListened),
                play.reachedEnd ? "true" : "false"
            ]
            lines.append(row.joined(separator: ","))
        }

        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func csvCell(_ value: String) -> String {
        let firstContentCharacter = value.first { !$0.isWhitespace }
        // Neutralize spreadsheet formulas in tags supplied by an imported file.
        let startsFormula = firstContentCharacter.map { "=+-@".contains($0) } ?? false
        let safeValue = startsFormula ? "'" + value : value
        return "\"" + safeValue.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
