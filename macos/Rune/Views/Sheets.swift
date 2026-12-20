import SwiftUI

/// Reply to a waiting session without switching to it.
struct ReplySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: AppModel.ReplyTarget
    @State private var text = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Swatch(project: target.projectPath, size: 10)
                Text("Reply to “\(target.title)”").font(.headline).lineLimit(1).truncationMode(.middle)
            }
            Text("Sends your message into this session. ↩ sends, ⇧↩ adds a new line.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body)
                .focused($focused)
                .frame(minHeight: 90, maxHeight: 220)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    send()
                    return .handled
                }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                if !model.config.playbooks.isEmpty {
                    Menu("Insert Playbook") {
                        ForEach(model.config.playbooks) { pb in
                            Button(pb.name) { text = pb.prompt }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send") { send() }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { focused = true }
    }

    func send() {
        if model.sendReply(target.id, text: text) {
            dismiss()
        } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        } else if model.session(target.id)?.screenPrompt != nil {
            error = "This session is showing a permission prompt — answer it first."
        } else {
            error = "Couldn’t deliver: the session isn’t running Claude right now."
        }
    }
}

/// How rune starts Claude for one project.
struct LaunchSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let path: String

    var body: some View {
        let preset = model.config.preset(for: path)
        let modelBinding = Binding<String>(
            get: { preset.model ?? "" },
            set: { var p = preset; p.model = $0.isEmpty ? nil : $0; model.setPreset(p, for: path) })
        let permBinding = Binding<String>(
            get: { preset.permissionMode ?? "" },
            set: { var p = preset; p.permissionMode = $0.isEmpty ? nil : $0; model.setPreset(p, for: path) })

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Swatch(project: path, size: 14)
                VStack(alignment: .leading) {
                    Text("Launch Settings — \(projectName(path))").font(.headline)
                    Text("How rune starts Claude for this project. Applies to sessions you open from now on.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Form {
                Picker("Model", selection: modelBinding) {
                    Text("Use default").tag("")
                    Divider()
                    Text("Opus — smartest").tag("opus")
                    Text("Sonnet — faster").tag("sonnet")
                    Text("Haiku — fastest").tag("haiku")
                    Text("Fable").tag("fable")
                }
                Picker("Permissions", selection: permBinding) {
                    Text("Ask before changes").tag("")
                    Divider()
                    Text("Accept edits automatically").tag("acceptEdits")
                    Text("Plan first (no changes)").tag("plan")
                    Text("Bypass all checks — skips every prompt").tag("bypassPermissions")
                }
                if preset.permissionMode == "bypassPermissions" {
                    Label("Claude will run commands and edit files without asking.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
