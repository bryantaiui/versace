import AppKit
import SwiftUI

// MARK: - Shared look

private struct CompactKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// True inside the menu bar popover, false in the pop-out window.
    var gradesCompact: Bool { get { self[CompactKey.self] } set { self[CompactKey.self] = newValue } }
}

/// System colours only, so Grades matches the rest of Versace.
enum GradeColors {
    static let secured = Color.green
    static let open = Color.accentColor.opacity(0.45)
    static let lost = Ink.red
    static let hypo = Color.orange
    static let bonus = Color.green
    static let accent = Color.accentColor
}

typealias GC = GradeColors

private func jsNumber(_ v: Double?) -> String {
    guard let v else { return "" }
    return v.rounded() == v && abs(v) < 1e15 ? String(Int(v)) : String(v)
}

/// Rounded card used throughout the Grades UI.
struct GradeCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
    }
}

struct LetterBadge: View {
    let l: GradeLetter?
    var body: some View {
        let tone: Color = {
            guard let l else { return .gray }
            return l.min >= 85 ? .green : l.min >= 70 ? .accentColor : l.min >= 55 ? .orange : Ink.red
        }()
        Text(l?.l ?? "—").font(rounded(13, .bold)).foregroundStyle(tone)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(tone.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A value that shows the what-if figure (amber) with the real one struck through when they differ.
struct ValView: View {
    let a: Double?
    let w: Double?
    var size: CGFloat = 13
    var weight: Font.Weight = .semibold
    var dec = 1
    var body: some View {
        let diff = (a == nil || w == nil) ? (a != nil || w != nil) : abs(w! - a!) > 0.004
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(GradeFormat.fmt(w, dec)).font(rounded(size, weight)).monospacedDigit().foregroundStyle(diff ? GC.hypo : Ink.primary)
                .lineLimit(1).fixedSize()
            if diff {
                Text(GradeFormat.fmt(a, dec)).font(.system(size: max(10, size * 0.7))).monospacedDigit()
                    .strikethrough().foregroundStyle(Ink.secondary)
            }
        }
    }
}

struct StakeBar: View {
    let ev: CourseEval
    var height: CGFloat = 8
    var body: some View {
        let tot = ev.totalW * 100
        GeometryReader { g in
            let s = tot > 0 ? max(0, min(1, ev.secured / tot)) : 0
            let o = tot > 0 ? max(0, min(1 - s, (ev.max - ev.secured) / tot)) : 0
            HStack(spacing: 0) {
                Rectangle().fill(GC.secured).frame(width: g.size.width * s)
                Rectangle().fill(GC.open).frame(width: g.size.width * o)
                Rectangle().fill(GC.lost).frame(maxWidth: .infinity)
            }
            .clipShape(Capsule())
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .frame(height: height)
        .opacity(tot > 0 ? 1 : 0.4)
    }
}

struct StakeLegend: View {
    let ev: CourseEval
    var body: some View {
        FlowLayout(spacing: 12) {
            dot(GC.secured, "Secured \(GradeFormat.fmt(ev.secured))")
            dot(GC.open, "Still open \(GradeFormat.fmt(ev.max - ev.secured))")
            dot(GC.lost, "Lost \(GradeFormat.fmt(max(0, ev.totalW * 100 - ev.max)))")
        }
        .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
    }
    private func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 7, height: 7); Text(t).lineLimit(1).fixedSize() }
    }
}

// MARK: - Root

struct GradesView: View {
    @ObservedObject var store: GradesStore
    var compact: Bool

    var body: some View {
        TrackerView(store: store)
            .environment(\.gradesCompact, compact)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Add / import / export / delete: the things the website used to do.
struct GradesMenu: View {
    @ObservedObject var store: GradesStore
    var body: some View {
        Menu {
            Button("New semester…") { store.form = .semester(id: nil) }
            if let s = store.semester {
                Button("Edit semester…") { store.form = .semester(id: s.id) }
                Button("Delete semester") { store.deleteSemester(id: s.id) }
            }
            Divider()
            Button("Import JSON…") { store.importBackup() }
            Button("Export JSON…") { store.exportBackup() }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 14))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
        .help("Semesters, import and export")
    }
}

private struct NoSemestersCard: View {
    @ObservedObject var store: GradesStore
    var body: some View {
        GradeCard {
            VStack(spacing: 10) {
                Image(systemName: "graduationcap").font(.system(size: 26, weight: .light)).foregroundStyle(GC.accent)
                Text("No semesters yet").font(rounded(14))
                Text("Add your first semester, or import a backup (.json) from the old Grade Tracker.")
                    .font(.system(size: 11)).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Add semester") { store.form = .semester(id: nil) }.buttonStyle(.borderedProminent).tint(GC.accent)
                    Button("Import JSON…") { store.importBackup() }
                }
            }.frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Tracker shell: header, what-if banner, content, toast

private struct TrackerView: View {
    @ObservedObject var store: GradesStore
    @Environment(\.gradesCompact) private var compact

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.whatIf { whatIfBanner }
            GeometryReader { geo in
            ScrollView {
                VStack(spacing: 10) {
                    if let f = store.form { GradesFormHost(store: store, form: f).id(f) }
                    if let sem = store.semester {
                        if let course = store.openCourse {
                            CourseDetailView(store: store, course: course).id(course.id)
                        } else {
                            DashboardView(store: store, semester: sem)
                        }
                    } else if store.form == nil {
                        NoSemestersCard(store: store)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 56)
                // Pin the content to the viewport width so no child can widen (and clip) the page.
                .frame(width: compact ? geo.size.width : min(geo.size.width, 820))
                .frame(width: geo.size.width)
            }
            .scrollIndicators(.hidden)
            }
        }
        .overlay(alignment: .bottom) { ToastView(store: store).padding(.bottom, 8) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if store.openCourse != nil {
                Button { store.openCourseId = nil } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(.plain).help("Back")
            }
            Text(store.openCourse?.shortName ?? "My Grades").font(rounded(15)).foregroundStyle(Ink.primary).lineLimit(1)
            if store.openCourse == nil && !store.sems.isEmpty {
                Menu(store.semester?.name ?? "Semester") {
                    ForEach(store.sems) { s in
                        Button(s.name + (s.isCurrent ? "  ·  current" : "")) { store.semId = s.id; store.openCourseId = nil }
                    }
                    Divider()
                    Button("New semester…") { store.form = .semester(id: nil) }
                }
                .menuStyle(.borderlessButton).menuIndicator(.visible).font(.system(size: 10.5)).fixedSize()
            } else {
                Text(store.semester?.name ?? "").font(.system(size: 10.5)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
            Spacer()
            Button { store.whatIf.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "testtube.2").font(.system(size: 11))
                    Text("What-if").font(rounded(11.5))
                }
                .foregroundStyle(store.whatIf ? Color.white : Ink.primary)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(store.whatIf ? GC.hypo : Color.primary.opacity(0.08)))
            }.buttonStyle(.plain).help("Try hypothetical scores. Nothing is saved.")
            if compact {
                Button { store.onPopOut?() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .medium))
                }.buttonStyle(.plain).help("Pop out into a resizable window")
            }
            GradesMenu(store: store)
        }
        .foregroundStyle(Ink.secondary)
        .frame(height: Metrics.headerH)
    }

    private var whatIfBanner: some View {
        HStack(spacing: 8) {
            Text("What-if: type hypothetical scores (out of 100) on unfinished assessments. Nothing is saved.")
                .font(.system(size: 10.5))
            Spacer(minLength: 4)
            Button { store.resetWI() } label: {
                Label("Reset\(store.wi.isEmpty ? "" : " (\(store.wi.count))")", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 10.5, weight: .medium))
            }.buttonStyle(.bordered).controlSize(.mini).disabled(store.wi.isEmpty)
        }
        .foregroundStyle(GC.hypo)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(GC.hypo.opacity(0.12))
        .clipShape(Capsule())
        .padding(.top, 6)
    }
}

private struct ToastView: View {
    @ObservedObject var store: GradesStore
    var body: some View {
        if let t = store.toast {
            HStack(spacing: 10) {
                if t.kind == .saved { Image(systemName: "checkmark.circle.fill").foregroundStyle(GC.secured) }
                else if t.kind == .info { Image(systemName: "info.circle.fill").foregroundStyle(GC.accent) }
                Text(t.kind == .saved ? "Saved \(t.message)" : t.message).font(.system(size: 12)).lineLimit(2)
                if t.undo != nil {
                    Button("Undo") { store.undo() }.buttonStyle(.plain).font(rounded(12)).foregroundStyle(GC.accent)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(t.isError ? AnyShapeStyle(Ink.red) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .overlay(Capsule().strokeBorder(Ink.hairline, lineWidth: 0.5))
            .foregroundStyle(t.isError ? Color.white : Ink.primary)
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(t.id)
        }
    }
}

// MARK: - Dashboard

private struct DashboardView: View {
    @ObservedObject var store: GradesStore
    let semester: Semester
    @Environment(\.gradesCompact) private var compact

    var body: some View {
        let wi = store.activeWI
        let cols = [GridItem(.adaptive(minimum: compact ? 220 : 300), spacing: 10, alignment: .top)]
        VStack(spacing: 10) {
            if semester.courses.isEmpty {
                GradeCard {
                    VStack(spacing: 8) {
                        Text("No courses in this semester yet.").font(.system(size: 12)).foregroundStyle(Ink.secondary)
                        Button("Add course") { store.form = .course(semesterId: semester.id, id: nil) }.buttonStyle(.borderedProminent).tint(GC.accent)
                    }.frame(maxWidth: .infinity)
                }
            } else {
                QuickAddCard(store: store, courses: semester.courses).id(semester.id)
                gpaRow(wi)
            }
            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(semester.courses) { c in
                    CourseCardView(course: c, A: Grading.evalCourse(c), W: Grading.evalCourse(c, wi)) { store.openCourseId = c.id }
                        .contextMenu {
                            Button("Edit course…") { store.form = .course(semesterId: semester.id, id: c.id) }
                            Button("Delete course") { store.deleteCourse(id: c.id) }
                        }
                }
            }
            if !semester.courses.isEmpty {
                Button { store.form = .course(semesterId: semester.id, id: nil) } label: {
                    Label("Add course", systemImage: "plus").font(.system(size: 11.5)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.bordered).foregroundStyle(Ink.secondary)
            }
            ScalePanel()
            HStack(spacing: 8) {
                Button { store.importBackup() } label: {
                    Label("Import JSON…", systemImage: "square.and.arrow.down").font(.system(size: 11.5)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.bordered).foregroundStyle(Ink.secondary)
                Button { store.exportBackup() } label: {
                    Label("Export JSON…", systemImage: "square.and.arrow.up").font(.system(size: 11.5)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.bordered).foregroundStyle(Ink.secondary)
            }
        }
    }

    /// IPS (this semester) / IPK (all semesters), from each course's current standing. Not in the web app.
    @ViewBuilder private func gpaRow(_ wi: [String: String]) -> some View {
        let ips = Grading.gpa(semester.courses, wi: wi)
        let ipk = Grading.gpa(store.sems.flatMap(\.courses), wi: wi)
        if ips != nil || ipk != nil {
            HStack(spacing: 14) {
                gpa("IPS", ips, "This semester, from current standing")
                if store.sems.count > 1 { gpa("IPK", ipk, "Cumulative across all semesters") }
                Spacer()
                Text("Projected from current scores").font(.system(size: 10)).foregroundStyle(Ink.tertiary)
            }
            .padding(.horizontal, 4)
        }
    }
    private func gpa(_ name: String, _ v: Double?, _ help: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.secondary)
            Text(v.map { String(format: "%.2f", $0) } ?? "—").font(rounded(15, .bold)).monospacedDigit()
        }.help(help)
    }
}

private struct CourseCardView: View {
    let course: Course
    let A: CourseEval
    let W: CourseEval
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            GradeCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(course.name != course.shortName ? "\(course.shortName) · " : "")\(course.sks) SKS")
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.secondary)
                            Text(course.name).font(rounded(13.5)).lineLimit(1)
                        }
                        Spacer()
                        LetterBadge(l: GradeScale.letter(of: W.standing))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ValView(a: A.standing, w: W.standing, size: 26, weight: .bold)
                        Text("current standing").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                    }
                    StakeBar(ev: W)
                    StakeLegend(ev: W)
                    FlowChips(items: W.comps.map { (c, r) in
                        var t = "\(c.name) \(r.total > 1 ? "\(r.done)/\(r.total)" : (r.done > 0 ? "✓" : "—"))"
                        if r.hyp > 0 { t += " +\(r.hyp)" }
                        return (t, r.hyp > 0)
                    })
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Wrapping row of small capsules.
struct FlowChips: View {
    let items: [(text: String, hyp: Bool)]
    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, i in
                Text(i.text).font(.system(size: 10.5)).foregroundStyle(i.hyp ? GC.hypo : Ink.primary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07)))
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 400, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.origins.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        var origins: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxW = max(maxW, x - spacing)
        }
        return (CGSize(width: maxW, height: y + rowH), origins)
    }
}

private struct ScalePanel: View {
    @State private var open = false
    var body: some View {
        GradeCard(padding: 12) {
            DisclosureGroup("Grade scale", isExpanded: $open) {
                VStack(spacing: 0) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                        GridRow { head("Range"); head("Letter"); head("Bobot"); head("Status") }
                        ForEach(Array(GradeScale.all.enumerated()), id: \.offset) { i, s in
                            Divider().gridCellColumns(4)
                            GridRow {
                                Text(i == 0 ? "≥ 85" : s.min == -.infinity ? "< 40" : "\(GradeFormat.num(s.min)) – < \(GradeFormat.num(GradeScale.all[i - 1].min))")
                                Text(s.l).fontWeight(.semibold)
                                Text(String(format: "%.1f", s.w))
                                Text(s.min >= 55 ? "Lulus" : "Tidak lulus")
                            }.font(.system(size: 11.5))
                        }
                    }
                    Text("No rounding: letters come from the exact score. Scores are shown before any adjustment by your lecturer.")
                        .font(.system(size: 10.5)).foregroundStyle(Ink.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }.padding(.top, 8)
            }
            .font(rounded(12))
        }
    }
    private func head(_ t: String) -> some View { Text(t).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Ink.secondary) }
}

// MARK: - Quick add

private struct QuickAddCard: View {
    @ObservedObject var store: GradesStore
    let courses: [Course]
    @State private var cid: String?
    @State private var pid: String?
    @State private var slot = ""
    @State private var score = ""
    @State private var max = ""
    @State private var err = ""
    @State private var busy = false
    @State private var expanded = false
    @Environment(\.gradesCompact) private var compact

    private var course: Course { courses.first { $0.id == cid } ?? courses[0] }
    private func firstOpen(_ co: Course) -> String? {
        (co.components.first { $0.assessments.contains(where: Grading.isOpen) } ?? co.components.first)?.id
    }
    private var comp: GradeComponent? { course.components.first { $0.id == pid } ?? course.components.first }
    private var open: [Assessment] { comp?.assessments.filter(Grading.isOpen) ?? [] }
    private var allowNew: Bool { comp.map { $0.assessments.count > 1 || open.isEmpty } ?? false }
    private var slotId: String {
        if open.contains(where: { $0.id == slot }) || (slot == GradesStore.newSlot && allowNew) { return slot }
        return open.first?.id ?? GradesStore.newSlot
    }
    private var target: Assessment? { comp?.assessments.first { $0.id == slotId } }
    private var defMax: Double? {
        if let t = target { return t.maxScore }
        if let l = comp?.assessments.last { return l.maxScore }
        return 100
    }
    private var resetKey: String { "\(course.id)|\(comp?.id ?? "")|\(slotId)|\(defMax.map { "\($0)" } ?? "nil")" }

    var body: some View {
        GradeCard {
            if let comp {
                content(comp)
            }
        }
    }

    @ViewBuilder private func content(_ comp: GradeComponent) -> some View {
        let sc = Double(score.trimmingCharacters(in: .whitespaces))
        let mx = Double(max.trimmingCharacters(in: .whitespaces))
        let preview: Double? = (sc != nil && (mx ?? 0) > 0) ? Grading.valueOf(Assessment(id: "p", label: "", score: sc, maxScore: mx)) : nil
        VStack(alignment: .leading, spacing: 8) {
            Button { if compact { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } } label: {
                HStack {
                    Label("Add a score", systemImage: "plus.circle.fill").font(rounded(13)).foregroundStyle(Ink.primary)
                        .labelStyle(AccentIconLabelStyle())
                    Spacer()
                    if compact { Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.secondary) }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !compact || expanded { form(comp, sc, mx, preview) }
        }
        .onAppear { if cid == nil { cid = courses[0].id; pid = firstOpen(courses[0]) }; max = jsNumber(defMax) }
        .onChange(of: resetKey) { _, _ in max = jsNumber(defMax) }
    }

    @ViewBuilder private func form(_ comp: GradeComponent, _ sc: Double?, _ mx: Double?, _ preview: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            chips(courses.map { ($0.id, $0.shortName) }, selected: course.id) { id in
                cid = id; pid = courses.first { $0.id == id }.flatMap(firstOpen); slot = ""; err = ""
            }
            chips(course.components.map { p in
                let o = p.assessments.filter(Grading.isOpen).count
                return (p.id, p.name + (p.assessments.count > 1 ? " · \(p.assessments.count - o)/\(p.assessments.count)" : ""))
            }, selected: comp.id) { id in pid = id; slot = ""; err = "" }

            HStack(spacing: 8) {
                Picker("", selection: Binding(get: { slotId }, set: { slot = $0 })) {
                    ForEach(open) { Text($0.label).tag($0.id) }
                    if allowNew { Text("+ \(GradeFormat.nextLabel(comp)) (new)").tag(GradesStore.newSlot) }
                }
                .labelsHidden().frame(maxWidth: 170)
                TextField("Score", text: $score).textFieldStyle(.roundedBorder).frame(width: 70).onSubmit(save)
                Text("/").foregroundStyle(Ink.secondary)
                TextField("Max", text: $max).textFieldStyle(.roundedBorder).frame(width: 60)
                Button(action: save) { Text(busy ? "Saving…" : "Save").frame(minWidth: 44) }
                    .buttonStyle(.borderedProminent).tint(GC.accent).disabled(busy)
                Spacer(minLength: 0)
            }
            if !err.isEmpty {
                Text(err).font(.system(size: 10.5)).foregroundStyle(Ink.red)
            } else if let p = preview {
                (Text("\(course.shortName) · \(target?.label ?? GradeFormat.nextLabel(comp)) → ") + Text(GradeFormat.fmt(Swift.min(p, 100))).bold()
                 + (p > 100 ? Text(" +\(GradeFormat.fmt(p - 100)) bonus").foregroundColor(GC.bonus) : Text("")))
                    .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            } else if defMax == nil {
                Text("Max varies for this component. Enter it with the score.").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            }
        }
    }

    private func chips(_ items: [(id: String, label: String)], selected: String, pick: @escaping (String) -> Void) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.id) { i in
                Button { pick(i.id) } label: {
                    Text(i.label).font(.system(size: 11.5)).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .foregroundStyle(i.id == selected ? Color.white : Ink.primary)
                        .background(Capsule().fill(i.id == selected ? GC.accent : Color.primary.opacity(0.08)))
                }.buttonStyle(.plain)
            }
        }
    }

    private func save() {
        guard let comp else { return }
        guard let sc = Double(score.trimmingCharacters(in: .whitespaces)), sc.isFinite, sc >= 0 else { err = "Enter a valid score."; return }
        guard let mx = Double(max.trimmingCharacters(in: .whitespaces)), mx > 0 else { err = "Enter the max score (greater than 0)."; return }
        busy = true
        let compId = comp.id, item = slotId
        let ok = store.quickAdd(compId: compId, itemId: item, score: sc, max: mx)
        busy = false
        if ok { score = ""; slot = ""; err = "" }
    }
}

private struct AccentIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.icon.foregroundStyle(GC.accent); configuration.title }
    }
}
