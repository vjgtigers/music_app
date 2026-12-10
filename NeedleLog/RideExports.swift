import SwiftUI
import UniformTypeIdentifiers

/// A ride's route as a .gpx file to share with mapping and ride apps. The file is written only when it's shared.
struct RideGPXFile: Transferable {
    let ride: MotorcycleRide

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gpx) { file in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm"
            let name = "Ride " + formatter.string(from: file.ride.startedAt)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(file.ride.id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name).appendingPathExtension("gpx")
            try file.ride.gpx(named: file.ride.name ?? name).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Every ride's date, name, distance, times and speeds as a .csv file for a spreadsheet, written when shared.
struct RideSummaryCSVFile: Transferable {
    let rides: [MotorcycleRide]
    let unit: DistanceUnit

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Needle Log rides.csv")
            try MotorcycleRide.summaryCSV(file.rides, in: file.unit).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

private extension UTType {
    /// GPX has no type built into iOS, so it's described by its file extension.
    static let gpx = UTType(filenameExtension: "gpx", conformingTo: .xml) ?? .xml
}
