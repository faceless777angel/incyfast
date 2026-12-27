import Foundation

enum Vault {
    static func file() throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder.appendingPathComponent("Profiles.v1")
    }
    static func read() async throws -> ProfileList {
        let url = try file()
        if !FileManager.default.fileExists(atPath: url.path) {return ProfileList()}
        return try JSONDecoder().decode(ProfileList.self, from: Data(contentsOf: url))
    }
    static func write(_ profiles: ProfileList) async throws {
        let url = try file()
        if profiles.nodes.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {try FileManager.default.removeItem(at: url)}
            return
        }
        try JSONEncoder().encode(profiles).write(to: url, options: [.atomic,.completeFileProtection])
    }
}
