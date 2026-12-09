import AVFoundation
import Combine
import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct TrackArtworkKey: Equatable, Sendable {
    let filename: String

    init(track: Track) {
        if let drive = track.driveSource {
            self.init(driveAccountID: drive.accountID, fileID: drive.fileID)
        } else {
            self.init(filename: "local-\(track.id.uuidString)")
        }
    }

    init(driveAccountID: String, fileID: String) {
        let identity = "\(driveAccountID.utf8.count):\(driveAccountID)\(fileID)"
        let digest = SHA256.hash(data: Data(identity.utf8))
        self.init(filename: "drive-" + digest.map { String(format: "%02x", $0) }.joined())
    }

    private init(filename: String) {
        self.filename = filename
    }
}

@MainActor
final class TrackArtworkStore: ObservableObject {
    let updates = PassthroughSubject<TrackArtworkKey, Never>()

    private let files = TrackArtworkFiles()
    private let images = NSCache<NSString, UIImage>()

    init() {
        images.countLimit = 128
        images.totalCostLimit = 16 * 1024 * 1024
    }

    func cachedImage(for key: TrackArtworkKey) -> UIImage? {
        images.object(forKey: key.filename as NSString)
    }

    func image(for key: TrackArtworkKey) async -> UIImage? {
        if let cached = cachedImage(for: key) { return cached }
        let data = await files.read(key)
        if let cached = cachedImage(for: key) { return cached }
        guard !Task.isCancelled, let data else { return nil }
        return remember(data, for: key)
    }

    /// Deletes every saved thumbnail. They are saved again the next time a song plays.
    func removeAll() async {
        images.removeAllObjects()
        await files.removeAll()
    }

    func captureIfNeeded(for key: TrackArtworkKey, from asset: AVAsset) async {
        guard cachedImage(for: key) == nil, !Task.isCancelled else { return }
        if let existing = await files.read(key), existing.isEmpty || remember(existing, for: key) != nil {
            return
        }

        do {
            try Task.checkCancellation()
            let thumbnail = try await thumbnailData(from: asset)
            try Task.checkCancellation()
            // An empty entry records a successful lookup for a song without artwork.
            try await files.write(thumbnail ?? Data(), for: key)
            if let thumbnail, remember(thumbnail, for: key) != nil {
                updates.send(key)
            }
        } catch {
            // Artwork is optional. A failed or cancelled lookup can retry on the next play.
        }
    }

    private func remember(_ data: Data, for key: TrackArtworkKey) -> UIImage? {
        guard !data.isEmpty, let image = UIImage(data: data) else { return nil }
        let cost = Int(image.size.width * image.size.height) * 4
        images.setObject(image, forKey: key.filename as NSString, cost: cost)
        return image
    }

    private func thumbnailData(from asset: AVAsset) async throws -> Data? {
        let metadata = try await asset.load(.commonMetadata)
        let artwork = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork)
        for item in artwork {
            try Task.checkCancellation()
            if let original = try await item.load(.dataValue), let thumbnail = await files.prepareEmbedded(original) {
                return thumbnail
            }
        }

        try Task.checkCancellation()
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: TrackArtworkFiles.maxDimension, height: TrackArtworkFiles.maxDimension)
        let frame = try await generator.image(at: .zero).image
        return await files.encode(frame)
    }
}

private actor TrackArtworkFiles {
    static let maxDimension = 256
    private static let maxBytes = 40 * 1024

    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("NeedleLog", isDirectory: true)
        .appendingPathComponent("Artwork", isDirectory: true)

    func read(_ key: TrackArtworkKey) -> Data? {
        guard let directory else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(key.filename).appendingPathExtension("jpg"))
    }

    func removeAll() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    func write(_ data: Data, for key: TrackArtworkKey) throws {
        try Task.checkCancellation()
        guard var directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try data.write(to: directory.appendingPathComponent(key.filename).appendingPathExtension("jpg"), options: .atomic)
    }

    func prepareEmbedded(_ data: Data) -> Data? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxDimension
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(thumbnail)
    }

    func encode(_ image: CGImage) -> Data? {
        for quality in [0.8, 0.6, 0.4, 0.25] {
            guard !Task.isCancelled else { return nil }
            let data = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            CGImageDestinationAddImage(encoder, image, options)
            if CGImageDestinationFinalize(encoder), data.length <= Self.maxBytes {
                return data as Data
            }
        }
        return nil
    }
}
