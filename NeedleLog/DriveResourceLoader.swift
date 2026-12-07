import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class DriveResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    fileprivate static let chunkLength: Int64 = 512 * 1024

    private let source: DriveSource
    private let connection: GoogleDriveConnection
    private let contentType: String
    private let bufferedStart: GoogleDriveAPI.MediaChunk?
    private var resourceLength: Int64?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false
    private(set) var failure: DriveError?

    init(source: DriveSource, fileName: String, connection: GoogleDriveConnection,
         bufferedStart: GoogleDriveAPI.MediaChunk? = nil) {
        self.source = source
        self.connection = connection
        self.bufferedStart = bufferedStart
        resourceLength = bufferedStart?.resourceLength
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
            while let range = DriveByteRange(offset: offset, before: min(end, resourceLength ?? end), maxLength: Self.chunkLength) {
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
        try Task.checkCancellation()
        if let data = bufferedStart?.data, range.start < Int64(data.count) {
            let end = min(range.end + 1, Int64(data.count))
            return data.subdata(in: Int(range.start)..<Int(end))
        }

        let chunk = try await Self.fetch(range, for: source, using: connection)
        if let resourceLength, resourceLength != chunk.resourceLength { throw DriveError.invalidResponse }
        resourceLength = chunk.resourceLength
        return chunk.data
    }

    fileprivate static func fetch(_ range: DriveByteRange, for source: DriveSource,
                                  using connection: GoogleDriveConnection) async throws -> GoogleDriveAPI.MediaChunk {
        let token = try await connection.accessToken(for: source.accountID)
        let chunk = try await GoogleDriveAPI.mediaChunk(fileID: source.fileID, range: range, token: token)
        try Task.checkCancellation()
        return chunk
    }

    private func describeResource(to request: AVAssetResourceLoadingRequest) {
        guard let info = request.contentInformationRequest, let resourceLength else { return }
        info.contentType = contentType
        info.contentLength = resourceLength
        info.isByteRangeAccessSupported = true
    }
}

@MainActor
final class DrivePreloader {
    private struct Window: Equatable {
        let sources: [DriveSource]
        let current: DriveSource?
        let canFetch: Bool
    }

    private let connection: GoogleDriveConnection
    private var window = Window(sources: [], current: nil, canFetch: false)
    private var starts: [DriveSource: GoogleDriveAPI.MediaChunk] = [:]
    private var task: Task<Void, Never>?

    init(connection: GoogleDriveConnection) {
        self.connection = connection
    }

    deinit { task?.cancel() }

    func bufferedStart(for source: DriveSource) -> GoogleDriveAPI.MediaChunk? {
        starts[source]
    }

    func discard(_ source: DriveSource) {
        starts.removeValue(forKey: source)
    }

    func clear() {
        update(sources: [], keeping: nil, canFetch: false)
    }

    func update(sources: [DriveSource], keeping current: DriveSource?, canFetch: Bool) {
        let next = Window(sources: sources, current: current, canFetch: canFetch)
        guard next != window else { return }
        window = next
        task?.cancel()
        task = nil

        let nearby = Set(sources)
        starts = starts.filter { nearby.contains($0.key) || $0.key == current }
        let pending = sources.filter { starts[$0] == nil }
        guard canFetch, !pending.isEmpty,
              let range = DriveByteRange(offset: 0, before: DriveResourceLoader.chunkLength,
                                         maxLength: DriveResourceLoader.chunkLength) else { return }

        task = Task(priority: .utility) { [weak self, connection] in
            for source in pending {
                guard !Task.isCancelled else { return }
                if let chunk = try? await DriveResourceLoader.fetch(range, for: source, using: connection),
                   !chunk.data.isEmpty {
                    self?.starts[source] = chunk
                }
            }
        }
    }
}
