import Foundation

/// The offline Grade Tracker: local JSON storage, first-launch seeding, CRUD for every level, undo, import/export.
extension SelfTest {
    static let gradesLocalTests: [(String, () -> Void)] = [
        ("testGradesRepositorySeedLoadSave", testGradesRepository),
        ("testGradesStoreSeedsPersistsAndDebounces", testGradesStoreSeedAndPersist),
        ("testGradesCRUDSemestersCoursesComponents", testGradesCRUD),
        ("testGradesAssessmentsQuickAddAndUndo", testGradesAssessments),
        ("testGradesMathThroughTheStore", testGradesMathThroughStore),
        ("testGradesImportExportAndValidation", testGradesImportExport),
    ]

    private static func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("versace-grades-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func makeSampleSeed(in dir: URL) -> URL {
        let sample = [
            Semester(id: "sem-1", name: "Semester 1", isCurrent: true, courses: [
                Course(id: "c-1", name: "Intro CS", shortName: "CS1", sks: 3, components: [
                    GradeComponent(id: "comp-1", name: "Quiz", weight: 0.4, assessments: [
                        Assessment(id: "a-1", label: "Q1", score: 85, maxScore: 100, status: "graded", seq: 1),
                    ]),
                ]),
                Course(id: "c-2", name: "Calculus", shortName: "MATH1", sks: 4),
            ]),
        ]
        let u = dir.appendingPathComponent("sample-seed.json")
        if let data = try? GradesRepository.encode(sample) { try? data.write(to: u) }
        return u
    }

    private static func localStore(seed: URL? = nil) -> (GradesStore, URL, GradesRepository) {
        let dir = tmp()
        let repo = GradesRepository(fileURL: dir.appendingPathComponent("grades.json"), seedURL: seed)
        let s = GradesStore(repository: repo)
        s.start()
        return (s, dir, repo)
    }

    // MARK: Repository

    private static func testGradesRepository() {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("grades.json")

        // Nothing at all → empty, and no file is invented.
        var repo = GradesRepository(fileURL: file, seedURL: dir.appendingPathComponent("missing.json"))
        var r = repo.load()
        check(r.semesters.isEmpty && r.source == .empty && !FileManager.default.fileExists(atPath: file.path), "no file and no seed → empty, nothing written")

        // A seed that isn't a valid backup is ignored.
        let bad = dir.appendingPathComponent("bad.json"); try? Data("{\"not\":\"a list\"}".utf8).write(to: bad)
        repo.seedURL = bad
        r = repo.load()
        check(r.source == .empty && !FileManager.default.fileExists(atPath: file.path), "an invalid seed is ignored")

        // First launch with a seed JSON → seeded once and saved as grades.json with 0600 permissions.
        let fx = makeSampleSeed(in: dir)
        repo.seedURL = fx
        r = repo.load()
        check(r.source == .seeded(fx.lastPathComponent), "first launch seeds from the backup: \(r.source)")
        check(r.semesters.count == 1 && r.semesters[0].courses.count == 2, "seeded data: 1 semester / 2 courses")
        check(FileManager.default.fileExists(atPath: file.path), "…and grades.json now exists")
        let perms = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber)?.intValue
        check(perms == 0o600, "grades.json is private (0600), got \(String(describing: perms))")
        if let data = try? Data(contentsOf: file), let back = try? GradesRepository.decode(data) { check(back == r.semesters, "saved file decodes to the same data") }
        else { check(false, "saved file should decode") }

        // The seed is used ONCE: afterwards grades.json wins even if the seed changes or disappears.
        var edited = r.semesters; edited[0].name = "Edited"
        try? repo.save(edited)
        repo.seedURL = nil
        check(repo.load().semesters[0].name == "Edited" && repo.load().source == .file, "an existing grades.json is never replaced by the seed")
        repo.seedURL = fx
        check(repo.load().semesters[0].name == "Edited", "…even when the seed file is still there")

        // Atomic writes leave no stray temp files.
        try? repo.save([Semester(id: "s", name: "S")])
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("grades") }.sorted()
        check(names == ["grades.json"], "atomic save leaves just grades.json, got \(names)")
        check(repo.load().semesters.map(\.name) == ["S"], "round trip")

        // A corrupt file is preserved, never silently overwritten.
        let junk = Data("this is {not json".utf8)
        try? junk.write(to: file)
        r = repo.load()
        if case .recoveredFromCorrupt(let backup) = r.source {
            check(r.semesters.isEmpty, "corrupt file → starts empty")
            check((try? Data(contentsOf: dir.appendingPathComponent(backup))) == junk, "a byte-for-byte copy of the corrupt file is kept as \(backup)")
            check((try? Data(contentsOf: file)) == junk, "the corrupt file itself is untouched until you change something")
        } else { check(false, "expected recoveredFromCorrupt, got \(r.source)") }

        check(GradesRepository.standard().fileURL.path.hasSuffix("/Application Support/Versace/grades.json"), "standard location is Application Support/Versace/grades.json")
        if ProcessInfo.processInfo.environment["VERSACE_GRADES_SEED"] == nil {
            check(GradesRepository.standard().seedURL == nil, "fresh installs start empty unless VERSACE_GRADES_SEED is set")
        }
    }

    private static func testGradesStoreSeedAndPersist() {
        let tmpSeedDir = tmp(); defer { try? FileManager.default.removeItem(at: tmpSeedDir) }
        let fx = makeSampleSeed(in: tmpSeedDir)
        let (s, dir, repo) = localStore(seed: fx)
        defer { try? FileManager.default.removeItem(at: dir) }
        check(s.sems.count == 1 && s.semester?.courses.count == 2 && s.semId == s.sems[0].id, "first launch shows seeded data, current semester selected")
        check(s.toast?.kind == .info && s.toast?.message.contains("backup") == true, "tells you where the data came from")
        check(FileManager.default.fileExists(atPath: repo.fileURL.path), "grades.json created on first launch")

        // Edits persist: debounced write, and flush() on quit writes immediately.
        let c = s.sems[0].courses[0]
        s.updateCourse(id: c.id, name: "Renamed course", shortName: "RC", sks: 5, note: "")
        let before = (try? Data(contentsOf: repo.fileURL)) ?? Data()
        check(((try? GradesRepository.decode(before))?[0].courses[0].name) != "Renamed course", "the write is debounced, not instant")
        _ = waitUntil(timeout: 2) { ((try? GradesRepository.decode((try? Data(contentsOf: repo.fileURL)) ?? Data()))?[0].courses[0].name) == "Renamed course" }
        check(((try? GradesRepository.decode((try? Data(contentsOf: repo.fileURL)) ?? Data()))?[0].courses[0].name) == "Renamed course", "…and lands on disk shortly after")
        s.updateCourse(id: c.id, name: "Quit-time edit", shortName: "RC", sks: 5, note: "")
        s.flush()
        check(((try? GradesRepository.decode((try? Data(contentsOf: repo.fileURL)) ?? Data()))?[0].courses[0].name) == "Quit-time edit", "flush() (app quit) writes immediately")

        let reopened = GradesStore(repository: repo); reopened.start()
        check(reopened.sems == s.sems, "a new launch sees exactly the same data")
        check(reopened.toast == nil || reopened.toast?.message.contains("backup") != true, "no 'loaded backup' message on later launches")
    }

    // MARK: CRUD

    private static func testGradesCRUD() {
        let (s, dir, repo) = localStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        check(s.sems.isEmpty && s.semester == nil, "starts empty")

        // Semesters
        check(s.addSemester(name: "   ", makeCurrent: true) != nil, "blank semester name rejected")
        check(s.addSemester(name: "2026/2027 Gasal", makeCurrent: false) == nil, "semester added")
        check(s.sems.count == 1 && s.sems[0].isCurrent && s.semId == s.sems[0].id, "the first semester becomes current and selected")
        _ = s.addSemester(name: "2026/2027 Genap", makeCurrent: true)
        check(s.sems.count == 2 && s.sems.filter(\.isCurrent).count == 1 && s.semester?.name == "2026/2027 Genap", "making another current un-currents the first")
        check((s.sems[1].sortOrder ?? -1) > (s.sems[0].sortOrder ?? 0), "semesters keep their order")
        let gasal = s.sems[0].id, genap = s.sems[1].id
        check(s.updateSemester(id: gasal, name: "Gasal 26/27", isCurrent: true) == nil && s.sems[0].isCurrent && !s.sems[1].isCurrent, "edit renames and moves 'current'")
        check(s.updateSemester(id: gasal, name: "", isCurrent: true) != nil, "blank rename rejected")

        // Courses
        s.semId = genap
        check(s.addCourse(semesterId: genap, name: "", shortName: "", sks: 3) != nil, "blank course name rejected")
        check(s.addCourse(semesterId: genap, name: "Kalkulus", shortName: "", sks: nil) != nil, "missing SKS rejected")
        check(s.addCourse(semesterId: genap, name: "Kalkulus", shortName: "", sks: 99) != nil, "absurd SKS rejected")
        check(s.addCourse(semesterId: genap, name: "Kalkulus", shortName: "", sks: 4) == nil, "course added")
        check(s.addCourse(semesterId: genap, name: "Struktur Data", shortName: "SDA", sks: 3, note: "Lab heavy") == nil, "second course")
        let cal = s.sems[1].courses[0], sda = s.sems[1].courses[1]
        check(cal.shortName == "Kalkulus" && cal.sks == 4 && cal.semesterId == genap, "short name defaults to the name; stored with its semester")
        check(sda.shortName == "SDA" && sda.note == "Lab heavy", "explicit short name and note kept")
        check((sda.sortOrder ?? -1) > (cal.sortOrder ?? 0), "courses keep their order")
        check(s.updateCourse(id: cal.id, name: "Kalkulus 1", shortName: "KAL", sks: 3, note: "") == nil
              && s.sems[1].courses[0].name == "Kalkulus 1" && s.sems[1].courses[0].shortName == "KAL" && s.sems[1].courses[0].sks == 3, "course edited")

        // Components
        check(s.addComponent(courseId: cal.id, name: "Quiz", weightPercent: 30, method: "avg", bestN: nil, capAt100: true, assessmentCount: 3) == nil, "component added")
        let quiz = s.sems[1].courses[0].components[0]
        check(quiz.weight == 0.3 && quiz.method == "avg" && quiz.bestN == nil && quiz.courseId == cal.id, "30 typed → 0.3 stored")
        check(quiz.assessments.map(\.label) == ["Quiz 1", "Quiz 2", "Quiz 3"] && quiz.assessments.map { $0.seq ?? 0 } == [1, 2, 3], "N pending assessments created and numbered")
        check(quiz.assessments.allSatisfy { $0.status == "pending" && $0.score == nil && $0.maxScore == 100 && $0.componentId == quiz.id }, "…ready to be graded")
        check(s.addComponent(courseId: cal.id, name: "UTS", weightPercent: 70, method: "avg", bestN: nil, capAt100: true, assessmentCount: 1) == nil, "single-assessment component")
        let uts = s.sems[1].courses[0].components[1]
        check(uts.assessments.map(\.label) == ["UTS"], "a single assessment is named after its component")
        check(GradesValidation.weightWarning(s.sems[1].courses[0]) == nil, "30% + 70% = 100%: no warning")
        check(s.addComponent(courseId: cal.id, name: "Extra", weightPercent: 20, method: "avg", bestN: nil, capAt100: true, assessmentCount: 1) == nil
              && GradesValidation.weightWarning(s.sems[1].courses[0])?.contains("120%") == true, "weights over 100% produce a warning, not an error")
        check(s.addComponent(courseId: cal.id, name: "X", weightPercent: 150, method: "avg", bestN: nil, capAt100: true, assessmentCount: 1) != nil, "weight above 100 rejected")
        check(s.addComponent(courseId: cal.id, name: "X", weightPercent: nil, method: "avg", bestN: nil, capAt100: true, assessmentCount: 1) != nil, "missing weight rejected")
        check(s.addComponent(courseId: cal.id, name: "X", weightPercent: 5, method: "best_n", bestN: nil, capAt100: true, assessmentCount: 4) != nil, "best-N needs N")
        check(s.addComponent(courseId: cal.id, name: "X", weightPercent: 5, method: "best_n", bestN: 9, capAt100: true, assessmentCount: 4) != nil, "best 9 of 4 rejected")
        check(s.addComponent(courseId: cal.id, name: "Lab", weightPercent: 5, method: "best_n", bestN: 3, capAt100: false, assessmentCount: 4) == nil, "best 3 of 4 accepted")
        let lab = s.sems[1].courses[0].components[3]
        check(lab.method == "best_n" && lab.bestN == 3 && lab.capAt100 == false && lab.assessments.count == 4, "best-N and uncapped stored")
        s.deleteComponent(id: s.sems[1].courses[0].components[2].id)                       // remove "Extra"
        check(s.sems[1].courses[0].components.map(\.name) == ["Quiz", "UTS", "Lab"], "component deleted")
        check(s.updateComponent(id: lab.id, name: "Lab work", weightPercent: 10, method: "avg", bestN: 3, capAt100: true) == nil, "component edited")
        let lab2 = s.sems[1].courses[0].components[2]
        check(lab2.name == "Lab work" && lab2.weight == 0.1 && lab2.method == "avg" && lab2.bestN == nil && lab2.capAt100 == true, "switching to 'average' clears N")
        check(s.updateComponent(id: lab.id, name: "Lab work", weightPercent: 10, method: "best_n", bestN: 7, capAt100: true) != nil, "editing validates against the real assessment count")
        s.setCap(quiz.id, false)
        check(s.sems[1].courses[0].components[0].capAt100 == false, "cap toggle")

        // Deleting with Undo
        let snapshot = s.sems
        s.deleteCourse(id: sda.id)
        check(s.sems[1].courses.map(\.id) == [cal.id] && s.toast?.undo != nil && s.toast?.kind == .info, "course deleted with an Undo toast")
        s.undo()
        check(s.sems == snapshot && s.toast == nil, "Undo restores the course exactly")
        s.openCourseId = cal.id
        s.deleteCourse(id: cal.id)
        check(s.openCourseId == nil, "deleting the open course leaves its page")
        s.undo()
        s.deleteSemester(id: genap)
        check(s.sems.map(\.id) == [gasal] && s.semId == gasal, "deleting a semester selects another")
        s.undo()
        check(s.sems == snapshot && s.sems.count == 2, "Undo brings the whole semester back")

        s.flush()
        let reopened = GradesStore(repository: repo); reopened.start()
        check(reopened.sems == s.sems, "all of it persisted to grades.json")
    }

    // MARK: Assessments

    private static func testGradesAssessments() {
        let (s, dir, _) = localStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = s.addSemester(name: "S", makeCurrent: true)
        _ = s.addCourse(semesterId: s.semId!, name: "Course", shortName: "CRS", sks: 3)
        let cid = s.sems[0].courses[0].id
        _ = s.addComponent(courseId: cid, name: "Quiz", weightPercent: 100, method: "avg", bestN: nil, capAt100: true, assessmentCount: 2)
        let comp = { s.sems[0].courses[0].components[0] }
        let a1 = comp().assessments[0], a2 = comp().assessments[1]

        // Quick add into an open slot, then Undo restores what was there.
        check(s.quickAdd(compId: comp().id, itemId: a1.id, score: 80, max: 100), "quick add into an open slot")
        check(comp().assessments[0].score == 80 && comp().assessments[0].status == "graded", "slot filled and marked completed")
        check(s.toast?.message == "CRS · Quiz 1 = 80/100", "toast text: \(s.toast?.message ?? "nil")")
        s.undo()
        check(comp().assessments[0].score == nil && comp().assessments[0].status == "pending", "Undo puts the slot back")

        // Quick add as a brand-new assessment, then Undo removes it.
        check(s.quickAdd(compId: comp().id, itemId: GradesStore.newSlot, score: 70, max: 150), "quick add as a new assessment")
        check(comp().assessments.count == 3 && comp().assessments[2].label == "Quiz 3" && comp().assessments[2].seq == 3 && comp().assessments[2].maxScore == 150, "new assessment appended and numbered")
        s.undo()
        check(comp().assessments.count == 2, "Undo removes it")
        check(!s.quickAdd(compId: "nope", itemId: a1.id, score: 1, max: 1) && !s.quickAdd(compId: comp().id, itemId: "nope", score: 1, max: 1), "unknown targets fail safely")

        // Editing, renaming, deleting.
        check(s.saveAssessment(a1.id, AssessmentPatch(score: 95, maxScore: 100, status: "graded", note: "great")), "edit saved")
        check(comp().assessments[0].note == "great" && comp().assessments[0].updatedAt != nil, "note and timestamp stored")
        check(!s.saveAssessment("missing", AssessmentPatch(score: 1, maxScore: 1, status: "graded", note: "")), "editing a missing assessment fails safely")
        check(s.renameAssessment(id: a1.id, label: "  ") != nil && s.renameAssessment(id: a1.id, label: "Pop quiz") == nil && comp().assessments[0].label == "Pop quiz", "rename (blank rejected)")
        s.deleteAssessment(id: a2.id)
        check(comp().assessments.map(\.id) == [a1.id] && s.toast?.undo != nil, "assessment deleted with Undo")
        s.undo()
        check(comp().assessments.map(\.id) == [a1.id, a2.id], "Undo restores it in place")

        // Slots: add copies the last max; remove only drops the LAST empty pending one.
        s.addSlot(comp().id)
        check(comp().assessments.count == 3 && comp().assessments[2].label == "Quiz 3" && comp().assessments[2].maxScore == 100, "Add slot")
        let third = comp().assessments[2].id
        _ = s.quickAdd(compId: comp().id, itemId: third, score: 50, max: 100)
        s.removeSlot(comp().id)
        check(comp().assessments.map(\.id) == [a1.id, third], "Remove empty drops the empty 'Quiz 2' and keeps the graded 'Quiz 3'")
        s.removeSlot(comp().id)
        check(comp().assessments.count == 2, "with no empty slot left, Remove empty does nothing")
    }

    // MARK: Math through the store

    private static func testGradesMathThroughStore() {
        let (s, dir, _) = localStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = s.addSemester(name: "S", makeCurrent: true)
        _ = s.addCourse(semesterId: s.semId!, name: "Course", shortName: "C", sks: 4)
        let cid = s.sems[0].courses[0].id
        _ = s.addComponent(courseId: cid, name: "Quiz", weightPercent: 50, method: "avg", bestN: nil, capAt100: true, assessmentCount: 2)
        _ = s.addComponent(courseId: cid, name: "Exam", weightPercent: 50, method: "avg", bestN: nil, capAt100: true, assessmentCount: 1)
        let quiz = s.sems[0].courses[0].components[0], exam = s.sems[0].courses[0].components[1]
        _ = s.quickAdd(compId: quiz.id, itemId: quiz.assessments[0].id, score: 80, max: 100)
        _ = s.quickAdd(compId: quiz.id, itemId: quiz.assessments[1].id, score: 100, max: 100)

        let course = s.sems[0].courses[0]
        let ev = Grading.evalCourse(course)
        check(abs((ev.standing ?? 0) - 90) < 1e-9, "standing 90 (quiz average 90, exam not yet taken), got \(String(describing: ev.standing))")
        check(abs(ev.secured - 45) < 1e-9 && abs(ev.max - 95) < 1e-9, "secured 45 / max 95")
        if case .need(let x) = Grading.solveTarget(ev, 85) { check(abs(x - 80) < 1e-6, "to finish at 85 you need 80 on the exam, got \(x)") } else { check(false, "target solver should say 'need'") }
        check(Grading.solveTarget(ev, 99) == .impossible && Grading.solveTarget(ev, 40) == .secured, "impossible / already secured")

        // What-if never touches the saved data.
        let before = s.sems
        s.whatIf = true; s.setWI(exam.assessments[0].id, "70")
        let w = Grading.evalCourse(course, s.activeWI)
        check(abs((w.standing ?? 0) - 80) < 1e-9, "what-if exam 70 → standing 80")
        check(s.sems == before, "what-if changes nothing that is saved")
        s.resetWI(); s.whatIf = false
        check(Grading.gpa(s.sems[0].courses) == 4.0, "GPA from the letter (A = 4.0)")

        // Closing the loop: the finished course.
        _ = s.quickAdd(compId: exam.id, itemId: exam.assessments[0].id, score: 60, max: 100)
        let done = Grading.evalCourse(s.sems[0].courses[0])
        check(abs((done.standing ?? 0) - 75) < 1e-9 && GradeScale.letter(of: done.standing)?.l == "B+", "final 75 → B+")
        check(Grading.solveTarget(done, 70) == .done, "all assessments in → done")
    }

    // MARK: Import / export

    private static func testGradesImportExport() {
        let (s, dir, _) = localStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = s.addSemester(name: "Mine", makeCurrent: true)
        _ = s.addCourse(semesterId: s.semId!, name: "Course", shortName: "C", sks: 3)

        guard let data = try? s.backupData() else { check(false, "export failed"); return }
        let text = String(decoding: data, as: UTF8.self)
        check(text.contains("\"short_name\"") && text.contains("\"is_current\""), "export uses the original backup's snake_case keys")
        if case .success(let back) = GradesStore.parseBackup(data) { check(back == s.sems, "export → import round trip is lossless") } else { check(false, "own export must parse") }
        check(GradesStore.backupFileName(Date(timeIntervalSince1970: 0)).hasPrefix("grades-backup-19") && GradesStore.backupFileName().hasSuffix(".json"), "backup file name")

        // Sample seed JSON imports cleanly using the same snake_case backup shape.
        let fx = makeSampleSeed(in: dir)
        if let raw = try? Data(contentsOf: fx) {
            if case .success(let sems) = GradesStore.parseBackup(raw) { check(sems.count == 1 && sems[0].courses.count == 2, "sample backup parses") } else { check(false, "sample backup must parse") }
        }

        // Bad files are refused with a clear message and change nothing.
        func problem(_ text: String) -> String? { if case .failure(let p) = GradesStore.parseBackup(Data(text.utf8)) { return p.message }; return nil }
        check(problem("not json at all")?.contains("valid JSON") == true, "garbage → 'isn't valid JSON'")
        check(problem("{\"semesters\": []}")?.contains("list of semesters") == true, "an object instead of a list → explained")
        check(problem("[1, 2, 3]")?.contains("structure") == true, "a list of the wrong things → explained")
        check(problem("[{\"id\":\"a\",\"name\":\"X\"},{\"id\":\"a\",\"name\":\"Y\"}]")?.contains("duplicate") == true, "duplicate IDs → refused (they would break lookups)")
        if case .success(let none) = GradesStore.parseBackup(Data("[]".utf8)) { check(none.isEmpty, "an empty list is a valid (empty) backup") } else { check(false, "empty list parses") }

        // Replace with Undo.
        let mine = s.sems
        let other = [Semester(id: "x1", name: "Imported", isCurrent: true)]
        s.replaceAll(with: other, message: "Imported 1 semester(s)")
        check(s.sems == other && s.semId == "x1" && s.openCourseId == nil, "import replaces everything and selects it")
        check(s.toast?.kind == .info && s.toast?.undo != nil, "with an Undo")
        s.undo()
        check(s.sems == mine, "Undo restores exactly what you had")

        // Validation helpers
        check(GradesValidation.name("", what: "course") != nil && GradesValidation.name(String(repeating: "x", count: 81), what: "course") != nil && GradesValidation.name("OK", what: "course") == nil, "name rules")
        check(GradesValidation.sks(0) == nil && GradesValidation.sks(30) == nil && GradesValidation.sks(31) != nil && GradesValidation.sks(-1) != nil && GradesValidation.sks(nil) != nil, "SKS rules")
        check(GradesValidation.weightPercent(0) == nil && GradesValidation.weightPercent(100) == nil && GradesValidation.weightPercent(100.1) != nil && GradesValidation.weightPercent(.nan) != nil, "weight rules")
        check(GradesValidation.bestN(method: "avg", bestN: nil, count: 3) == nil && GradesValidation.bestN(method: "best_n", bestN: 0, count: 3) != nil && GradesValidation.bestN(method: "best_n", bestN: 3, count: 3) == nil, "best-N rules")
    }
}
