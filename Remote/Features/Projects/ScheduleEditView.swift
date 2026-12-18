import SwiftUI

/// Edit a project's weekly time windows.
struct ScheduleEditView: View {
    let project: RemoteProject
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var windows: [EditableWindow] = []
    @State private var saving = false

    struct EditableWindow: Identifiable {
        var id = UUID()
        var days: Set<String>
        var start: Date
        var end: Date
    }

    var body: some View {
        List {
            ForEach($windows) { $window in
                Section {
                    HStack(spacing: 5) {
                        ForEach(ScheduleText.order, id: \.self) { day in
                            let on = window.days.contains(day)
                            Button {
                                if on, window.days.count > 1 { window.days.remove(day) } else { window.days.insert(day) }
                            } label: {
                                Text(ScheduleText.short[day] ?? day)
                                    .font(.footnote.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .foregroundStyle(on ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    DatePicker("From", selection: $window.start, displayedComponents: .hourAndMinute)
                    DatePicker("To", selection: $window.end, displayedComponents: .hourAndMinute)
                    Button(role: .destructive) {
                        windows.removeAll { $0.id == window.id }
                    } label: {
                        DestructiveLabel(title: "Remove Time Window", systemImage: "minus.circle")
                    }
                }
            }
            Section {
                Button {
                    windows.append(EditableWindow(days: ["sat", "sun"], start: Self.date("09:00"), end: Self.date("22:00")))
                } label: {
                    Label("Add Time Window", systemImage: "plus")
                }
            } footer: {
                Text("A window that ends before it starts runs past midnight. The same start and end time means the whole day.")
            }
        }
        .softScrollEdges()
        .navigationTitle("Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saving = true
                    Task {
                        await store.setSchedule(project, windows.map {
                            RemoteProject.Window(days: ScheduleText.order.filter($0.days.contains), start: Self.text($0.start), end: Self.text($0.end))
                        })
                        saving = false
                        dismiss()
                    }
                }
                .disabled(saving)
            }
        }
        .onAppear {
            windows = project.windows.map { EditableWindow(days: Set($0.days), start: Self.date($0.start), end: Self.date($0.end)) }
        }
    }

    private static func date(_ text: String) -> Date {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        let minutes = parts.count == 2 ? parts[0] * 60 + parts[1] : 0
        return Calendar.current.startOfDay(for: .now).addingTimeInterval(TimeInterval(min(minutes, 24 * 60 - 1) * 60))
    }

    private static func text(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
