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

struct DriveSource: Codable, Hashable {
    let accountID: String
    let fileID: String
    let mimeType: String
}

struct ListeningPlay: Identifiable, Codable, Equatable {
    let id: UUID
    let trackID: UUID
    var startedAt: Date?
    var secondsListened: TimeInterval = 0
    var reachedEnd = false
    var details: ListeningDetails? = nil

    var recordDate: Date? { startedAt ?? details?.requestedAt }
    var isRecordable: Bool { details != nil || secondsListened > 0 }
}

enum ListeningCSV: String, CaseIterable {
    case plays, events, segments

    var name: String {
        switch self {
        case .plays: "Play summaries"
        case .events: "Playback events"
        case .segments: "Listened segments"
        }
    }
}

struct Playlist: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    var trackIDs: [UUID] = []
}

struct LibrarySnapshot: Codable, Equatable {
    var tracks: [Track]
    var plays: [ListeningPlay]
    var playlists: [Playlist]
    var favoriteTrackIDs: [UUID]

    private enum CodingKeys: String, CodingKey {
        case tracks, plays, playlists, favoriteTrackIDs
    }

    init(tracks: [Track] = [], plays: [ListeningPlay] = [], playlists: [Playlist] = [], favoriteTrackIDs: [UUID] = []) {
        self.tracks = tracks
        self.plays = plays
        self.playlists = playlists
        self.favoriteTrackIDs = favoriteTrackIDs
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try values.decode([Track].self, forKey: .tracks)
        plays = try values.decode([ListeningPlay].self, forKey: .plays)
        playlists = try values.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
        favoriteTrackIDs = try values.decodeIfPresent([UUID].self, forKey: .favoriteTrackIDs) ?? []
    }

    mutating func record(_ play: ListeningPlay) {
        guard play.isRecordable else { return }

        // Checkpoints update the active play, while replaying a song creates a new ID.
        if plays.last?.id == play.id {
            plays[plays.count - 1] = play
        } else {
            plays.append(play)
        }
    }

    func historyCSV(_ export: ListeningCSV = .plays) -> Data {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestamp.timeZone = TimeZone(secondsFromGMT: 0)
        switch export {
        case .plays: return playCSV(timestamp)
        case .events: return eventCSV(timestamp)
        case .segments: return segmentCSV(timestamp)
        }
    }

    private func playCSV(_ timestamp: ISO8601DateFormatter) -> Data {
        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var lines = [
            "play_id,artist,album,track,started_at_utc,track_duration_seconds,seconds_listened,reached_end,"
            + "track_id,source,requested_at_utc,ended_at_utc,last_recorded_at_utc,end_reason,last_position_seconds,"
            + "startup_seconds,seek_requests,fast_forward_count,fast_forward_seconds,rewind_count,rewind_seconds,"
            + "pause_count,paused_seconds,buffer_count,buffer_seconds,unique_seconds_listened,coverage_percent"
        ]
        for play in plays.reversed() {
            let track = tracksByID[play.trackID]
            let details = play.details
            let end = details?.end
            let totals = details?.totals
            let trackLength = details?.duration ?? (details == nil ? track?.duration : nil)
            let length = trackLength.flatMap { $0 > 0 ? $0 : nil }
            let coverage = length.flatMap { duration in totals.map { min(100, 100 * $0.uniqueSeconds / duration) } }
            var row = [
                play.id.uuidString, Self.csvCell(track?.artist ?? ""), Self.csvCell(track?.album ?? ""),
                Self.csvCell(track?.title ?? ""), play.startedAt.map { timestamp.string(from: $0) } ?? "",
                Self.decimal(length, places: 2), Self.decimal(play.secondsListened, places: 2),
                play.reachedEnd ? "true" : "false", play.trackID.uuidString,
                track.map { $0.driveSource == nil ? "local" : "google_drive" } ?? ""
            ]
            row += [
                details.map { timestamp.string(from: $0.requestedAt) } ?? "",
                end.map { timestamp.string(from: $0.time) } ?? "",
                details.map { timestamp.string(from: $0.lastRecordedAt) } ?? "",
                end?.cause?.rawValue ?? "", Self.decimal(details?.lastPosition),
                Self.decimal(totals?.startupSeconds), totals.map { String($0.seekRequests) } ?? ""
            ]
            row += [
                totals.map { String($0.forwardCount) } ?? "", Self.decimal(totals?.forwardSeconds),
                totals.map { String($0.rewindCount) } ?? "", Self.decimal(totals?.rewindSeconds)
            ]
            row += [
                totals.map { String($0.pauseCount) } ?? "", Self.decimal(totals?.pausedSeconds),
                totals.map { String($0.bufferCount) } ?? "", Self.decimal(totals?.bufferSeconds),
                Self.decimal(totals?.uniqueSeconds), Self.decimal(coverage)
            ]
            lines.append(row.joined(separator: ","))
        }
        return Self.csvData(lines)
    }

    private func eventCSV(_ timestamp: ISO8601DateFormatter) -> Data {
        var lines = ["play_id,sequence,event,at_utc,origin,cause,position_seconds,destination_seconds,delta_seconds,elapsed_seconds,action_id"]
        for play in plays.reversed() {
            for (index, event) in (play.details?.events ?? []).enumerated() {
                let delta = event.kind == .seekCompleted || event.kind == .positionJumped
                    ? event.destination.map { $0 - event.position } : nil
                lines.append([
                    play.id.uuidString, String(index + 1), event.kind.rawValue, timestamp.string(from: event.time),
                    event.origin.rawValue, event.cause?.rawValue ?? "", Self.decimal(event.position),
                    Self.decimal(event.destination), Self.decimal(delta), Self.decimal(event.elapsed), event.actionID?.uuidString ?? ""
                ].joined(separator: ","))
            }
        }
        return Self.csvData(lines)
    }

    private func segmentCSV(_ timestamp: ISO8601DateFormatter) -> Data {
        var lines = ["play_id,sequence,started_at_utc,ended_at_utc,start_position_seconds,end_position_seconds,seconds_played"]
        for play in plays.reversed() {
            for (index, segment) in (play.details?.segments ?? []).enumerated() {
                lines.append([
                    play.id.uuidString, String(index + 1), timestamp.string(from: segment.startedAt),
                    timestamp.string(from: segment.endedAt), Self.decimal(segment.startPosition),
                    Self.decimal(segment.endPosition), Self.decimal(segment.endPosition - segment.startPosition)
                ].joined(separator: ","))
            }
        }
        return Self.csvData(lines)
    }

    private static func decimal(_ value: TimeInterval?, places: Int = 3) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func csvData(_ lines: [String]) -> Data {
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
