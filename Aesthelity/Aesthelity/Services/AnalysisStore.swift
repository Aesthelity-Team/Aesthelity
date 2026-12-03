import Foundation

/// Keeps the latest analysis of each routine on this phone, one file per routine.
/// Like the profile and routines, analyses go to the account only when the person chooses
/// Save to account (see `AccountBackup.saveAll`). Each `RoutineStore` owns one (`analyses`)
/// and removes a routine's analysis when the routine goes.
struct AnalysisStore {
    /// Next to the routines file, so each routine store cleans up only its own analyses.
    static func directory(nextTo routinesFile: URL) -> URL {
        routinesFile.deletingLastPathComponent().appendingPathComponent("Analyses")
    }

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

    /// Removes the analyses of routines that no longer exist, so none are left behind.
    func removeAll(except routineIDs: Set<UUID>) throws {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            if let id, routineIDs.contains(id) { continue }
            try PersonalDataEraser.removeFile(at: file)
        }
    }

    /// Removes every analysis kept on this phone. A missing folder is fine.
    func eraseAll() throws {
        try PersonalDataEraser.removeFile(at: directory)
    }
}
