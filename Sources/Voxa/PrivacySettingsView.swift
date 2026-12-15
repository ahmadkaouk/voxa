import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings that need more room than the menu bar's quick controls.
struct PrivacySettingsView: View {
    let excludedApps: [ContextExcludedApp]
    var transcriptionModel: ModelOption = .gptTranscribe
    var feedbackService: FeedbackService = .openAI
    var canEdit = true
    var onExclude: (ContextExcludedApp) -> Void
    var onAllow: (String) -> Void

    var body: some View {
        SettingsPage(title: "Privacy", subtitle: "Control nearby-text access and see how your data is handled.") {
            SettingsCard(title: "Excluded apps",
                         footer: "Voxa skips nearby text from these apps and from password fields. Turn nearby text on or off under Coach in the menu bar.") {
                if excludedApps.isEmpty {
                    Text("No apps excluded").font(Look.text(14)).foregroundStyle(Look.secondary).padding(.vertical, 13)
                } else {
                    ForEach(Array(excludedApps.enumerated()), id: \.element.id) { index, app in
                        SettingsRow(title: app.name, divider: index > 0) {
                            Button { onAllow(app.bundleID) } label: { Image(systemName: "minus") }
                                .buttonStyle(FeedbackIconButtonStyle(size: 28, fill: Look.inset))
                                .accessibilityLabel("Allow nearby text from \(app.name)")
                                .help("Remove \(app.name) from exclusions")
                        }
                    }
                }
                HStack {
                    Button(action: chooseApp) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                            Text("Add app…")
                        }
                    }
                    .buttonStyle(LookButtonStyle(kind: .outline, height: 32))
                    Spacer()
                }
                .padding(.vertical, 13)
                .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
            }
            .disabled(!canEdit)

            SettingsCard(title: "Data and privacy") {
                detail("Sent to \(transcriptionModel.provider.name)", transcriptionModel.isLive
                    ? "Audio for transcription, while you speak. If the live connection drops, the recording is sent again when you stop. Nothing else."
                    : "Audio for transcription. Nothing else.", divider: false)
                detail("Sent to \(feedbackService.keyProvider.name)", "With English feedback on: your dictation and optional nearby text, for your review. No screenshots. Coaching uses additional API requests.")
                detail("Fix mistakes while you speak", "When on: each sentence, with the two before it, is sent to \(feedbackService.keyProvider.name) as you finish it. Off until you turn it on in the menu bar.")
                detail("Say it again", "Both attempts and the fixes are sent to compare them. Nothing is pasted or saved.")
                detail("Practice", "The habit, its short examples and your answer are sent for checking. Spoken answers also use transcription.")
                detail("Stored on this Mac", "Your habits with a few short corrected excerpts each, and counts for each reviewed dictation. Full dictations, captured context, second tries, practice answers and audio aren’t saved.")
                detail("Your habits", "Found in your own dictation. Their names and rules, not their examples, go with later feedback requests. Clear them in the Coach window.")
                Link(destination: URL(string: "https://developers.openai.com/api/docs/guides/your-data")!) {
                    HStack(spacing: 5) {
                        Text("OpenAI data retention details")
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                    }
                    .font(Look.text(13, .semibold)).foregroundStyle(Look.ink)
                }
                .padding(.vertical, 13)
                .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
            }
        }
    }

    private func detail(_ title: String, _ text: String, divider: Bool = true) -> some View {
        SettingsRow(title: title, detail: text, divider: divider) { EmptyView() }
    }

    @MainActor private func chooseApp() {
        let panel = NSOpenPanel()
        panel.title = "Exclude an app from automatic context"
        panel.prompt = "Exclude"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                onExclude(.init(bundleID: id, name: name))
            }
        }
    }
}
