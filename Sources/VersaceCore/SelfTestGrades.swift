import Foundation

/// Grading parity with the original grading.js and decoding of your backup. (Local-store tests live in SelfTestGradesLocal.swift.)
extension SelfTest {
    static var gradesTests: [(String, () -> Void)] {
        [
            ("testGradingScaleAndHelpers", testGradingScaleAndHelpers),
            ("testGradingParityWithJS", testGradingParityWithJS),
            ("testBackupFixtureDecodesAndMatchesJS", testBackupFixtureDecodesAndMatchesJS),
        ]
    }

    // MARK: Golden data

    private struct Golden: Decodable {
        struct Comp: Decodable {
            var id: String; var current: Double?; var bank: Double; var done: Int; var hyp: Int; var total: Int
            var open: Int; var topPot: Double; var fill: [Double]; var fillInf: Double
        }
        struct Target: Decodable { var T: Double; var kind: String; var x: Double? }
        struct Expect: Decodable {
            var standing: Double?; var secured: Double; var max: Double; var avg: Double?; var decided: Double
            var remaining: Int; var hiX: Double; var totalW: Double; var letter: String?
            var finalAt: [Double]; var comps: [Comp]; var targets: [Target]
        }
        struct Case: Decodable { var name: String; var course: Course; var wi: [String: String]; var expect: Expect }
        struct RealCase: Decodable { var name: String; var courseId: String; var wi: [String: String]; var expect: Expect }
        struct Letter: Decodable { var v: Double; var l: String; var w: Double }
        var cases: [Case]; var realCases: [RealCase]; var letters: [Letter]
    }

    private static let xs: [Double] = [0, 40, 70, 100, 130]

    private static func golden() -> Golden? {
        try? JSONDecoder().decode(Golden.self, from: Data(GradingGolden.json.utf8))
    }

    private static func close(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x - y) <= 1e-9 * Swift.max(1, abs(y))
        default: return false
        }
    }

    /// Compare one evaluation against the JS reference; returns mismatch descriptions.
    private static func diff(_ course: Course, _ wi: [String: String], _ e: Golden.Expect) -> [String] {
        let ev = Grading.evalCourse(course, wi)
        var bad: [String] = []
        func chk(_ ok: Bool, _ what: String) { if !ok { bad.append(what) } }
        chk(close(ev.standing, e.standing), "standing \(String(describing: ev.standing)) vs \(String(describing: e.standing))")
        chk(close(ev.secured, e.secured), "secured \(ev.secured) vs \(e.secured)")
        chk(close(ev.max, e.max), "max \(ev.max) vs \(e.max)")
        chk(close(ev.avg, e.avg), "avg \(String(describing: ev.avg)) vs \(String(describing: e.avg))")
        chk(close(ev.decided, e.decided), "decided \(ev.decided) vs \(e.decided)")
        chk(ev.remaining == e.remaining, "remaining \(ev.remaining) vs \(e.remaining)")
        chk(close(ev.hiX, e.hiX), "hiX \(ev.hiX) vs \(e.hiX)")
        chk(close(ev.totalW, e.totalW), "totalW \(ev.totalW) vs \(e.totalW)")
        chk(GradeScale.letter(of: ev.standing)?.l == e.letter, "letter \(String(describing: GradeScale.letter(of: ev.standing)?.l)) vs \(String(describing: e.letter))")
        for (i, x) in xs.enumerated() { chk(close(ev.finalAt(x), e.finalAt[i]), "finalAt(\(x)) \(ev.finalAt(x)) vs \(e.finalAt[i])") }
        chk(ev.comps.count == e.comps.count, "component count")
        for (got, want) in zip(ev.comps, e.comps) {
            let r = got.r
            chk(got.c.id == want.id, "component id \(got.c.id) vs \(want.id)")
            chk(close(r.current, want.current), "\(want.id).current \(String(describing: r.current)) vs \(String(describing: want.current))")
            chk(close(r.bank, want.bank), "\(want.id).bank \(r.bank) vs \(want.bank)")
            chk(r.done == want.done && r.hyp == want.hyp && r.total == want.total && r.open == want.open,
                "\(want.id) counts \(r.done)/\(r.hyp)/\(r.total)/\(r.open) vs \(want.done)/\(want.hyp)/\(want.total)/\(want.open)")
            chk(close(r.topPot, want.topPot), "\(want.id).topPot \(r.topPot) vs \(want.topPot)")
            for (i, x) in xs.enumerated() { chk(close(r.fill(x), want.fill[i]), "\(want.id).fill(\(x)) \(r.fill(x)) vs \(want.fill[i])") }
            chk(close(r.fill(.infinity), want.fillInf), "\(want.id).fill(inf) \(r.fill(.infinity)) vs \(want.fillInf)")
        }
        for t in e.targets {
            let got = Grading.solveTarget(ev, t.T)
            switch (got, t.kind) {
            case (.done, "done"), (.secured, "secured"), (.impossible, "impossible"): break
            case let (.need(x), "need"): chk(close(x, t.x), "target \(t.T) need \(x) vs \(String(describing: t.x))")
            default: chk(false, "target \(t.T): got \(got) vs \(t.kind)")
            }
        }
        return bad
    }

    // MARK: Tests

    private static func testGradingScaleAndHelpers() {
        guard let g = golden() else { check(false, "golden JSON failed to decode"); return }
        for l in g.letters {
            let got = GradeScale.letter(of: l.v)
            check(got?.l == l.l && got?.w == l.w, "letterOf(\(l.v)) = \(String(describing: got?.l)), JS says \(l.l)")
        }
        check(GradeScale.letter(of: nil) == nil, "letterOf(nil) is nil")

        let a = Assessment(id: "a", label: "A", score: 120, maxScore: 150, status: "graded")
        check(close(Grading.valueOf(a), 120), "valueOf uses base min(max,100): 120/100*100")
        check(Grading.potentialOf(a) == 150 && Grading.isGraded(a) && !Grading.isOpen(a), "bonus assessment")
        check(!Grading.isGraded(Assessment(id: "b", label: "B", score: 5, maxScore: 0, status: "graded")), "max 0 is not graded")
        check(Grading.isOpen(Assessment(id: "c", label: "C", status: "submitted")), "submitted is open")
        check(!Grading.isOpen(Assessment(id: "d", label: "D", status: "excused")), "excused is not open")

        check(Grading.hypVal(["x": ""], "x") == nil && Grading.hypVal([:], "x") == nil, "blank what-if is no value")
        check(Grading.hypVal(["x": "abc"], "x") == nil, "junk what-if ignored")
        check(Grading.hypVal(["x": " 72.5 "], "x") == 72.5, "whitespace-padded number parses")
        check(Grading.hypVal(["x": "  "], "x") == 0, "JS quirk: whitespace-only counts as 0")

        check(GradeFormat.fmt(nil) == "—" && GradeFormat.fmt(84.96) == "85.0", "fmt")
        check(GradeFormat.num(85) == "85" && GradeFormat.num(85.5) == "85.5" && GradeFormat.num(85.456) == "85.46", "num trims zeros")
        check(GradeFormat.pctW(0.12) == "12%" && GradeFormat.pctW(0.125) == "12.5%", "pctW")
        let comp = GradeComponent(id: "c", name: "Quiz", weight: 0.1,
                                  assessments: [Assessment(id: "1", label: "Quiz 1"), Assessment(id: "2", label: "Quiz 2")])
        check(GradeFormat.nextLabel(comp) == "Quiz 3", "nextLabel strips the number and counts up")
        check(GradeFormat.nextLabel(GradeComponent(id: "e", name: "Lab", weight: 0.1)) == "Lab 1", "nextLabel on empty component")
    }

    private static func testGradingParityWithJS() {
        guard let g = golden() else { check(false, "golden JSON failed to decode"); return }
        check(g.cases.count >= 50, "expected the synthetic golden cases, got \(g.cases.count)")
        var mismatches = 0
        for c in g.cases {
            let bad = diff(c.course, c.wi, c.expect)
            if !bad.isEmpty { mismatches += 1; check(false, "\(c.name): \(bad.prefix(4).joined(separator: "; "))") }
        }
        check(mismatches == 0, "\(mismatches) synthetic case(s) differ from grading.js")
    }

    static var fixturePath: String? {
        ProcessInfo.processInfo.environment["VERSACE_GRADES_FIXTURE"]
    }

    private static func testBackupFixtureDecodesAndMatchesJS() {
        guard let fixturePath, let raw = FileManager.default.contents(atPath: fixturePath) else {
            print("  SKIP (set VERSACE_GRADES_FIXTURE to verify an external backup JSON)")
            return
        }
        guard let sems = try? GradeJSON.decoder().decode([Semester].self, from: raw), let g = golden() else {
            check(false, "backup JSON failed to decode into [Semester]"); return
        }
        check(sems.count == 1 && sems[0].courses.count == 4, "backup has 1 semester / 4 courses, got \(sems.count)/\(sems.first?.courses.count ?? 0)")
        let courses = sems.flatMap(\.courses)
        check(courses.flatMap(\.components).flatMap(\.assessments).count > 40, "assessments decoded")
        for c in g.realCases {
            guard let course = courses.first(where: { $0.id == c.courseId }) else { check(false, "course \(c.courseId) missing from fixture"); continue }
            let bad = diff(course, c.wi, c.expect)
            if !bad.isEmpty { check(false, "\(c.name): \(bad.prefix(4).joined(separator: "; "))") }
        }
        // Export → decode must be lossless for the fields the app uses.
        if let data = try? GradeJSON.encoder(pretty: true).encode(sems),
           let back = try? GradeJSON.decoder().decode([Semester].self, from: data) {
            check(back == sems, "backup export round-trips losslessly")
        } else { check(false, "backup export failed to encode/decode") }
    }
}
