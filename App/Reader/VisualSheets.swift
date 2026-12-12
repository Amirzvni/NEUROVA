import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Edit one of CORTANA's visuals by hand (title, text, items). Saved as the student's own version (D66).
struct VisualEditSheet: View {
    let lessonId: String
    let visual: Visual
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var draft: Visual?
    @State private var columns = ""
    @State private var points: [String] = []
    @State private var error: String?

    private var isCallout: Bool { [.keyIdea, .examTip, .mistake].contains(visual.kind) }

    var body: some View {
        FormChrome(title: s("visual.editTitle"), error: error, destructiveTitle: s("visual.remove"),
                   onDestructive: remove, onSave: save) {
            if let binding = Binding($draft) {
                FieldLabel(text: s("visual.title"))
                TextField("", text: Binding(get: { binding.wrappedValue.title ?? "" }, set: { binding.wrappedValue.title = $0 }))
                    .textFieldStyle(.roundedBorder).nFont(.body)
                if isCallout {
                    FieldLabel(text: s("visual.text"))
                    editor(Binding(get: { binding.wrappedValue.text ?? "" }, set: { binding.wrappedValue.text = $0 }), height: 90)
                }
                if visual.kind == .formulaParts {
                    FieldLabel(text: s("visual.formula"))
                    TextField("", text: Binding(get: { binding.wrappedValue.latex ?? "" }, set: { binding.wrappedValue.latex = $0 }))
                        .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                        .environment(\.layoutDirection, .leftToRight)
                }
                if visual.kind == .compare {
                    FieldLabel(text: s("visual.columns"))
                    TextField(s("visual.columnsHint"), text: $columns).textFieldStyle(.roundedBorder).nFont(.body)
                }
                if visual.kind == .chart, let chart = binding.wrappedValue.chart {
                    FieldLabel(text: s("visual.points"))
                    ForEach(chart.series.indices, id: \.self) { i in
                        Text(chart.series[i].name).nFont(.caption).foregroundStyle(Palette.textSecondary)
                        TextField("0 1; 1 2; 2 4", text: $points[i]).textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced)).environment(\.layoutDirection, .leftToRight)
                    }
                }
                if !isCallout && visual.kind != .chart { itemsEditor(binding) }
            }
        }
        .frame(width: 600).background(Palette.background)
        .onAppear {
            draft = visual
            columns = (visual.columns ?? []).joined(separator: " | ")
            points = (visual.chart?.series ?? []).map { $0.points.map { "\(fmt($0[0])) \(fmt($0[1]))" }.joined(separator: "; ") }
        }
    }

    @ViewBuilder private func itemsEditor(_ binding: Binding<Visual>) -> some View {
        FieldLabel(text: s("visual.items"))
        ScrollView {
            VStack(spacing: Metrics.s) {
                ForEach(binding.wrappedValue.items.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: Metrics.s) {
                        if visual.kind == .formulaParts {
                            TextField("C", text: Binding(get: { binding.wrappedValue.items[i].latex ?? "" },
                                                         set: { binding.wrappedValue.items[i].latex = $0 }))
                                .textFieldStyle(.roundedBorder).frame(width: 70).environment(\.layoutDirection, .leftToRight)
                        }
                        TextField(s("visual.label"), text: binding.items[i].label).textFieldStyle(.roundedBorder)
                        if visual.kind == .compare {
                            TextField(s("visual.values"), text: Binding(
                                get: { (binding.wrappedValue.items[i].values ?? []).joined(separator: " | ") },
                                set: { binding.wrappedValue.items[i].values = $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } }))
                                .textFieldStyle(.roundedBorder)
                        } else if visual.kind != .formulaParts {
                            TextField(s("visual.detail"), text: Binding(get: { binding.wrappedValue.items[i].detail ?? "" },
                                                                         set: { binding.wrappedValue.items[i].detail = $0.isEmpty ? nil : $0 }))
                                .textFieldStyle(.roundedBorder)
                        }
                        Button { binding.wrappedValue.items.remove(at: i) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(Palette.coral).accessibilityLabel(s("visual.removeItem"))
                    }
                }
            }
        }
        .frame(maxHeight: 260)
        Button { binding.wrappedValue.items.append(VisualItem(label: "")) } label: { Label(s("visual.addItem"), systemImage: "plus.circle.fill") }
            .buttonStyle(.borderless).disabled(binding.wrappedValue.items.count >= 8)
    }

    private func editor(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text).nFont(.body).frame(minHeight: height)
            .scrollContentBackground(.hidden).padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
    }

    private func fmt(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }

    private func save() {
        guard var v = draft else { return }
        if visual.kind == .compare {
            v.columns = columns.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if visual.kind == .chart, var chart = v.chart {
            for i in chart.series.indices where i < points.count {
                chart.series[i].points = points[i].split(separator: ";").compactMap { pair in
                    let n = pair.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
                    return n.count == 2 ? n : nil
                }
            }
            v.chart = chart
        }
        v.items = v.items.filter { !$0.label.trimmingCharacters(in: .whitespaces).isEmpty }
        // The same rules as CORTANA's own visuals: the reader must be able to draw it.
        guard let clean = DesignValidator.clean(v) else { error = s("visual.invalid"); return }
        do { try model.lessonContent?.updateVisual(lessonId: lessonId, clean, removing: visual.id); dismiss() }
        catch { self.error = s("error.saveFailed") }
    }

    private func remove() {
        do { try model.lessonContent?.updateVisual(lessonId: lessonId, nil, removing: visual.id); dismiss() }
        catch { self.error = s("error.saveFailed") }
    }
}

/// Tell CORTANA what's wrong with one of her visuals; she redoes it from the current notes (D66).
struct VisualFixSheet: View {
    let lessonId: String
    let visual: Visual
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        FormChrome(title: s("visual.fixTitle"), error: error, saveTitle: s("visual.fixSend"), onSave: send) {
            Text(s("visual.fixBody")).nFont(.callout).foregroundStyle(Palette.textSecondary)
            TextEditor(text: $note).nFont(.body).frame(minHeight: 110)
                .scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            if !model.isOnShift {
                Label(s("visual.fixOffShift"), systemImage: "moon.zzz.fill").nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(width: 520).background(Palette.background)
    }

    private func send() {
        guard let pipeline = model.pipeline else { error = s("error.saveFailed"); return }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do { try await pipeline.requestVisualFix(lessonId: lessonId, visualId: visual.id, note: text); dismiss() }
            catch { self.error = s("error.saveFailed") }
        }
    }
}
