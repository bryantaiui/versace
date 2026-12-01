import SwiftUI

private func jsNumber(_ v: Double?) -> String {
    guard let v else { return "" }
    return v.rounded() == v && abs(v) < 1e15 ? String(Int(v)) : String(v)
}

// MARK: - Course detail

struct CourseDetailView: View {
    @ObservedObject var store: GradesStore
    let course: Course
    @State private var openSet: Set<String> = []
    @State private var primed = false
    @Environment(\.gradesCompact) private var compact

    var body: some View {
        let A = Grading.evalCourse(course)
        let W = Grading.evalCourse(course, store.activeWI)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(course.name != course.shortName ? "\(course.shortName) · " : "")\(course.sks) SKS")
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.secondary)
                    Text(course.name).font(rounded(18, .bold))
                    if !course.note.isEmpty { Text(course.note).font(.system(size: 11)).foregroundStyle(Ink.secondary) }
                }
                Spacer()
                Button { store.form = .course(semesterId: store.semester?.id ?? "", id: course.id) } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("Edit course")
                Button { store.deleteCourse(id: course.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("Delete course (you can undo)")
            }
            summary(A, W)
            BreakdownCard(A: A, W: W)
            TargetCard(W: W, whatIf: store.whatIf, hasBest: course.components.contains { $0.method == "best_n" })
            HStack {
                Text("COMPONENTS").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.secondary)
                Spacer()
                Button { store.form = .component(courseId: course.id, id: nil) } label: { Label("Add component", systemImage: "plus").font(.system(size: 11)) }
                    .buttonStyle(.bordered).controlSize(.small)
            }.padding(.top, 4)
            if let w = GradesValidation.weightWarning(course) {
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(GC.hypo)
            }
            if course.components.isEmpty {
                GradeCard { Text("No components yet. Add the parts of the grade (quizzes, midterm, final…) with their weights.")
                    .font(.system(size: 11.5)).foregroundStyle(Ink.secondary) }
            }
            ForEach(Array(W.comps.enumerated()), id: \.element.c.id) { i, pair in
                ComponentCard(store: store, c: pair.c, rA: A.comps[i].r, rW: pair.r,
                              open: openSet.contains(pair.c.id)) {
                    if openSet.contains(pair.c.id) { openSet.remove(pair.c.id) } else { openSet.insert(pair.c.id) }
                }
            }
        }
        .onAppear { if !primed { primed = true; if let f = course.components.first { openSet = [f.id] } } }
    }

    private var big: CGFloat { compact ? 19 : 24 }

    private func summary(_ A: CourseEval, _ W: CourseEval) -> some View {
        GradeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    stat("Current standing", AnyView(ValView(a: A.standing, w: W.standing, size: big, weight: .bold)),
                         AnyView(LetterBadge(l: GradeScale.letter(of: W.standing))))
                    stat("Secured", AnyView(ValView(a: A.secured, w: W.secured, size: big, weight: .bold)),
                         AnyView(Text("if 0 from here").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)))
                    stat("Max possible", AnyView(ValView(a: A.max, w: W.max, size: big, weight: .bold)),
                         AnyView(Text("full marks from here").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)))
                }
                StakeBar(ev: W, height: 9)
                StakeLegend(ev: W)
                Text("\(GradeFormat.fmt(A.decided * 100, 0))% of this grade is decided · \(A.remaining) assessments left · before any lecturer adjustment")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            }
        }
    }

    private func stat(_ label: String, _ value: AnyView, _ sub: AnyView) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            value
            sub
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Breakdown: points each component adds to the final grade

private struct BreakdownCard: View {
    let A: CourseEval
    let W: CourseEval

    private struct Pts { var sec: Double; var pace: Double?; var max: Double }
    private func pts(_ c: GradeComponent, _ r: ComponentEval) -> Pts {
        Pts(sec: c.weight * r.fill(0), pace: r.current.map { c.weight * $0 }, max: c.weight * r.fill(.infinity))
    }
    private func differs(_ a: Double?, _ w: Double?) -> Bool {
        (a == nil || w == nil) ? (a != nil || w != nil) : abs(w! - a!) > 0.004
    }
    private func num(_ a: Double?, _ w: Double?) -> some View {
        Text(GradeFormat.fmt(w, 2)).monospacedDigit().foregroundStyle(differs(a, w) ? GC.hypo : Ink.primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    private func pctOf(_ v: Double, _ worth: Double) -> Double { worth > 0 ? min(100, max(0, v / worth * 100)) : 0 }

    var body: some View {
        let rows = W.comps.enumerated().map { i, p in
            (c: p.c, worth: p.c.weight * 100, a: pts(A.comps[i].c, A.comps[i].r), w: pts(p.c, p.r))
        }
        let totalWorth = rows.reduce(0) { $0 + $1.worth }
        let secA = rows.reduce(0.0) { $0 + $1.a.sec }, secW = rows.reduce(0.0) { $0 + $1.w.sec }
        let maxA = rows.reduce(0.0) { $0 + $1.a.max }, maxW = rows.reduce(0.0) { $0 + $1.w.max }
        GradeCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Grade breakdown").font(rounded(13))
                Text("Points each component adds to your final grade (out of \(GradeFormat.num(totalWorth))).")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        head("Component", .leading); head("Worth"); head("Secured"); head("On pace"); head("Max")
                    }
                    ForEach(rows, id: \.c.id) { r in
                        Divider().gridCellColumns(5)
                        GridRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.c.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                                miniBar(r.w, r.worth)
                            }
                            .frame(maxWidth: 130, alignment: .leading)
                            Text(GradeFormat.num(r.worth)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                            num(r.a.sec, r.w.sec); num(r.a.pace, r.w.pace); num(r.a.max, r.w.max)
                        }.font(.system(size: 12))
                    }
                    Divider().gridCellColumns(5)
                    GridRow {
                        Text("Total").fontWeight(.semibold)
                        Text(GradeFormat.num(totalWorth)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                        num(secA, secW)
                        Text("—").foregroundStyle(Ink.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                        num(maxA, maxW)
                    }.font(.system(size: 12, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("**Secured**: points you keep no matter what. Anything not done yet counts as 0.")
                    Text("**On pace**: points you'd get if your current average in that component holds.")
                    Text("**Max**: points with full marks (incl. bonus) on the rest. The gap to Worth is lost for good.")
                }
                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            }
        }
    }

    private func head(_ t: String, _ a: Alignment = .trailing) -> some View {
        Text(t).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Ink.secondary).frame(maxWidth: .infinity, alignment: a)
    }

    private func miniBar(_ w: Pts, _ worth: Double) -> some View {
        GeometryReader { g in
            let s = pctOf(w.sec, worth) / 100
            let o = max(0, pctOf(w.max - w.sec, worth) / 100)
            HStack(spacing: 0) {
                Rectangle().fill(GC.secured).frame(width: g.size.width * s)
                Rectangle().fill(GC.open).frame(width: g.size.width * min(o, 1 - s))
                Rectangle().fill(GC.lost).frame(maxWidth: .infinity)
            }.clipShape(Capsule())
        }
        .frame(width: 90, height: 5)
    }
}

// MARK: - Target calculator

private struct TargetCard: View {
    let W: CourseEval
    let whatIf: Bool
    let hasBest: Bool
    @State private var tgt = "85"

    var body: some View {
        let T = Double(tgt.trimmingCharacters(in: .whitespaces))
        let res = T.map { Grading.solveTarget(W, $0) }
        GradeCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Target calculator", systemImage: "target").font(rounded(13))
                FlowLayout(spacing: 6) {
                    TextField("Target", text: $tgt).textFieldStyle(.roundedBorder).frame(width: 70)
                    ForEach([("A", 85.0), ("A-", 80.0), ("B+", 75.0), ("B", 70.0), ("C", 55.0)], id: \.0) { l, v in
                        Button { tgt = jsNumber(v) } label: {
                            Text("\(l) · \(jsNumber(v))").font(.system(size: 11))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .foregroundStyle(T == v ? Color.white : Ink.primary)
                                .background(Capsule().fill(T == v ? GC.accent : Color.primary.opacity(0.08)))
                        }.buttonStyle(.plain)
                    }
                }
                if let T, let res {
                    resultView(T, res).font(.system(size: 12)).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("• Assumes the same score (out of 100) on every remaining assessment, including UTS and UAS.")
                    Text("• Bonus you've already banked is counted; \"Awaiting score\" items count as remaining.")
                    if hasBest { Text("• Best-N rules (e.g. best 12 of 13) are applied.") }
                    if whatIf { Text("• Your what-if scores are treated as fixed; the rest is solved for.").foregroundStyle(GC.hypo) }
                }.font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            }
        }
    }

    @ViewBuilder private func resultView(_ T: Double, _ r: TargetResult) -> some View {
        switch r {
        case .need(let x):
            VStack(alignment: .leading, spacing: 3) {
                (Text("To finish at ") + Text(GradeFormat.num(T)).bold() + Text(" (\(GradeScale.letter(of: T)?.l ?? "—")), you need an average of ")
                 + Text(GradeFormat.fmt(x)).bold().foregroundColor(GC.accent)
                 + Text(" out of 100 on the \(W.remaining) remaining assessments."))
                if x > 100 {
                    Text("That's above 100, so it only works with bonus points where assessments allow them.").foregroundStyle(GC.hypo)
                }
            }
        case .secured:
            Text("Already secured. You have **\(GradeFormat.fmt(W.secured))** locked in, so \(GradeFormat.num(T)) is guaranteed even with 0 on everything left.")
        case .impossible:
            (Text("Not reachable. ").bold().foregroundColor(Ink.red)
             + Text("Even full marks (with any available bonus) on everything remaining tops out at ")
             + Text(GradeFormat.fmt(W.max)).bold() + Text(" (\(GradeScale.letter(of: W.max)?.l ?? "—"))."))
        case .done:
            Text("All assessments are in. Final grade: **\(GradeFormat.fmt(W.secured))**.")
        }
    }
}

// MARK: - Component card

private struct ComponentCard: View {
    @ObservedObject var store: GradesStore
    let c: GradeComponent
    let rA: ComponentEval
    let rW: ComponentEval
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        let multi = c.assessments.count > 1
        let capped = c.capAt100 != false
        let hasBonus = multi && capped && c.assessments.contains { ($0.maxScore ?? 0) > 100 }
        GradeCard(padding: 0) {
            VStack(spacing: 0) {
                Button(action: toggle) {
                    HStack(spacing: 10) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Ink.secondary).frame(width: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).font(rounded(13))
                            HStack(spacing: 4) {
                                Text("\(GradeFormat.pctW(c.weight)) of grade")
                                if multi { Text("· " + (c.method == "best_n" ? "best \(c.bestN ?? 0) of \(c.assessments.count)" : "average")) }
                                if c.countEstimated == true { Text("· count estimated").foregroundStyle(GC.hypo) }
                                if !capped { Text("· uncapped").foregroundStyle(GC.bonus) }
                            }.font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            HStack(spacing: 1) { ValView(a: rA.current, w: rW.current); if rW.current != nil { Text("%").font(.system(size: 10.5)).foregroundStyle(Ink.secondary) } }
                            (Text("\(rA.done)/\(rA.total) done") + (rW.hyp > 0 ? Text(" +\(rW.hyp) what-if").foregroundColor(GC.hypo) : Text("")))
                                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                            if rW.bank > 0.004 { Text("+\(GradeFormat.fmt(rW.bank)) bonus banked").font(.system(size: 10.5)).foregroundStyle(GC.bonus) }
                        }
                    }
                    .padding(12).contentShape(Rectangle())
                }.buttonStyle(.plain)

                if open {
                    Divider()
                    if c.method == "best_n" || hasBonus {
                        VStack(alignment: .leading, spacing: 3) {
                            if c.method == "best_n" {
                                Text(rA.done + rW.hyp > (c.bestN ?? 0)
                                     ? "Lowest score is dropped (best \(c.bestN ?? 0) count)."
                                     : "Showing the average of all completed. Projections drop your lowest once all \(c.assessments.count) are in.")
                            }
                            if hasBonus { Text("Each \(c.name.lowercased()) is worth 100. Points above 100 are bonus and fill gaps in the others (capped at 100%).") }
                        }
                        .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        Divider()
                    }
                    ForEach(Array(c.assessments.enumerated()), id: \.element.id) { i, a in
                        if i > 0 { Divider() }
                        ItemRow(store: store, a: a)
                    }
                    if !store.whatIf {
                        Divider()
                        HStack(spacing: 8) {
                            Text("Number of \(c.name.lowercased()) changed?").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                            Spacer()
                            Button { store.removeSlot(c.id) } label: { Label("Remove empty", systemImage: "minus").font(.system(size: 11)) }
                                .buttonStyle(.bordered).controlSize(.small)
                            Button { store.addSlot(c.id) } label: { Label("Add", systemImage: "plus").font(.system(size: 11)) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }.padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                        HStack(spacing: 8) {
                            Button { store.form = .component(courseId: store.findComp(c.id)?.course.id ?? "", id: c.id) } label: {
                                Label("Edit component", systemImage: "pencil").font(.system(size: 11)) }
                                .buttonStyle(.bordered).controlSize(.small)
                            Button { store.deleteComponent(id: c.id) } label: { Label("Delete component", systemImage: "trash").font(.system(size: 11)) }
                                .buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                        }.padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                        Toggle(isOn: Binding(get: { c.capAt100 != false }, set: { store.setCap(c.id, $0) })) {
                            Text("Cap at 100% (untick only if bonus here should raise your final grade)")
                                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                        }
                        .toggleStyle(.checkbox).padding(.horizontal, 12).padding(.vertical, 8)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

// MARK: - Assessment row

private struct ItemRow: View {
    @ObservedObject var store: GradesStore
    let a: Assessment
    @State private var editing = false
    @State private var s = ""
    @State private var m = ""
    @State private var st = "pending"
    @State private var label = ""
    @State private var err = ""

    var body: some View {
        let g = Grading.isGraded(a)
        let v = g ? Grading.valueOf(a) : nil
        let assumed = a.note.hasPrefix("Score missing")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(a.label).font(.system(size: 12.5, weight: .medium))
                        if assumed {
                            Text("assumed").font(.system(size: 10)).foregroundStyle(GC.hypo)
                                .padding(.horizontal, 5).background(GC.hypo.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    if let v {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule().fill(GC.accent).frame(width: geo.size.width * CGFloat(max(0, min(v, 100)) / 100))
                            }
                        }.frame(height: 5)
                    } else {
                        Text(GradeFormat.statusName(a.status) + pendingHint)
                            .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                    }
                    if !a.note.isEmpty { Text(a.note).font(.system(size: 10.5)).foregroundStyle(Ink.secondary) }
                }
                Spacer(minLength: 8)
                if let v {
                    VStack(alignment: .trailing, spacing: 1) {
                        (Text(GradeFormat.fmt(min(v, 100))).font(.system(size: 12.5, weight: .semibold))
                         + (v > 100 ? Text(" +\(GradeFormat.fmt(v - 100))").font(.system(size: 10.5)).foregroundColor(GC.bonus) : Text("")))
                        Text("\(GradeFormat.num(a.score)) / \(GradeFormat.num(a.maxScore))").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                    }
                } else if store.whatIf && a.status != "excused" {
                    HStack(spacing: 3) {
                        TextField("—", text: Binding(get: { store.wi[a.id] ?? "" }, set: { store.setWI(a.id, $0) }))
                            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                        Text("/100").font(.system(size: 10.5)).foregroundStyle(GC.hypo)
                    }
                }
                if !store.whatIf {
                    Button(action: begin) { Image(systemName: "pencil").font(.system(size: 12)) }
                        .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("Edit \(a.label)")
                }
            }
            if editing {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: $label).textFieldStyle(.roundedBorder).onSubmit(save)
                    HStack(spacing: 6) {
                        TextField("Score", text: $s).textFieldStyle(.roundedBorder).frame(width: 74).onSubmit(save)
                        Text("/").foregroundStyle(Ink.secondary)
                        TextField("Max", text: $m).textFieldStyle(.roundedBorder).frame(width: 64).onSubmit(save)
                        Picker("", selection: $st) {
                            ForEach(GradeFormat.statusNames, id: \.key) { Text($0.label).tag($0.key) }
                        }.labelsHidden().frame(maxWidth: 150)
                    }
                    if !err.isEmpty { Text(err).font(.system(size: 10.5)).foregroundStyle(Ink.red) }
                    HStack {
                        Button(role: .destructive) { editing = false; store.deleteAssessment(id: a.id) } label: { Label("Delete", systemImage: "trash").font(.system(size: 11)) }
                            .controlSize(.small)
                        Spacer()
                        Button("Cancel") { editing = false }.controlSize(.small)
                        Button("Save", action: save).buttonStyle(.borderedProminent).tint(GC.accent).controlSize(.small)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var pendingHint: String {
        guard let mx = a.maxScore else { return " · max varies" }
        return mx > 100 ? " · up to \(GradeFormat.num(mx)) with bonus" : ""
    }

    private func begin() { s = jsNumber(a.score); m = jsNumber(a.maxScore); st = a.status; label = a.label; err = ""; editing = true }

    private func save() {
        let sc: Double? = s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Double(s.trimmingCharacters(in: .whitespaces))
        let mx: Double? = m.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Double(m.trimmingCharacters(in: .whitespaces))
        if !s.trimmingCharacters(in: .whitespaces).isEmpty && (sc == nil || !(sc!.isFinite) || sc! < 0) { err = "Enter a valid score."; return }
        if !m.trimmingCharacters(in: .whitespaces).isEmpty && (mx == nil || !(mx! > 0)) { err = "Max must be greater than 0."; return }
        if sc != nil && mx == nil { err = "Enter the max score too."; return }
        var status = st
        if sc != nil && (st == "pending" || st == "submitted") { status = "graded" }
        if sc == nil && st == "graded" { status = "submitted" }
        let changed = sc != a.score || mx != a.maxScore
        let patch = AssessmentPatch(score: sc, maxScore: mx, status: status, note: (a.note.hasPrefix("Score missing") && changed) ? "" : a.note)
        if label.trimmingCharacters(in: .whitespacesAndNewlines) != a.label, let e = store.renameAssessment(id: a.id, label: label) { err = e; return }
        editing = false
        store.saveAssessment(a.id, patch)
    }
}
