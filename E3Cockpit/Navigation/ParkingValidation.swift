import Foundation
import ImageIO

extension ParkingRepository {
    static func validatePhoto(_ data: Data) throws {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0,
              CGImageSourceGetStatus(image) == .statusComplete else {
            throw RepositoryError.invalidPhoto
        }
    }

    static func buildingKey(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else { return nil }
        return key
    }
}
