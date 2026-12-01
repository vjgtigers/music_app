import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class DriveResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let source: DriveSource
    private let connection: GoogleDriveConnection
    private let contentType: String
    private var resourceLength: Int64?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false
    private(set) var failure: DriveError?

    init(source: DriveSource, fileName: String, connection: GoogleDriveConnection) {
        self.source = source
        self.connection = connection
        let fromMIME = UTType(mimeType: source.mimeType, conformingTo: .audio)
        let fromExtension = UTType(filenameExtension: (fileName as NSString).pathExtension, conformingTo: .audio)
        contentType = (fromExtension ?? fromMIME ?? .audio).identifier
    }

    func makeAsset(fileName: String) -> AVURLAsset {
        var url = URLComponents()
        url.scheme = "needle-drive"
        url.host = "track"
        url.path = "/\(fileName)"
        let asset = AVURLAsset(url: url.url ?? URL(string: "needle-drive://track/audio")!)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }

    func invalidate() {
        invalidated = true
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    nonisolated func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        // The asset is configured to deliver these callbacks on the main queue.
        MainActor.assumeIsolated { beginLoading(request) }
    }

    nonisolated func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest
    ) {
        MainActor.assumeIsolated { tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel() }
    }

    private func beginLoading(_ request: AVAssetResourceLoadingRequest) -> Bool {
        guard !invalidated else { return false }
        let id = ObjectIdentifier(request)
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { tasks.removeValue(forKey: id) }

            do {
                try await fulfill(request)
                try Task.checkCancellation()
                request.finishLoading()
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? DriveError) ?? .unavailable
                failure = reason
                request.finishLoading(with: reason)
            }
        }
        return true
    }

    private func fulfill(_ request: AVAssetResourceLoadingRequest) async throws {
        if let dataRequest = request.dataRequest {
            let (requestedEnd, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            let end = overflow || dataRequest.requestsAllDataToEndOfResource ? Int64.max : requestedEnd
            var offset = max(dataRequest.requestedOffset, dataRequest.currentOffset)

            // Bound each transfer so AVPlayer can decode audio before the whole track arrives.
            while let range = DriveByteRange(offset: offset, before: min(end, resourceLength ?? end), maxLength: 512 * 1024) {
                let contents = try await load(range)
                describeResource(to: request)
                guard !contents.isEmpty else { break }
                dataRequest.respond(with: contents)
                offset += Int64(contents.count)
            }
        }
        if request.contentInformationRequest != nil, resourceLength == nil,
           let probe = DriveByteRange(offset: 0, before: 1, maxLength: 1) {
            _ = try await load(probe)
        }
        describeResource(to: request)
    }

    private func load(_ range: DriveByteRange) async throws -> Data {
        let token = try await connection.accessToken(for: source.accountID)
        let chunk = try await GoogleDriveAPI.mediaChunk(fileID: source.fileID, range: range, token: token)
        try Task.checkCancellation()
        if let resourceLength, resourceLength != chunk.resourceLength { throw DriveError.invalidResponse }
        resourceLength = chunk.resourceLength
        return chunk.data
    }

    private func describeResource(to request: AVAssetResourceLoadingRequest) {
        guard let info = request.contentInformationRequest, let resourceLength else { return }
        info.contentType = contentType
        info.contentLength = resourceLength
        info.isByteRangeAccessSupported = true
    }
}
