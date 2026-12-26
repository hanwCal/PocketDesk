import SwiftUI

struct MagicKeyboardSettings: View {
    @Binding var macGestures: Bool
    @Binding var swapCommandOption: Bool
    @Binding var optionShortcuts: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $macGestures) {
                        Label("Mac gestures", systemImage: "hand.draw")
                    }
                    if macGestures {
                        hint("arrow.left.and.right", "Switch desktops",
                             "Swipe sideways with two fingers over the Mac. Swipe up or down to scroll.")
                        hint("magnifyingglass", "Open Mac Spotlight",
                             "Tap and release Command twice quickly.")
                    }
                    hint("cursorarrow.motionlines", "Drag on the Mac",
                         "Press the trackpad and move the pointer. Release to drop.")
                } footer: {
                    Text("iPadOS keeps three- and four-finger trackpad gestures for itself. Turn off Mac gestures to scroll horizontally with two fingers.")
                }
                Section {
                    Toggle(isOn: $optionShortcuts) {
                        Label("Use Option shortcuts", systemImage: "option")
                    }
                    .disabled(swapCommandOption)
                } footer: {
                    Text(swapCommandOption
                         ? "Swapped keys take precedence over Option shortcuts."
                         : "Press ⌥ Space for Mac Spotlight and ⌥ Tab to switch Mac apps. iPadOS normally uses ⌘ Space and ⌘ Tab.")
                }
                Section {
                    DisclosureGroup {
                        Text("This changes the keys in every iPad app. Skip this step if you prefer to keep your usual iPad shortcuts.")
                        Text("1. In iPad Settings → General → Keyboard → Hardware Keyboard → Modifier Keys, set Command to Option and Option to Command.")
                        Text("2. Turn on the switch below. PocketDesk reverses that swap when sending keys to the Mac, so you can use the physical ⌘ Space and ⌘ Tab keys.")
                        Text("To undo, turn off this switch and restore the two keys in iPad Settings.")
                    } label: {
                        Label("Use physical ⌘ Space and ⌘ Tab", systemImage: "command")
                    }
                    Toggle("I swapped Command and Option in iPad Settings", isOn: $swapCommandOption)
                } header: {
                    Text("Optional key swap")
                } footer: {
                    Text("PocketDesk can only remap shortcuts that iPadOS delivers to the app.")
                }
            }
            .navigationTitle("Magic Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func hint(_ symbol: String, _ name: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.medium))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: symbol) }
        .padding(.vertical, 3)
    }
}
