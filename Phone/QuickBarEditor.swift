import SwiftUI

struct QuickBarEditor: View {
    @Binding var bar: QuickBarPreferences
    @Environment(\.dismiss) private var dismiss
    private let mint = Color(red: 0.48, green: 0.89, blue: 0.86)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $bar.pinApps) {
                        Label("Pin app icons", systemImage: "pin")
                    }
                    .onChange(of: bar.pinApps) { _, pinned in
                        if pinned { bar.collapsed = false }
                    }
                    Toggle(isOn: $bar.showCurrentApp) {
                        Label("Current app", systemImage: "square.grid.2x2")
                    }
                    Toggle(isOn: $bar.showDisconnect) {
                        Label("Disconnect button", systemImage: "power")
                    }
                } footer: {
                    Text(bar.pinApps
                        ? "App icons stay on the quick bar when you hide the keyboard. Use the chevron to collapse or expand them."
                        : "App icons appear in a separate row with the touch keyboard.")
                }

                Section {
                    if bar.actions.isEmpty {
                        Text("Choose actions below to pin them.").foregroundStyle(.secondary)
                    }
                    ForEach(bar.actions) { item in
                        row(item, pinned: true)
                    }
                    .onMove { from, to in bar.actions.move(fromOffsets: from, toOffset: to) }
                } header: {
                    Text("Pinned actions")
                } footer: {
                    Text("Drag to reorder. Swipe along the quick bar for more actions when space is limited. Unavailable actions stay hidden.")
                }

                let remaining = QuickAction.allCases.filter { !bar.actions.contains($0) }
                if !remaining.isEmpty {
                    Section("More actions") {
                        ForEach(remaining) { item in row(item, pinned: false) }
                    }
                }
                Section {
                    Button("Restore defaults") {
                        bar = QuickBarPreferences(pinApps: UIDevice.current.userInterfaceIdiom == .pad)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Quick Bar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(mint)
    }

    private func row(_ item: QuickAction, pinned: Bool) -> some View {
        let label = item.label
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                if pinned {
                    bar.actions.removeAll { $0 == item }
                } else if !bar.actions.contains(item) {
                    bar.actions.append(item)
                }
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: pinned ? "minus.circle.fill" : "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(pinned ? Color.red : mint)
                Image(systemName: label.symbol).frame(width: 24).foregroundStyle(.secondary)
                Text(label.title).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((pinned ? "Remove " : "Pin ") + label.title)
    }
}
