import Foundation
import ImageIO

extension ParkingRepository {
    static func validatePhoto(_ data: Data) throws {
        try checkImage(data)
    }

    nonisolated static func checkImage(_ data: Data) throws {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0,
              CGImageSourceGetStatus(image) == .statusComplete else {
            throw RepositoryError.invalidPhoto
        }
    }

    /// Camera originals are several megabytes; keep rack photos small enough to store and back up.
    static func compressedPhoto(_ data: Data) -> Data {
        guard data.count > 1_500_000, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return data }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            return data
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : data
    }

    static func buildingKey(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else { return nil }
        return key
    }
}
