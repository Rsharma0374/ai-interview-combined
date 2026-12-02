import InterviewCore
import SwiftUI

struct ScreenQuestionsView: View {
    @Environment(AppModel.self) private var model
    @State private var showRegionPicker = false
    @State private var showScreenshotConsent = false

    var body: some View {
        @Bindable var screen = model.screen
        @Bindable var settings = model.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Reads text from a window, display or region you choose, using on-device OCR (Apple Vision), and finds likely questions. The assistant's own windows are always excluded from capture. Screenshots are never saved.")
                    .foregroundStyle(.secondary)

                MockProviderBanner()

                if let error = screen.errorMessage {
                    ErrorBanner(message: error) { screen.errorMessage = nil }
                }

                GroupBox("1. What to read") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Picker("Window or display", selection: $screen.selectedTargetID) {
                                Text("Choose…").tag(String?.none)
                                ForEach(screen.targets) { target in
                                    Label(target.title, systemImage: target.isDisplay ? "display" : "macwindow").tag(Optional(target.id))
                                }
                            }
                            .disabled(screen.isMonitoring)
                            Button {
                                Task { await screen.refreshTargets() }
                            } label: {
                                if screen.isLoadingTargets { ProgressView().controlSize(.small) } else { Label("Refresh", systemImage: "arrow.clockwise") }
                            }
                        }
                        HStack {
                            if let region = screen.region {
                                Label("Region: \(Int(region.width * 100))% × \(Int(region.height * 100))% of the target", systemImage: "crop")
                                Button("Clear region") { screen.region = nil }.disabled(screen.isMonitoring)
                            } else {
                                Label("Whole target", systemImage: "rectangle")
                            }
                            Spacer()
                            Button("Select region…") {
                                showRegionPicker = true
                                Task { await screen.loadPreview() }
                            }
                            .disabled(screen.selectedTarget == nil || screen.isMonitoring)
                        }
                        .font(.callout)
                        Text(SCScreenCaptureService.hasPermission
                             ? "Windows of this app are never listed, and display captures exclude this app."
                             : "Needs Screen Recording permission. Click Refresh to request it; macOS may require relaunching the app afterwards.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(4)
                }

                GroupBox("2. Capture") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                Task { await screen.captureOnce() }
                            } label: {
                                Label("Capture Once", systemImage: "camera.viewfinder")
                            }
                            .disabled(screen.selectedTarget == nil || screen.isCapturing)

                            if screen.isMonitoring {
                                Button(role: .destructive) { screen.stopMonitoring() } label: {
                                    Label("Stop Monitoring", systemImage: "stop.fill")
                                }
                            } else {
                                Button { screen.startMonitoring() } label: {
                                    Label("Start Automatic Monitoring", systemImage: "record.circle")
                                }
                                .disabled(screen.selectedTarget == nil)
                            }
                            if screen.isCapturing { ProgressView().controlSize(.small) }
                            Spacer()
                            CaptureIndicator()
                        }
                        HStack {
                            Stepper("Interval: \(Int(settings.screenCaptureInterval)) s", value: $settings.screenCaptureInterval, in: 2...120, step: 1)
                                .disabled(screen.isMonitoring)
                            Stepper("Cooldown: \(Int(settings.screenCooldown)) s", value: $settings.screenCooldown, in: 0...300, step: 5)
                        }
                        Picker("Detected questions", selection: $settings.screenAnswerMode) {
                            ForEach(AnswerMode.allCases) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 420)
                        Text("Auto-answer only fires when exactly one question is found; ambiguous captures always go to the review list. Monitoring skips unchanged text, waits for changed text to settle for one interval, and observes the cooldown.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let status = screen.statusMessage {
                            Label(status, systemImage: "info.circle").font(.callout)
                        }
                    }
                    .padding(4)
                }

                GroupBox("3. What is sent to the AI provider") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Send a screenshot with the question (image-capable models only)", isOn: Binding(
                            get: { settings.allowScreenshotUpload },
                            set: { if $0 { showScreenshotConsent = true } else { settings.allowScreenshotUpload = false } }
                        ))
                        .disabled(!settings.currentModelSupportsImages && !settings.allowScreenshotUpload)
                        Text(settings.currentModelSupportsImages
                             ? "Off by default. When off, only the extracted question text is sent."
                             : "\(settings.providerStatusText) does not accept images, so only the extracted text is sent.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(4)
                }

                PendingQuestionsList(sourceFilter: .screen)

                if !screen.lastRecognizedText.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            if let at = screen.lastCaptureAt {
                                Text("Captured \(at.formatted(date: .omitted, time: .standard)) · \(screen.lastCandidates.count) possible question(s)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text(screen.lastRecognizedText)
                                .font(.system(size: model.settings.fontSize - 1).monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Select text above and type it into Live Session if the right question was not detected.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(4)
                    } label: {
                        Text("Recognized text (not saved)")
                    }
                }
            }
            .padding()
            .frame(maxWidth: 860, alignment: .leading)
        }
        .navigationTitle("Screen Questions")
        // Only list targets automatically when permission already exists; otherwise the system
        // prompt appears only after the user clicks Refresh.
        .task { if screen.targets.isEmpty && SCScreenCaptureService.hasPermission { await screen.refreshTargets() } }
        .sheet(isPresented: $showRegionPicker, onDismiss: { screen.clearPreview() }) {
            RegionPickerSheet()
        }
        .alert("Send screenshots to \(settings.provider.shortName)?", isPresented: $showScreenshotConsent) {
            Button("Allow") { settings.allowScreenshotUpload = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A JPEG of the captured window, display or region will be sent to \(settings.providerStatusText) with each screen question. It may include anything visible in that area. Screenshots are kept in memory only and never saved.")
        }
    }
}

/// Lets the user drag a rectangle on a one-off preview of the selected target.
struct RegionPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var dragStart: CGPoint?
    @State private var selection: CGRect?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drag to select the area that contains the questions").font(.headline)
            GeometryReader { geometry in
                if let image = model.screen.previewImage {
                    let fitted = fit(CGSize(width: image.width, height: image.height), in: geometry.size)
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: fitted.width, height: fitted.height)
                        if let selection {
                            Rectangle()
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .background(Color.accentColor.opacity(0.15))
                                .frame(width: selection.width * fitted.width, height: selection.height * fitted.height)
                                .offset(x: selection.minX * fitted.width, y: selection.minY * fitted.height)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                        let start = dragStart ?? value.startLocation
                        dragStart = start
                        let rect = CGRect(x: min(start.x, value.location.x), y: min(start.y, value.location.y),
                                          width: abs(value.location.x - start.x), height: abs(value.location.y - start.y))
                            .intersection(CGRect(origin: .zero, size: fitted))
                        selection = CGRect(x: rect.minX / fitted.width, y: rect.minY / fitted.height,
                                           width: rect.width / fitted.width, height: rect.height / fitted.height)
                    }.onEnded { _ in dragStart = nil })
                } else {
                    VStack {
                        ProgressView()
                        Text("Capturing a preview…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 360)
            Text("The preview stays in memory only and is discarded when this sheet closes.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use region") {
                    model.screen.region = selection
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((selection?.width ?? 0) < 0.02 || (selection?.height ?? 0) < 0.02)
            }
        }
        .padding(20)
        .frame(width: 760, height: 560)
    }

    private func fit(_ size: CGSize, in bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
