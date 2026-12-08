import Foundation

struct DriveFile: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    let capabilities: Capabilities?

    struct Capabilities: Decodable, Hashable {
        let canDownload: Bool?
    }

    var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }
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
        let files: [DriveFile]?
        let nextPageToken: String?
    }

    struct MediaChunk {
        let data: Data
        let resourceLength: Int64
    }

    static func contents(of folderID: String, token: String) async throws -> [DriveFile] {
        let parent = folderID.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        var files: [DriveFile] = []
        var pageToken: String?
        repeat {
            try Task.checkCancellation()
            var query = [
                URLQueryItem(name: "q", value: "'\(parent)' in parents and trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,capabilities(canDownload))"),
                URLQueryItem(name: "pageSize", value: "200"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let request = try authorizedRequest(to: filesURL, query: query, token: token)
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw DriveError.invalidResponse }
            guard response.statusCode == 200 else { throw error(for: response.statusCode) }
            let page = try JSONDecoder().decode(ListPage.self, from: data)
            files.append(contentsOf: (page.files ?? []).filter { $0.isFolder || $0.isPlayableMedia })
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
