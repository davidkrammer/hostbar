import SwiftUI

struct ScheduleEditor: View {
    let project: Project
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(project.schedule) { window in
            ScheduleWindowRow(window: window) { updated in
                var p = project
                if let i = p.schedule.firstIndex(where: { $0.id == window.id }) { p.schedule[i] = updated }
                model.update(p)
            } onDelete: {
                var p = project
                p.schedule.removeAll { $0.id == window.id }
                if p.schedule.isEmpty {
                    p.usesSchedule = false
                    if p.mode == .schedule { p.mode = .on }
                }
                model.update(p)
            }
        }
        Button("Add Time Window", systemImage: "plus") {
            var p = project
            p.schedule.append(ScheduleWindow(weekdays: [1, 7], start: 9 * 60, end: 22 * 60))
            model.update(p)
        }
        .buttonStyle(.borderless)
    }
}

struct ScheduleWindowRow: View {
    let window: ScheduleWindow
    let onChange: (ScheduleWindow) -> Void
    let onDelete: () -> Void

    // Monday first.
    private let days: [(Int, String)] = [(2, "Mo"), (3, "Tu"), (4, "We"), (5, "Th"), (6, "Fr"), (7, "Sa"), (1, "Su")]

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(days, id: \.0) { day, label in
                    let on = window.weekdays.contains(day)
                    Button {
                        var w = window
                        if on { w.weekdays.remove(day) } else { w.weekdays.insert(day) }
                        if !w.weekdays.isEmpty { onChange(w) }
                    } label: {
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .frame(width: 28, height: 24)
                            .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            DatePicker("From", selection: time(\.start), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Text("–")
            DatePicker("To", selection: time(\.end), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Button("Delete", systemImage: "minus.circle.fill", action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .help("Remove this window")
        }
    }

    private func time(_ keyPath: WritableKeyPath<ScheduleWindow, Int>) -> Binding<Date> {
        Binding {
            Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(window[keyPath: keyPath] * 60))
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            var w = window
            w[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            onChange(w)
        }
    }
}

struct ProxyEditor: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @State private var rules: [ProxyRule] = []

    var body: some View {
        Group {
            ForEach($rules) { $rule in
                HStack {
                    TextField("Path", text: $rule.prefix, prompt: Text("/api"))
                        .labelsHidden()
                        .font(.body.monospaced())
                        .frame(width: 140)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("Target", text: $rule.target, prompt: Text("http://192.168.1.20:8080"))
                        .labelsHidden()
                        .font(.body.monospaced())
                    Button("Delete", systemImage: "minus.circle.fill") {
                        rules.removeAll { $0.id == rule.id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
            }
            HStack {
                Button("Add Route", systemImage: "plus") {
                    rules.append(ProxyRule(prefix: "", target: ""))
                }
                .buttonStyle(.borderless)
                Spacer()
                if cleaned != project.proxies {
                    Button("Revert") { rules = project.proxies }
                    Button("Apply") {
                        var p = project
                        p.proxies = cleaned
                        model.update(p)
                        rules = cleaned
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .onAppear { rules = project.proxies }
    }

    private var cleaned: [ProxyRule] {
        rules.filter { !$0.prefix.trimmingCharacters(in: .whitespaces).isEmpty && !$0.target.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
