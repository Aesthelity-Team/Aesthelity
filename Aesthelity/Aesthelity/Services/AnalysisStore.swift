import Foundation

/// Keeps the latest analysis of each routine on this phone, one file per routine.
/// Like the profile and routines, analyses go to the account only when the person chooses
/// Save to account (see `AccountBackup.saveAll`).
struct AnalysisStore {
    static let defaultDirectory = URL.applicationSupportDirectory.appendingPathComponent("Analyses")
    static let shared = AnalysisStore(directory: defaultDirectory)

    let directory: URL

    private func fileURL(for routineID: UUID) -> URL {
        directory.appendingPathComponent("\(routineID.uuidString).json")
    }

    func save(_ analysis: SavedPersonalAnalysis) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(analysis)
        try data.write(to: fileURL(for: analysis.routineID), options: [.atomic, .completeFileProtection])
    }

    /// Nil when this routine hasn't been analyzed on this phone (or the file can't be read).
    func load(routineID: UUID) -> SavedPersonalAnalysis? {
        guard let data = try? Data(contentsOf: fileURL(for: routineID)) else { return nil }
        return try? JSONDecoder().decode(SavedPersonalAnalysis.self, from: data)
    }

    /// Every analysis kept on this phone.
    func all() -> [SavedPersonalAnalysis] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(SavedPersonalAnalysis.self, from: Data(contentsOf: $0)) }
    }

    /// Removes every analysis kept on this phone. A missing folder is fine.
    func eraseAll() throws {
        try PersonalDataEraser.removeFile(at: directory)
    }
}
