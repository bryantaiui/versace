import Foundation

// Swift port of the Grade Tracker's grading.js. Same formulas, same edge cases — verified against the original
// by `--selftest` (see Tools/gen-grading-golden.mjs).

// MARK: - Faculty grade scale (no rounding: letters come from the exact score)

struct GradeLetter: Equatable {
    let l: String
    let min: Double
    let w: Double
}

enum GradeScale {
    static let all: [GradeLetter] = [
        GradeLetter(l: "A", min: 85, w: 4.0), GradeLetter(l: "A-", min: 80, w: 3.7), GradeLetter(l: "B+", min: 75, w: 3.3),
        GradeLetter(l: "B", min: 70, w: 3.0), GradeLetter(l: "B-", min: 65, w: 2.7), GradeLetter(l: "C+", min: 60, w: 2.3),
        GradeLetter(l: "C", min: 55, w: 2.0), GradeLetter(l: "D", min: 40, w: 1.0),
        GradeLetter(l: "E", min: -.infinity, w: 0.0),
    ]
    static func letter(of v: Double?) -> GradeLetter? {
        guard let v else { return nil }
        return all.first { v >= $0.min }
    }
}

// MARK: - Models (snake_case keys, same shape as the Grade Tracker JSON backup)

struct Assessment: Identifiable, Codable, Hashable {
    var id: String
    var componentId: String? = nil
    var userId: String? = nil
    var label: String
    var seq: Int? = nil
    var score: Double? = nil
    var maxScore: Double? = nil
    var status: String = "pending"      // graded | pending | submitted | excused
    var note: String = ""
    var updatedAt: String? = nil

    init(id: String, label: String, score: Double? = nil, maxScore: Double? = nil, status: String = "pending",
         note: String = "", seq: Int? = nil, componentId: String? = nil) {
        self.id = id; self.label = label; self.score = score; self.maxScore = maxScore
        self.status = status; self.note = note; self.seq = seq; self.componentId = componentId
    }

    private enum K: String, CodingKey {
        case id, label, seq, score, status, note
        case componentId = "component_id", userId = "user_id", maxScore = "max_score", updatedAt = "updated_at"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        componentId = try c.decodeIfPresent(String.self, forKey: .componentId)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        seq = try c.decodeIfPresent(Int.self, forKey: .seq)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        maxScore = try c.decodeIfPresent(Double.self, forKey: .maxScore)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(componentId, forKey: .componentId)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(seq, forKey: .seq)
        try c.encode(score, forKey: .score)          // explicit null, like the web backup
        try c.encode(maxScore, forKey: .maxScore)
        try c.encode(status, forKey: .status)
        try c.encode(note, forKey: .note)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}

struct GradeComponent: Identifiable, Codable, Hashable {
    var id: String
    var courseId: String? = nil
    var userId: String? = nil
    var name: String
    var weight: Double
    var method: String = "avg"           // avg | best_n
    var bestN: Int? = nil
    var capAt100: Bool? = nil            // nil/true = capped; only an explicit false disables the cap
    var countEstimated: Bool? = nil
    var sortOrder: Int? = nil
    var assessments: [Assessment] = []

    init(id: String, name: String, weight: Double, method: String = "avg", bestN: Int? = nil, capAt100: Bool? = true,
         assessments: [Assessment] = []) {
        self.id = id; self.name = name; self.weight = weight; self.method = method; self.bestN = bestN
        self.capAt100 = capAt100; self.assessments = assessments
    }

    private enum K: String, CodingKey {
        case id, name, weight, method, assessments
        case courseId = "course_id", userId = "user_id", bestN = "best_n", capAt100 = "cap_at_100"
        case countEstimated = "count_estimated", sortOrder = "sort_order"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        courseId = try c.decodeIfPresent(String.self, forKey: .courseId)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        weight = try c.decodeFlexibleDouble(forKey: .weight) ?? 0      // PostgREST may send numerics as strings
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "avg"
        bestN = try c.decodeIfPresent(Int.self, forKey: .bestN)
        capAt100 = try c.decodeIfPresent(Bool.self, forKey: .capAt100)
        countEstimated = try c.decodeIfPresent(Bool.self, forKey: .countEstimated)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        assessments = (try c.decodeIfPresent([Assessment].self, forKey: .assessments) ?? [])
            .stableSorted { $0.seq ?? 0 }
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(courseId, forKey: .courseId)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encode(name, forKey: .name)
        try c.encode(weight, forKey: .weight)
        try c.encode(method, forKey: .method)
        try c.encode(bestN, forKey: .bestN)
        try c.encode(capAt100, forKey: .capAt100)
        try c.encodeIfPresent(countEstimated, forKey: .countEstimated)
        try c.encodeIfPresent(sortOrder, forKey: .sortOrder)
        try c.encode(assessments, forKey: .assessments)
    }
}

struct Course: Identifiable, Codable, Hashable {
    var id: String
    var semesterId: String? = nil
    var userId: String? = nil
    var name: String
    var shortName: String
    var sks: Int = 0
    var note: String = ""
    var sortOrder: Int? = nil
    var components: [GradeComponent] = []

    init(id: String, name: String, shortName: String, sks: Int = 0, note: String = "", components: [GradeComponent] = []) {
        self.id = id; self.name = name; self.shortName = shortName; self.sks = sks; self.note = note
        self.components = components
    }

    private enum K: String, CodingKey {
        case id, name, sks, note, components
        case semesterId = "semester_id", userId = "user_id", shortName = "short_name", sortOrder = "sort_order"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        semesterId = try c.decodeIfPresent(String.self, forKey: .semesterId)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? name
        sks = try c.decodeIfPresent(Int.self, forKey: .sks) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        components = (try c.decodeIfPresent([GradeComponent].self, forKey: .components) ?? [])
            .stableSorted { $0.sortOrder ?? 0 }
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(semesterId, forKey: .semesterId)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encode(name, forKey: .name)
        try c.encode(shortName, forKey: .shortName)
        try c.encode(sks, forKey: .sks)
        try c.encode(note, forKey: .note)
        try c.encodeIfPresent(sortOrder, forKey: .sortOrder)
        try c.encode(components, forKey: .components)
    }
}

struct Semester: Identifiable, Codable, Hashable {
    var id: String
    var userId: String? = nil
    var name: String
    var isCurrent: Bool = false
    var sortOrder: Int? = nil
    var createdAt: String? = nil
    var courses: [Course] = []

    init(id: String, name: String, isCurrent: Bool = false, courses: [Course] = []) {
        self.id = id; self.name = name; self.isCurrent = isCurrent; self.courses = courses
        self.createdAt = AssessmentPatch.isoNow()
    }

    private enum K: String, CodingKey {
        case id, name, courses
        case userId = "user_id", isCurrent = "is_current", sortOrder = "sort_order", createdAt = "created_at"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isCurrent = try c.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        courses = (try c.decodeIfPresent([Course].self, forKey: .courses) ?? [])
            .stableSorted { $0.sortOrder ?? 0 }
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encode(name, forKey: .name)
        try c.encode(isCurrent, forKey: .isCurrent)
        try c.encodeIfPresent(sortOrder, forKey: .sortOrder)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encode(courses, forKey: .courses)
    }
}

extension Array {
    /// Stable ascending sort by an integer key (Swift's `sorted` makes no stability promise; JS's `sort` does).
    func stableSorted(by key: (Element) -> Int) -> [Element] {
        enumerated().sorted { (key($0.element), $0.offset) < (key($1.element), $1.offset) }.map(\.element)
    }
}

private extension KeyedDecodingContainer {
    /// Numbers that may arrive as JSON numbers or numeric strings (Postgres `numeric` columns).
    func decodeFlexibleDouble(forKey key: Key) throws -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }
}

enum GradeJSON {
    /// Models carry explicit snake_case coding keys, so no key strategy is needed (`cap_at_100` is not
    /// round-trippable through `convertToSnakeCase`).
    static func decoder() -> JSONDecoder { JSONDecoder() }
    static func encoder(pretty: Bool = false) -> JSONEncoder {
        let e = JSONEncoder()
        if pretty { e.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return e
    }
}

// MARK: - Per-assessment rules

enum Grading {
    /// Every assessment is worth 100 points. If its max is above 100 (e.g. 150), the base is still 100
    /// and everything above 100 is bonus.
    static func baseOf(_ a: Assessment) -> Double { Swift.min(a.maxScore ?? 0, 100) }
    /// Can exceed 100.
    static func valueOf(_ a: Assessment) -> Double { ((a.score ?? 0) / baseOf(a)) * 100 }
    static func potentialOf(_ a: Assessment) -> Double { (a.maxScore ?? 0) > 100 ? a.maxScore! : 100 }
    static func isGraded(_ a: Assessment) -> Bool { a.status == "graded" && a.score != nil && (a.maxScore ?? 0) > 0 }
    static func isOpen(_ a: Assessment) -> Bool { a.status != "excused" && !isGraded(a) }

    /// What-if text → number, mirroring `+h` in JS: "" is no value, anything non-numeric / non-finite is ignored.
    static func hypVal(_ wi: [String: String], _ id: String) -> Double? {
        guard let h = wi[id], h != "" else { return nil }
        let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
        let v: Double? = t.isEmpty ? 0 : Double(t)       // JS: +"  " === 0
        guard let v, v.isFinite else { return nil }
        return v
    }
}

// MARK: - Component & course evaluation

struct ComponentEval {
    var current: Double?
    var bank: Double
    var fill: (Double) -> Double
    var done: Int
    var hyp: Int
    var total: Int
    var open: Int
    var topPot: Double
}

struct CourseEval {
    var comps: [(c: GradeComponent, r: ComponentEval)]
    var totalW: Double
    var avg: Double?
    var hiX: Double
    var remaining: Int
    var standing: Double?       // final grade if the current pace continues
    var secured: Double         // if every remaining assessment is 0
    var max: Double             // full marks (incl. bonus) from here
    var finalAt: (Double) -> Double
    var decided: Double
}

enum TargetResult: Equatable {
    case done, secured, impossible
    case need(Double)
}

extension Grading {
    /// Bonus spills over inside a component: pool the counted values, then cap the component at 100% (unless off).
    private static func pool(_ comp: GradeComponent, _ vals: [Double]) -> (pct: Double, bank: Double)? {
        if vals.isEmpty { return nil }
        var v = vals
        if comp.method == "best_n", let n = comp.bestN, n != 0, v.count > n {
            v = Array(v.sorted(by: >).prefix(n))
        }
        let sum = v.reduce(0, +)
        let avg = sum / Double(v.count)
        let capped = comp.capAt100 != false
        return (capped ? Swift.min(100, avg) : avg,
                capped ? Swift.max(0, sum - 100 * Double(v.count)) : 0)
    }

    static func evalComponent(_ comp: GradeComponent, _ wi: [String: String] = [:]) -> ComponentEval {
        var vals: [Double] = []
        var openPots: [Double] = []
        var done = 0, hyp = 0, total = 0
        for a in comp.assessments {
            if a.status == "excused" { continue }
            total += 1
            if isGraded(a) { vals.append(valueOf(a)); done += 1 }
            else if let h = hypVal(wi, a.id) { vals.append(Swift.min(h, potentialOf(a))); hyp += 1 }
            else { openPots.append(potentialOf(a)) }
        }
        let p = pool(comp, vals)
        return ComponentEval(
            current: p?.pct, bank: p?.bank ?? 0,
            fill: { x in pool(comp, vals + openPots.map { Swift.min(x, $0) })?.pct ?? 0 },
            done: done, hyp: hyp, total: total, open: openPots.count,
            topPot: openPots.max() ?? 100)
    }

    static func evalCourse(_ course: Course, _ wi: [String: String] = [:]) -> CourseEval {
        let comps = course.components.map { (c: $0, r: evalComponent($0, wi)) }
        let totalW = course.components.reduce(0) { $0 + $1.weight }
        var gw = 0.0, gs = 0.0, dw = 0.0, remaining = 0, hiX = 100.0
        for (c, r) in comps {
            if let cur = r.current { gw += c.weight; gs += c.weight * cur }
            if r.total > 0 { dw += (c.weight * Double(r.total - r.open)) / Double(r.total) }
            remaining += r.open
            if r.open > 0 { hiX = Swift.max(hiX, r.topPot) }
        }
        let avg: Double? = gw != 0 ? gs / gw : nil
        let finalAt: (Double) -> Double = { x in comps.reduce(0) { $0 + $1.c.weight * $1.r.fill(x) } }
        return CourseEval(
            comps: comps, totalW: totalW, avg: avg, hiX: hiX, remaining: remaining,
            standing: avg.map { $0 * totalW },
            secured: finalAt(0), max: finalAt(.infinity), finalAt: finalAt,
            decided: totalW != 0 ? dw / totalW : 0)
    }

    /// 60-step binary search for the average (out of 100) needed on everything remaining to finish at `target`.
    static func solveTarget(_ ev: CourseEval, _ target: Double) -> TargetResult {
        if ev.remaining == 0 { return .done }
        if ev.secured >= target { return .secured }
        if ev.max < target { return .impossible }
        var lo = 0.0, hi = ev.hiX
        for _ in 0..<60 {
            let m = (lo + hi) / 2
            if ev.finalAt(m) >= target { hi = m } else { lo = m }
        }
        return .need(hi)
    }

    // MARK: GPA (not in the web app: IPS = this semester, IPK = cumulative; based on current standing)

    /// Credit-weighted grade points over courses that already have a standing.
    static func gpa(_ courses: [Course], wi: [String: String] = [:]) -> Double? {
        var pts = 0.0, credits = 0.0
        for c in courses where c.sks > 0 {
            guard let s = evalCourse(c, wi).standing, let l = GradeScale.letter(of: s) else { continue }
            pts += Double(c.sks) * l.w
            credits += Double(c.sks)
        }
        return credits > 0 ? pts / credits : nil
    }
}

// MARK: - Display helpers (shared by the views)

enum GradeFormat {
    static func fmt(_ v: Double?, _ d: Int = 1) -> String {
        guard let v, !v.isNaN else { return "—" }
        return String(format: "%.\(d)f", v)
    }
    /// `+Number(v).toFixed(2)`: at most 2 decimals, trailing zeros dropped.
    static func num(_ v: Double?) -> String {
        guard let v else { return "—" }
        let s = String(format: "%.2f", v)
        guard s.contains(".") else { return s }
        var t = s
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }
    /// `${+(w * 100).toFixed(1)}%`
    static func pctW(_ w: Double) -> String {
        let s = String(format: "%.1f", w * 100)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "%"
    }
    static func nextLabel(_ comp: GradeComponent) -> String {
        let base: String
        if let last = comp.assessments.last {
            base = last.label.replacingOccurrences(of: "\\s\\d+$", with: "", options: .regularExpression)
        } else { base = comp.name }
        return "\(base) \(comp.assessments.count + 1)"
    }
    static let statusNames: [(key: String, label: String)] = [
        ("graded", "Completed"), ("pending", "Not yet"), ("submitted", "Awaiting score"), ("excused", "Excused"),
    ]
    static func statusName(_ s: String) -> String { statusNames.first { $0.key == s }?.label ?? s }
}
