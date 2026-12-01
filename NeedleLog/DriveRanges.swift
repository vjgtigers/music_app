import Foundation

struct DriveByteRange: Equatable {
    let start: Int64
    let end: Int64

    init?(offset: Int64, before limit: Int64, maxLength: Int64) {
        guard offset >= 0, offset < limit, maxLength > 0 else { return nil }
        start = offset
        end = offset + min(limit - offset, maxLength) - 1
    }

    var header: String { "bytes=\(start)-\(end)" }
}

struct DriveContentRange: Equatable {
    let end: Int64
    let resourceLength: Int64
    let byteCount: Int

    init?(header: String?, requested: DriveByteRange) {
        guard let parts = Self.parts(from: header), let length = Int64(parts[1]), length > 0 else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
              let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start == requested.start, end >= start, end <= requested.end, end < length,
              let byteCount = Int(exactly: end - start + 1) else { return nil }

        self.end = end
        self.resourceLength = length
        self.byteCount = byteCount
    }

    static func lengthAtEnd(header: String?, requestedOffset: Int64) -> Int64? {
        guard let parts = parts(from: header), parts[0] == "*",
              let length = Int64(parts[1]), length >= 0, requestedOffset >= length else { return nil }
        return length
    }

    private static func parts(from header: String?) -> [Substring]? {
        guard let header, header.hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 ? parts : nil
    }
}
