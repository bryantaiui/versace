import AppKit
import Foundation

/// State + actions behind the Grades tab and the pop-out window (one shared instance, so both stay in sync).
/// Everything lives in `grades.json` on this Mac: no network, no account.
final class GradesStore: ObservableObject {
    static let newSlot = "__new"

    struct Toast: Identifiable {
        enum Kind { case saved, info, error }
        enum Undo { case insert(id: String); case update(id: String, before: AssessmentPatch); case restore([Semester]) }
        let id = UUID()
        var message: String
        var kind: Kind = .saved
        var undo: Undo? = nil
        var isError: Bool { kind == .error }
    }

    /// Which add/edit form is showing (rendered inline at the top of the page: sheets are unreliable in a menu bar panel).
    enum Form: Hashable {
        case semester(id: String?)
        case course(semesterId: String, id: String?)
        case component(courseId: String, id: String?)
    }

    @Published var sems: [Semester] = [] { didSet { scheduleSave() } }
    @Published var semId: String?
    @Published var openCourseId: String?
    @Published var form: Form?
    @Published var whatIf = false
    @Published var wi: [String: String] = [:]
    @Published var toast: Toast?
    @Published private(set) var lastSaveError: String?

    /// Opens the resizable window (set by the app shell); nil in tests.
    var onPopOut: (() -> Void)?

    private let repo: GradesRepository?
    private var saveWork: DispatchWorkItem?
    private var suppressSave = false
    private var toastWork: DispatchWorkItem?

    /// `nil` repository = in memory only (tests / previews).
    init(repository: GradesRepository?) { self.repo = repository }

    static func makeDefault() -> GradesStore { GradesStore(repository: .standard()) }
    static func makeEphemeral() -> GradesStore { GradesStore(repository: nil) }

    var semester: Semester? { sems.first { $0.id == semId } }
    var openCourse: Course? { semester?.courses.first { $0.id == openCourseId } }
    var activeWI: [String: String] { whatIf ? wi : [:] }

    // MARK: Load & save

    /// Read grades.json (seeding it from your backup on the very first launch). Cheap: a few KB.
    func start() {
        guard let repo else { return }
        let r = repo.load()
        suppressSave = true; apply(r.semesters); suppressSave = false
        switch r.source {
        case .seeded(let name): showToast(Toast(message: "Loaded your Grade Tracker backup (\(name))", kind: .info))
        case .recoveredFromCorrupt(let backup): showToast(Toast(message: "grades.json couldn't be read. A copy was kept as \(backup).", kind: .error))
        case .file, .empty: break
        }
    }

    func apply(_ data: [Semester]) {
        sems = data
        if !data.contains(where: { $0.id == semId }) { semId = (data.first { $0.isCurrent } ?? data.last)?.id }
        if let o = openCourseId, !(semester?.courses.contains { $0.id == o } ?? false) { openCourseId = nil }
    }

    private func scheduleSave() {
        guard repo != nil, !suppressSave else { return }
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.writeNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)          // coalesce rapid edits
    }

    /// Write immediately (app quit, tests).
    func flush() {
        guard saveWork != nil else { return }
        saveWork?.cancel(); saveWork = nil
        writeNow()
    }

    private func writeNow() {
        saveWork = nil
        guard let repo else { return }
        do { try repo.save(sems); lastSaveError = nil }
        catch { lastSaveError = error.localizedDescription; showToast(Toast(message: "Couldn't save: \(error.localizedDescription)", kind: .error)) }
    }

    // MARK: Lookups

    private func newID() -> String { UUID().uuidString.lowercased() }

    func findComp(_ compId: String) -> (course: Course, comp: GradeComponent)? {
        for s in sems { for c in s.courses { for p in c.components where p.id == compId { return (c, p) } } }
        return nil
    }
    func findCourse(_ id: String) -> Course? { sems.lazy.flatMap(\.courses).first { $0.id == id } }

    private func edit(_ body: (inout [Semester]) -> Void) { var all = sems; body(&all); sems = all }
    private func patchComps(_ fn: (inout GradeComponent) -> Void) {
        edit { all in
            for si in all.indices { for ci in all[si].courses.indices { for pi in all[si].courses[ci].components.indices { fn(&all[si].courses[ci].components[pi]) } } }
        }
    }
    private func nextOrder(_ values: [Int?]) -> Int { (values.compactMap { $0 }.max() ?? -1) + 1 }

    // MARK: Toasts & undo

    func showToast(_ t: Toast) {
        toast = t
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in if self?.toast?.id == t.id { self?.toast = nil } }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (t.isError ? 8 : 6), execute: w)
    }

    /// Run a destructive change with a one-tap Undo (restores the whole data set as it was).
    private func destructive(_ message: String, _ body: (inout [Semester]) -> Void) {
        let before = sems
        edit(body)
        apply(sems)
        showToast(Toast(message: message, kind: .info, undo: .restore(before)))
    }

    func undo() {
        guard let u = toast?.undo else { return }
        toast = nil
        switch u {
        case .insert(let id): patchComps { $0.assessments.removeAll { $0.id == id } }
        case .update(let id, let before): setLocal(id, before)
        case .restore(let snapshot): sems = snapshot; apply(snapshot)
        }
    }

    // MARK: Semesters

    @discardableResult
    func addSemester(name: String, makeCurrent: Bool) -> String? {
        if let e = GradesValidation.name(name, what: "semester") { return e }
        let id = newID()
        edit { all in
            if makeCurrent || all.isEmpty { for i in all.indices { all[i].isCurrent = false } }
            var s = Semester(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            s.isCurrent = makeCurrent || all.isEmpty
            s.sortOrder = nextOrder(all.map(\.sortOrder))
            all.append(s)
        }
        semId = id; openCourseId = nil
        return nil
    }

    @discardableResult
    func updateSemester(id: String, name: String, isCurrent: Bool) -> String? {
        if let e = GradesValidation.name(name, what: "semester") { return e }
        edit { all in
            if isCurrent { for i in all.indices { all[i].isCurrent = false } }
            if let i = all.firstIndex(where: { $0.id == id }) {
                all[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if isCurrent || !all[i].isCurrent { all[i].isCurrent = isCurrent }
            }
        }
        return nil
    }

    func deleteSemester(id: String) {
        guard let s = sems.first(where: { $0.id == id }) else { return }
        destructive("Deleted semester \(s.name)") { $0.removeAll { $0.id == id } }
    }

    // MARK: Courses

    @discardableResult
    func addCourse(semesterId: String, name: String, shortName: String, sks: Int?, note: String = "") -> String? {
        if let e = GradesValidation.name(name, what: "course") ?? GradesValidation.sks(sks) { return e }
        let id = newID()
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), sn = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        edit { all in
            guard let si = all.firstIndex(where: { $0.id == semesterId }) else { return }
            var c = Course(id: id, name: n, shortName: sn.isEmpty ? n : sn, sks: sks ?? 0, note: note)
            c.semesterId = semesterId
            c.sortOrder = nextOrder(all[si].courses.map(\.sortOrder))
            all[si].courses.append(c)
        }
        return nil
    }

    @discardableResult
    func updateCourse(id: String, name: String, shortName: String, sks: Int?, note: String) -> String? {
        if let e = GradesValidation.name(name, what: "course") ?? GradesValidation.sks(sks) { return e }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), sn = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        edit { all in
            for si in all.indices { if let ci = all[si].courses.firstIndex(where: { $0.id == id }) {
                all[si].courses[ci].name = n; all[si].courses[ci].shortName = sn.isEmpty ? n : sn
                all[si].courses[ci].sks = sks ?? 0; all[si].courses[ci].note = note
            } }
        }
        return nil
    }

    func deleteCourse(id: String) {
        guard let c = findCourse(id) else { return }
        if openCourseId == id { openCourseId = nil }
        destructive("Deleted course \(c.shortName)") { all in for si in all.indices { all[si].courses.removeAll { $0.id == id } } }
    }

    // MARK: Components

    /// `weightPercent` is what you type (30 = 30%); it is stored as a fraction (0.30) like the web app did.
    @discardableResult
    func addComponent(courseId: String, name: String, weightPercent: Double?, method: String, bestN: Int?, capAt100: Bool, assessmentCount: Int) -> String? {
        let count = max(1, min(60, assessmentCount))
        if let e = GradesValidation.name(name, what: "component") ?? GradesValidation.weightPercent(weightPercent)
            ?? GradesValidation.bestN(method: method, bestN: bestN, count: count) { return e }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let compId = newID()
        edit { all in
            for si in all.indices { if let ci = all[si].courses.firstIndex(where: { $0.id == courseId }) {
                var p = GradeComponent(id: compId, name: n, weight: (weightPercent! / 100 * 1e6).rounded() / 1e6, method: method,
                                       bestN: method == "best_n" ? bestN : nil, capAt100: capAt100)
                p.courseId = courseId
                p.sortOrder = nextOrder(all[si].courses[ci].components.map(\.sortOrder))
                p.assessments = (1...count).map { i in
                    Assessment(id: newID(), label: count == 1 ? n : "\(n) \(i)", score: nil, maxScore: 100, status: "pending", note: "", seq: i, componentId: compId)
                }
                all[si].courses[ci].components.append(p)
            } }
        }
        return nil
    }

    @discardableResult
    func updateComponent(id: String, name: String, weightPercent: Double?, method: String, bestN: Int?, capAt100: Bool) -> String? {
        let count = findComp(id)?.comp.assessments.count
        if let e = GradesValidation.name(name, what: "component") ?? GradesValidation.weightPercent(weightPercent)
            ?? GradesValidation.bestN(method: method, bestN: bestN, count: count) { return e }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        patchComps { p in
            guard p.id == id else { return }
            p.name = n; p.weight = (weightPercent! / 100 * 1e6).rounded() / 1e6
            p.method = method; p.bestN = method == "best_n" ? bestN : nil; p.capAt100 = capAt100
        }
        return nil
    }

    func deleteComponent(id: String) {
        guard let f = findComp(id) else { return }
        destructive("Deleted component \(f.comp.name)") { all in
            for si in all.indices { for ci in all[si].courses.indices { all[si].courses[ci].components.removeAll { $0.id == id } } }
        }
    }

    func setCap(_ compId: String, _ value: Bool) { patchComps { if $0.id == compId { $0.capAt100 = value } } }

    // MARK: Assessments

    func setLocal(_ id: String, _ patch: AssessmentPatch) {
        patchComps { p in
            if let i = p.assessments.firstIndex(where: { $0.id == id }) {
                p.assessments[i].score = patch.score; p.assessments[i].maxScore = patch.maxScore
                p.assessments[i].status = patch.status; p.assessments[i].note = patch.note
                p.assessments[i].updatedAt = AssessmentPatch.isoNow()
            }
        }
    }

    @discardableResult
    func saveAssessment(_ id: String, _ patch: AssessmentPatch) -> Bool {
        guard sems.lazy.flatMap(\.courses).flatMap(\.components).flatMap(\.assessments).contains(where: { $0.id == id }) else { return false }
        setLocal(id, patch)
        return true
    }

    func renameAssessment(id: String, label: String) -> String? {
        if let e = GradesValidation.name(label, what: "assessment") { return e }
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        patchComps { p in if let i = p.assessments.firstIndex(where: { $0.id == id }) { p.assessments[i].label = l } }
        return nil
    }

    func deleteAssessment(id: String) {
        var label = "assessment"
        for s in sems { for c in s.courses { for p in c.components { if let a = p.assessments.first(where: { $0.id == id }) { label = a.label } } } }
        destructive("Deleted \(label)") { all in
            for si in all.indices { for ci in all[si].courses.indices { for pi in all[si].courses[ci].components.indices {
                all[si].courses[ci].components[pi].assessments.removeAll { $0.id == id }
            } } }
        }
    }

    @discardableResult
    func insertAssessment(_ comp: GradeComponent, label: String? = nil, score: Double?, max: Double?, status: String, note: String) -> Assessment {
        let seq = (comp.assessments.map { $0.seq ?? 0 }.max() ?? 0) + 1
        let row = Assessment(id: newID(), label: label ?? GradeFormat.nextLabel(comp), score: score, maxScore: max, status: status,
                             note: note, seq: seq, componentId: comp.id)
        patchComps { if $0.id == comp.id { $0.assessments.append(row) } }
        return row
    }

    func addSlot(_ compId: String) {
        guard let (_, comp) = findComp(compId) else { return }
        insertAssessment(comp, score: nil, max: comp.assessments.last?.maxScore ?? 100, status: "pending", note: "")
    }

    func removeSlot(_ compId: String) {
        guard let (_, comp) = findComp(compId), let victim = comp.assessments.last(where: { $0.status == "pending" && $0.score == nil }) else { return }
        patchComps { if $0.id == compId { $0.assessments.removeAll { $0.id == victim.id } } }
    }

    /// Quick add: fill an open slot (or create a new one) with a score. Returns true on success.
    @discardableResult
    func quickAdd(compId: String, itemId: String, score: Double, max: Double) -> Bool {
        guard let (course, comp) = findComp(compId) else { return false }
        if itemId == Self.newSlot {
            let row = insertAssessment(comp, score: score, max: max, status: "graded", note: "")
            showToast(Toast(message: "\(course.shortName) · \(row.label) = \(GradeFormat.num(score))/\(GradeFormat.num(max))", undo: .insert(id: row.id)))
            return true
        }
        guard let prev = comp.assessments.first(where: { $0.id == itemId }) else { return false }
        let before = AssessmentPatch(prev)
        guard saveAssessment(itemId, AssessmentPatch(score: score, maxScore: max, status: "graded", note: "")) else { return false }
        showToast(Toast(message: "\(course.shortName) · \(prev.label) = \(GradeFormat.num(score))/\(GradeFormat.num(max))", undo: .update(id: itemId, before: before)))
        return true
    }

    // MARK: What-if (never saved)

    func setWI(_ id: String, _ v: String) { if v.isEmpty { wi[id] = nil } else { wi[id] = v } }
    func resetWI() { wi = [:] }

    // MARK: Backup: export & import (same JSON shape the web app's backup used)

    func backupData() throws -> Data { try GradesRepository.encode(sems) }

    static func backupFileName(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return "grades-backup-\(f.string(from: date)).json"
    }

    /// Parse a backup file. Nothing is changed here.
    static func parseBackup(_ data: Data) -> Result<[Semester], ImportProblem> {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return .failure(.init("That file isn't valid JSON.")) }
        guard any is [Any] else { return .failure(.init("That doesn't look like a Grade Tracker backup (expected a list of semesters).")) }
        let sems: [Semester]
        do { sems = try GradesRepository.decode(data) } catch { return .failure(.init("That backup couldn't be read: its structure doesn't match the Grade Tracker format.")) }
        if let p = GradesValidation.structuralProblem(in: sems) { return .failure(.init("That backup has \(p).")) }
        return .success(sems)
    }

    struct ImportProblem: Error, Equatable { let message: String; init(_ m: String) { message = m } }

    /// Replace everything with imported data, with Undo.
    func replaceAll(with data: [Semester], message: String) {
        let before = sems
        sems = data
        apply(data)
        openCourseId = nil; wi = [:]
        showToast(Toast(message: message, kind: .info, undo: .restore(before)))
    }

    func exportBackup() {
        guard let data = try? backupData() else { showToast(Toast(message: "Couldn't create the backup.", kind: .error)); return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.backupFileName()
        panel.allowedContentTypes = [.json]
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic); self?.showToast(Toast(message: "Backup saved to \(url.lastPathComponent)", kind: .info)) }
            catch { self?.showToast(Toast(message: "Couldn't save the backup: \(error.localizedDescription)", kind: .error)) }
        }
    }

    func importBackup() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Grade Tracker backup (.json)"
        panel.begin { [weak self] r in
            guard let self, r == .OK, let url = panel.url else { return }
            guard let data = try? Data(contentsOf: url) else { self.showToast(Toast(message: "Couldn't read that file.", kind: .error)); return }
            switch Self.parseBackup(data) {
            case .failure(let p): self.showToast(Toast(message: p.message, kind: .error))
            case .success(let sems):
                let courses = sems.reduce(0) { $0 + $1.courses.count }
                let a = NSAlert()
                a.messageText = "Replace your grades with this backup?"
                a.informativeText = "\(url.lastPathComponent) contains \(sems.count) semester(s) and \(courses) course(s). Your current data will be replaced (you can undo this right after)."
                a.addButton(withTitle: "Replace")
                a.addButton(withTitle: "Cancel")
                if a.runModal() == .alertFirstButtonReturn {
                    self.replaceAll(with: sems, message: "Imported \(sems.count) semester(s) from \(url.lastPathComponent)")
                }
            }
        }
    }
}

// MARK: - Fields written when saving an assessment

struct AssessmentPatch: Equatable {
    var score: Double?
    var maxScore: Double?
    var status: String
    var note: String

    init(score: Double?, maxScore: Double?, status: String, note: String) {
        self.score = score; self.maxScore = maxScore; self.status = status; self.note = note
    }
    init(_ a: Assessment) { self.init(score: a.score, maxScore: a.maxScore, status: a.status, note: a.note) }

    static func isoNow() -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }
}
