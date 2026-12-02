import InterviewCore
import SwiftUI

struct ScreenSharingView: View {
    @Environment(AppModel.self) private var model
    @State private var checked: Set<Int> = []

    private let checklist = [
        "Confirm that AI assistance is permitted for this session (mock interview, practice, or explicitly allowed).",
        "In your meeting app, choose “Share window” (or “Share application”) and pick only the mock-interview window. Do not choose “Entire screen” or a whole display.",
        "Keep the AI Interview Assistant main window and floating panel outside the shared window.",
        "Run the manual preview test below before the session starts.",
        "Close or hide the assistant before switching to full-display sharing.",
        "Remember the panel floats above other windows; it can appear in screenshots and recordings of your display.",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("How this works", systemImage: "rectangle.on.rectangle").font(.headline)
                        Text("The assistant runs in its own windows. When a screen-sharing app shares a single window, other windows (including this app) are normally not included. That is the only mechanism this app relies on.")
                        Text("**This app is not invisible.** If you share your entire display, record your screen, or take a screenshot, the assistant can be captured. What viewers see depends on the capture app, its settings and your macOS version. The app does not use, and will not add, any technique to hide from capture, disguise itself, or bypass monitoring or recording.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Screen-sharing checklist").font(.headline)
                    ForEach(Array(checklist.enumerated()), id: \.offset) { index, item in
                        Toggle(isOn: Binding(
                            get: { checked.contains(index) },
                            set: { if $0 { checked.insert(index) } else { checked.remove(index) } }
                        )) {
                            Text(item).fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.checkbox)
                    }
                    if checked.count == checklist.count {
                        Label("Checklist complete", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Manual preview test").font(.headline)
                    Text("Do this with a second device or a trusted test call before each real session, because behaviour differs between apps and macOS versions.")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        step(1, "Open the floating panel (button below) and place it over or near the mock-interview window.")
                        step(2, "Start a test meeting with yourself (second device, or a meeting app's preview) and share only the mock-interview window.")
                        step(3, "On the receiving side, check whether the panel or main window appears. Move the panel on top of the shared window and check again.")
                        step(4, "Now switch to sharing the entire display and confirm that the panel IS visible. This is expected.")
                        step(5, "Optional: record your screen with QuickTime Player (File › New Screen Recording) or press ⇧⌘5 to see what a full-display capture includes.")
                        step(6, "If anything you did not intend to share is visible, change the share mode or close the assistant.")
                    }
                    HStack {
                        Button(model.isPanelVisible ? "Hide floating panel" : "Show floating panel") { model.togglePanel() }
                        Button("Open Screen Recording settings") { PermissionInfo.openSettings("Privacy_ScreenCapture") }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Known limitations").font(.headline)
                    bullet("Floating windows can be captured by full-display sharing, screenshots and recordings.")
                    bullet("Some meeting apps include overlapping windows, or show a full-display preview, even in window-sharing mode.")
                    bullet("macOS shows its own microphone and screen-recording indicators while this app captures audio; the app does not hide them.")
                    bullet("Window-only sharing behaviour can change with app or macOS updates. Repeat the preview test after updating.")
                }
            }
            .padding()
            .frame(maxWidth: 760, alignment: .leading)
        }
        .navigationTitle("Screen Sharing")
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n).").bold().frame(width: 20, alignment: .trailing)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
