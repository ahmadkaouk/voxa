import SwiftUI

private typealias GeneralSettingsState<Value> = SwiftUI.State<Value>

@MainActor
struct GeneralSettingsView: View {
    let permissions: Permissions
    var canRequestMicrophone = true
    var onRequestMicrophone: () async -> Void
    var onOpenSettings: (String) -> Void = Permissions.openSettings
    @GeneralSettingsState private var requestingMicrophone = false

    var body: some View {
        SettingsPage(title: "General", subtitle: "Manage the Mac permissions Voxa uses.") {
            SettingsCard(title: "Permissions", footer: footer) {
                permissionRow("Microphone", detail: "Record dictation and spoken practice.",
                    allowed: permissions.microphone == .authorized, actionTitle: microphoneActionTitle,
                    divider: false, action: openMicrophone)
                    .disabled(requestingMicrophone || (permissions.microphone == .notDetermined && !canRequestMicrophone))
                permissionRow("Accessibility", detail: "Paste into other apps and read nearby text when you enable it.",
                    allowed: permissions.accessibility, actionTitle: permissions.accessibility ? "Manage…" : "Open Settings…") {
                        onOpenSettings("Accessibility")
                    }
                permissionRow("Input Monitoring", detail: "Use keyboard shortcuts while you’re in other apps.",
                    allowed: permissions.inputMonitoring, actionTitle: permissions.inputMonitoring ? "Manage…" : "Open Settings…") {
                        onOpenSettings("ListenEvent")
                    }
            }
        }
    }

    private var footer: String {
        permissions.microphone == .restricted
            ? "Permission changes take effect when you return to Voxa. Microphone access is restricted by macOS. Your Mac’s administrator may need to enable it."
            : "Permission changes take effect when you return to Voxa."
    }

    private var microphoneActionTitle: String {
        if requestingMicrophone { return "Waiting…" }
        switch permissions.microphone {
        case .notDetermined: return "Allow…"
        case .authorized: return "Manage…"
        default: return "Open Settings…"
        }
    }

    private func openMicrophone() {
        guard permissions.microphone == .notDetermined else {
            onOpenSettings("Microphone")
            return
        }
        guard canRequestMicrophone, !requestingMicrophone else { return }
        requestingMicrophone = true
        Task {
            await onRequestMicrophone()
            requestingMicrophone = false
        }
    }

    private func permissionRow(_ title: String, detail: String, allowed: Bool, actionTitle: String,
                               divider: Bool = true, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, detail: detail, divider: divider) {
            HStack(spacing: 10) {
                SettingsStatus(text: allowed ? "Allowed" : "Not allowed", good: allowed)
                Button(actionTitle, action: action)
                    .buttonStyle(LookButtonStyle(kind: allowed ? .outline : .solid, height: 32)).fixedSize()
                    .accessibilityLabel("\(actionTitle) \(title) permission")
            }
        }
    }
}
