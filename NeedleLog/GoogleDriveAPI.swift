import Foundation

struct DriveFile: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    let capabilities: Capabilities?

    struct Capabilities: Decodable, Hashable {
        let canDownload: Bool?
    }

    static let folderMimeType = "application/vnd.google-apps.folder"

    var isFolder: Bool { mimeType == Self.folderMimeType }
    var canStream: Bool { capabilities?.canDownload != false }

    var isPlayableMedia: Bool {
        guard !mimeType.hasPrefix("application/vnd.google-apps.") else { return false }
        let fileExtension = (name as NSString).pathExtension.lowercased()
        return mimeType.hasPrefix("audio/") || Self.audioExtensions.contains(fileExtension)
            || Self.videoTypes.contains(mimeType) || Self.videoExtensions.contains(fileExtension)
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "alac", "caf"]
    private static let videoTypes: Set<String> = ["video/mp4", "video/x-m4v", "video/quicktime"]
    private static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]
}

enum DriveError: LocalizedError {
    case signInRequired, permissionRequired, unavailable, fileMissing, invalidResponse, presentationUnavailable

    var errorDescription: String? {
        switch self {
        case .signInRequired: "Sign in to Google Drive again to continue."
        case .permissionRequired: "Google Drive didn’t grant access to these files. Check your Drive permissions."
        case .unavailable: "Google Drive is currently unavailable. Try again in a moment."
        case .fileMissing: "This file or folder is no longer available in Drive."
        case .invalidResponse: "Google Drive returned audio data that Needle Log couldn’t read."
        case .presentationUnavailable: "Open Google Drive from Connections and try signing in again."
        }
    }
}

enum GoogleDriveAPI {
    static let scope = "https://www.googleapis.com/auth/drive.readonly"
    private static let filesURL = URL(string: "https://www.googleapis.com/drive/v3/files")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: DriveRedirectPolicy(), delegateQueue: nil)
    }()

    private struct ListPage: Decodable {
        let files: [ListedFile]?
        let nextPageToken: String?
    }

    /// An entry as Drive lists it. A shortcut carries the ID and type of the file or folder it points to.
    private struct ListedFile: Decodable {
        let id: String
        let name: String
        let mimeType: String
        let parents: [String]?
        let capabilities: DriveFile.Capabilities?
        let shortcutDetails: ShortcutDetails?

        struct ShortcutDetails: Decodable {
            let targetId: String?
            let targetMimeType: String?
        }

        /// The entry to show. A shortcut becomes the file or folder it points to, under the shortcut's name.
        var resolved: DriveFile? {
            guard mimeType == "application/vnd.google-apps.shortcut" else {
                return DriveFile(id: id, name: name, mimeType: mimeType, capabilities: capabilities)
            }
            guard let targetID = shortcutDetails?.targetId, let targetType = shortcutDetails?.targetMimeType else {
                return nil
            }
            // The target's download permission isn't listed with the shortcut, so playback reports it if refused.
            return DriveFile(id: targetID, name: name, mimeType: targetType, capabilities: nil)
        }
    }

    private static let listFields =
        "nextPageToken,files(id,name,mimeType,parents,capabilities(canDownload),shortcutDetails(targetId,targetMimeType))"

    struct MediaChunk {
        let data: Data
        let resourceLength: Int64
    }

    /// The folders and playable files in a folder. Shortcuts to folders and songs are listed as their targets.
    static func contents(of folderID: String, token: String) async throws -> [DriveFile] {
        let parent = folderID.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let listed = try await list(query: "'\(parent)' in parents and trashed = false", pageSize: 200, token: token)
        var seenIDs: Set<String> = []
        // A folder can hold both a song and a shortcut to it, so each target is listed once.
        return listed.compactMap(\.resolved).filter { file in
            (file.isFolder || file.isPlayableMedia) && seenIDs.insert(file.id).inserted
        }
    }

    /// The top-level folders of Drive's Computers section, which Google Drive for desktop backs up.
    /// Drive has no folder ID or documented query for that section. Each computer's folder sits outside My Drive,
    /// so, as other Drive tools do, they are found as folders you own that have no parent folder.
    static func computers(token: String) async throws -> [DriveFile] {
        let query = "mimeType = '\(DriveFile.folderMimeType)' and 'me' in owners and trashed = false"
        let listed = try await list(query: query, pageSize: 1000, token: token)
        return listed.filter { $0.parents?.isEmpty ?? true }.compactMap(\.resolved)
    }

    private static func list(query: String, pageSize: Int, token: String) async throws -> [ListedFile] {
        var files: [ListedFile] = []
        var pageToken: String?
        repeat {
            try Task.checkCancellation()
            var parameters = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: listFields),
                URLQueryItem(name: "pageSize", value: String(pageSize)),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let pageToken { parameters.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let request = try authorizedRequest(to: filesURL, query: parameters, token: token)
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw DriveError.invalidResponse }
            guard response.statusCode == 200 else { throw error(for: response.statusCode) }
            let page = try JSONDecoder().decode(ListPage.self, from: data)
            files.append(contentsOf: page.files ?? [])
            pageToken = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
        } while pageToken != nil
        return files
    }

    static func mediaChunk(fileID: String, range: DriveByteRange, token: String) async throws -> MediaChunk {
        guard fileID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
            throw DriveError.invalidResponse
        }
        var request = try authorizedRequest(to: filesURL.appendingPathComponent(fileID), query: [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ], token: token)
        request.setValue(range.header, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let (bytes, response) = try await session.bytes(for: request)
        var consumedResponse = false
        defer { if !consumedResponse { bytes.task.cancel() } }
        guard let response = response as? HTTPURLResponse else { throw DriveError.invalidResponse }
        let contentRange = response.value(forHTTPHeaderField: "Content-Range")
        if response.statusCode == 416, let length = DriveContentRange.lengthAtEnd(
            header: contentRange, requestedOffset: range.start
        ) {
            return MediaChunk(data: Data(), resourceLength: length)
        }
        guard response.statusCode == 206 else { throw error(for: response.statusCode) }
        guard let actual = DriveContentRange(header: contentRange, requested: range) else {
            throw DriveError.invalidResponse
        }

        var data = Data(capacity: actual.byteCount)
        for try await byte in bytes {
            guard data.count < actual.byteCount else { throw DriveError.invalidResponse }
            data.append(byte)
        }
        consumedResponse = true
        guard data.count == actual.byteCount else { throw DriveError.invalidResponse }
        return MediaChunk(data: data, resourceLength: actual.resourceLength)
    }

    private static func authorizedRequest(to url: URL, query: [URLQueryItem], token: String) throws -> URLRequest {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw DriveError.invalidResponse }
        parts.queryItems = query
        guard let url = parts.url else { throw DriveError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func error(for status: Int) -> DriveError {
        switch status {
        case 401: .signInRequired
        case 403: .permissionRequired
        case 404: .fileMissing
        case 429, 500...599: .unavailable
        default: .invalidResponse
        }
    }
}

private final class DriveRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Keep authenticated Drive requests on the original HTTPS origin.
        let url = request.url
        let sameOrigin = url?.scheme == "https" && url?.host == "www.googleapis.com" && (url?.port ?? 443) == 443
        completionHandler(sameOrigin ? request : nil)
    }
}
