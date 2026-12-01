import SwiftUI

/// Renders whichever add/edit form is active, inline at the top of the Grades page.
struct GradesFormHost: View {
    @ObservedObject var store: GradesStore
    let form: GradesStore.Form

    var body: some View {
        switch form {
        case .semester(let id): SemesterForm(store: store, id: id)
        case .course(let sid, let id): CourseForm(store: store, semesterId: sid, id: id)
        case .component(let cid, let id): ComponentForm(store: store, courseId: cid, id: id)
        }
    }
}

private struct FormShell<Content: View>: View {
    let title: String
    let saveLabel: String
    let error: String?
    let onSave: () -> Void
    let onCancel: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        GradeCard {
            VStack(alignment: .leading, spacing: 9) {
                Text(title).font(rounded(13))
                content()
                if let error { Text(error).font(.system(size: 10.5)).foregroundStyle(Ink.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer()
                    Button("Cancel", action: onCancel).controlSize(.small)
                    Button(saveLabel, action: onSave).buttonStyle(.borderedProminent).tint(GC.accent).controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(GC.accent.opacity(0.5), lineWidth: 1.5))
    }
}

private func field(_ label: String, _ width: CGFloat? = nil, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Ink.secondary)
        content().textFieldStyle(.roundedBorder).frame(width: width)
    }
}

// MARK: - Semester

private struct SemesterForm: View {
    @ObservedObject var store: GradesStore
    let id: String?
    @State private var name = ""
    @State private var current = false
    @State private var error: String?

    var body: some View {
        FormShell(title: id == nil ? "New semester" : "Edit semester", saveLabel: id == nil ? "Add semester" : "Save", error: error,
                  onSave: save, onCancel: { store.form = nil }) {
            field("Name") { TextField("e.g. 2026/2027 Genap", text: $name).onSubmit(save) }
            Toggle("This is the current semester", isOn: $current).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11.5))
        }
        .onAppear {
            if let id, let s = store.sems.first(where: { $0.id == id }) { name = s.name; current = s.isCurrent }
            else { current = store.sems.isEmpty }
        }
    }

    private func save() {
        let e = id == nil ? store.addSemester(name: name, makeCurrent: current) : store.updateSemester(id: id!, name: name, isCurrent: current)
        if let e { error = e } else { store.form = nil }
    }
}

// MARK: - Course

private struct CourseForm: View {
    @ObservedObject var store: GradesStore
    let semesterId: String
    let id: String?
    @State private var name = ""
    @State private var shortName = ""
    @State private var sks = "3"
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        FormShell(title: id == nil ? "New course" : "Edit course", saveLabel: id == nil ? "Add course" : "Save", error: error,
                  onSave: save, onCancel: { store.form = nil }) {
            field("Course name") { TextField("e.g. Struktur Data dan Algoritma", text: $name) }
            HStack(alignment: .top, spacing: 10) {
                field("Short name (optional)", 140) { TextField("e.g. SDA", text: $shortName) }
                field("SKS (credits)", 90) { TextField("3", text: $sks).onSubmit(save) }
            }
            field("Note (optional)") { TextField("", text: $note) }
        }
        .onAppear {
            if let id, let c = store.findCourse(id) { name = c.name; shortName = c.shortName == c.name ? "" : c.shortName; sks = String(c.sks); note = c.note }
        }
    }

    private func save() {
        let credits = Int(sks.trimmingCharacters(in: .whitespaces))
        let e = id == nil ? store.addCourse(semesterId: semesterId, name: name, shortName: shortName, sks: credits, note: note)
                          : store.updateCourse(id: id!, name: name, shortName: shortName, sks: credits, note: note)
        if let e { error = e } else { store.form = nil }
    }
}

// MARK: - Component

private struct ComponentForm: View {
    @ObservedObject var store: GradesStore
    let courseId: String
    let id: String?
    @State private var name = ""
    @State private var weight = ""
    @State private var best = false
    @State private var bestN = "1"
    @State private var cap = true
    @State private var count = "1"
    @State private var error: String?

    private var othersPercent: Double {
        guard let c = store.findCourse(courseId) else { return 0 }
        return c.components.filter { $0.id != id }.reduce(0) { $0 + $1.weight } * 100
    }

    var body: some View {
        FormShell(title: id == nil ? "New component" : "Edit component", saveLabel: id == nil ? "Add component" : "Save", error: error,
                  onSave: save, onCancel: { store.form = nil }) {
            HStack(alignment: .top, spacing: 10) {
                field("Name") { TextField("e.g. Quiz, UTS, Lab", text: $name) }
                field("Weight (%)", 90) { TextField("30", text: $weight).onSubmit(save) }
            }
            if let w = Double(weight.trimmingCharacters(in: .whitespaces)) {
                let total = othersPercent + w
                Text("Other components use \(GradeFormat.num(othersPercent))%. With this one: \(GradeFormat.num(total))%\(abs(total - 100) < 0.05 ? " ✓" : " (should add up to 100%)")")
                    .font(.system(size: 10.5)).foregroundStyle(abs(total - 100) < 0.05 ? GC.secured : Ink.secondary)
            }
            HStack(spacing: 10) {
                Picker("", selection: $best) { Text("Average of all").tag(false); Text("Best N count").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                if best { field("N", 60) { TextField("1", text: $bestN) } }
                if id == nil { field("How many assessments", 90) { TextField("1", text: $count) } }
            }
            Toggle("Cap at 100% (untick only if bonus here should raise your final grade)", isOn: $cap)
                .toggleStyle(.checkbox).font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
        }
        .onAppear {
            if let id, let p = store.findComp(id)?.comp {
                name = p.name; weight = GradeFormat.num(p.weight * 100); best = p.method == "best_n"
                bestN = String(p.bestN ?? 1); cap = p.capAt100 != false
            }
        }
    }

    private func save() {
        let w = Double(weight.trimmingCharacters(in: .whitespaces))
        let n = Int(bestN.trimmingCharacters(in: .whitespaces))
        let method = best ? "best_n" : "avg"
        let e: String?
        if let id { e = store.updateComponent(id: id, name: name, weightPercent: w, method: method, bestN: n, capAt100: cap) }
        else {
            guard let c = Int(count.trimmingCharacters(in: .whitespaces)), (1...60).contains(c) else { error = "Enter how many assessments (1 to 60)."; return }
            e = store.addComponent(courseId: courseId, name: name, weightPercent: w, method: method, bestN: n, capAt100: cap, assessmentCount: c)
        }
        if let e { error = e } else { store.form = nil }
    }
}
