import Foundation

/// Where the Grade Tracker's data lives: one JSON file on this Mac. No network, no accounts.
struct GradesRepository {
    enum Source: Equatable {
        case file                                   // loaded the existing grades.json
        case seeded(String)                         // first launch: copied from this backup file
        case empty                                  // nothing yet
        case recoveredFromCorrupt(backup: String)   // grades.json was unreadable; a copy was kept under this name
    }

    var fileURL: URL
    var seedURL: URL?

    /// Optional first-launch seed file via `VERSACE_GRADES_SEED`; otherwise starts empty so each user enters their own data.
    static var seedURLFromEnv: URL? {
        guard let raw = ProcessInfo.processInfo.environment["VERSACE_GRADES_SEED"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
    }

    static func standard() -> GradesRepository {
        GradesRepository(fileURL: Paths.dir.appendingPathComponent("grades.json"), seedURL: seedURLFromEnv)
    }

    static func decode(_ data: Data) throws -> [Semester] { try GradeJSON.decoder().decode([Semester].self, from: data) }
    static func encode(_ sems: [Semester]) throws -> Data { try GradeJSON.encoder(pretty: true).encode(sems) }

    /// Existing file → use it. No file → seed from the backup if it's there (and valid), saving it as the new grades.json.
    /// Unreadable file → keep a copy beside it and start empty (the copy is never overwritten).
    func load() -> (semesters: [Semester], source: Source) {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            if let data = try? Data(contentsOf: fileURL), let sems = try? Self.decode(data) { return (sems, .file) }
            let name = "grades.corrupt-\(Int(Date().timeIntervalSince1970)).json"
            try? fm.copyItem(at: fileURL, to: fileURL.deletingLastPathComponent().appendingPathComponent(name))
            return ([], .recoveredFromCorrupt(backup: name))
        }
        if let seed = seedURL, let data = try? Data(contentsOf: seed), let sems = try? Self.decode(data) {
            try? save(sems)
            return (sems, .seeded(seed.lastPathComponent))
        }
        return ([], .empty)
    }

    /// Atomic (write-then-rename) so a crash mid-save can never leave a half-written file; owner-only permissions.
    func save(_ sems: [Semester]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encode(sems).write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

// MARK: - Validation (pure)

enum GradesValidation {
    static func name(_ s: String, what: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "Give the \(what) a name." }
        if t.count > 80 { return "Keep the \(what) name under 80 characters." }
        return nil
    }
    static func sks(_ v: Int?) -> String? {
        guard let v else { return "Enter the number of SKS (credits)." }
        return (0...30).contains(v) ? nil : "SKS should be between 0 and 30."
    }
    static func weightPercent(_ v: Double?) -> String? {
        guard let v, v.isFinite else { return "Enter the weight as a percentage, for example 30." }
        return (0...100).contains(v) ? nil : "Weight must be between 0 and 100%."
    }
    static func bestN(method: String, bestN: Int?, count: Int?) -> String? {
        guard method == "best_n" else { return nil }
        guard let n = bestN, n >= 1 else { return "Enter how many scores count (at least 1)." }
        if let c = count, c > 0, n > c { return "Best \(n) of \(c) doesn't make sense: only \(c) assessments." }
        return nil
    }
    /// Sum of component weights in percent.
    static func weightTotalPercent(_ course: Course) -> Double { course.components.reduce(0) { $0 + $1.weight } * 100 }
    /// A warning (not an error) when a course's weights don't add up to 100%.
    static func weightWarning(_ course: Course) -> String? {
        guard !course.components.isEmpty else { return nil }
        let t = weightTotalPercent(course)
        return abs(t - 100) < 0.05 ? nil : "Component weights add up to \(GradeFormat.num(t))%, not 100%."
    }
    /// Problems that would break lookups (duplicate IDs) in imported data.
    static func structuralProblem(in sems: [Semester]) -> String? {
        func dup(_ ids: [String]) -> Bool { Set(ids).count != ids.count || ids.contains("") }
        if dup(sems.map(\.id)) { return "duplicate or empty semester IDs" }
        let courses = sems.flatMap(\.courses), comps = courses.flatMap(\.components), items = comps.flatMap(\.assessments)
        if dup(courses.map(\.id)) { return "duplicate or empty course IDs" }
        if dup(comps.map(\.id)) { return "duplicate or empty component IDs" }
        if dup(items.map(\.id)) { return "duplicate or empty assessment IDs" }
        return nil
    }
}
