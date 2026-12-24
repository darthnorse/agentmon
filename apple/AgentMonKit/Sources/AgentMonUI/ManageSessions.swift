import AgentMonCore
import SwiftUI

/// What the user is doing to a session, from whichever menu they chose it.
@MainActor @Observable final class SessionManager {
    enum Editing: Identifiable {
        case new
        case rename(SessionRow)

        var id: SessionRow.ID? {
            if case .rename(let row) = self { row.id } else { nil }
        }
    }

    var editing: Editing?
    var created: SessionKey?
    var killing: SessionRow?
    var failure: String?
}

extension View {
    func managesSessions(_ manager: SessionManager, in app: AppModel) -> some View {
        modifier(ManagesSessions(manager: manager, app: app))
    }
}

private struct ManagesSessions: ViewModifier {
    @Bindable var manager: SessionManager
    let app: AppModel
    @Environment(InputRouter.self) private var router

    func body(content: Content) -> some View {
        content
            .sheet(item: $manager.editing, onDismiss: formClosed) { SessionForm(app: app, manager: manager, editing: $0) }
            .alert(
                "Kill \(manager.killing?.session.name ?? "")?",
                isPresented: Binding(showing: $manager.killing),
                presenting: manager.killing
            ) { row in
                Button("Kill", role: .destructive) { kill(row) }
                Button("Cancel", role: .cancel) {}
            } message: { row in
                Text("This ends the session on \(row.server.name) for everyone.")
            }
            .alert(
                "The session is still running",
                isPresented: Binding(showing: $manager.failure),
                presenting: manager.failure
            ) { _ in
                Button("OK") {}
            } message: {
                Text($0)
            }
    }

    /// Not while the form is still in front: a window can't get the keyboard then, and
    /// the system gives it back to the one that had it.
    private func formClosed() {
        guard let key = manager.created else { return router.focusActive() }
        manager.created = nil
        Task { await app.open(key) }
    }

    private func kill(_ row: SessionRow) {
        Task {
            do { try await app.kill(row) } catch { manager.failure = error.localizedDescription }
        }
    }
}

extension View {
    /// The menu of an open session: on its tile's header or its tab.
    func openSessionMenu<Actions: View>(
        _ workspace: Workspace, _ ref: PaneRef, @ViewBuilder actions: () -> Actions
    ) -> some View {
        modifier(OpenSessionMenu(workspace: workspace, ref: ref, actions: actions()))
    }
}

private struct OpenSessionMenu<Actions: View>: ViewModifier {
    let workspace: Workspace
    let ref: PaneRef
    let actions: Actions
    @State private var source: FileSource?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if workspace.terminal(for: ref) != nil {
                    FileMenu { workspace.activate(ref); source = $0 } label: { Label("Send a file", systemImage: "paperclip") }
                }
                actions
            }
            .picksFiles(from: $source) { workspace.attach($0, to: ref) }
    }
}

struct SessionActions: View {
    let row: SessionRow
    @Environment(SessionManager.self) private var manager

    var body: some View {
        Button("Rename", systemImage: "pencil") { manager.editing = .rename(row) }
        Button("Kill", systemImage: "xmark.octagon", role: .destructive) { manager.killing = row }
    }
}

struct NewSessionButton: View {
    @Environment(SessionManager.self) private var manager

    var body: some View {
        Button { manager.editing = .new } label: { Image(systemName: "plus") }
            .buttonStyle(RoundButtonStyle())
            .accessibilityLabel("New session")
    }
}

private struct SessionForm: View {
    let app: AppModel
    let manager: SessionManager
    let editing: SessionManager.Editing
    @State private var serverID = ""
    @State private var name = ""
    @State private var folder = ""
    @State private var command = ""
    @State private var form = FormState()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FormPage(title: title, form: form) {
            if isNew {
                Picker("Server", selection: $serverID) {
                    ForEach(app.fleet?.servers ?? []) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            TextField("Name", text: $name).plainText().accessibilityIdentifier("name")
            if isNew {
                TextField("Folder (optional)", text: $folder).plainText().accessibilityIdentifier("folder")
                TextField("Command (optional)", text: $command).plainText().accessibilityIdentifier("command")
            }
        } action: {
            if !name.isEmpty, !isValidSessionName(name) {
                Text("Letters, digits, “_” and “-” only; must start with a letter or digit (max 64).")
                    .font(.callout)
                    .foregroundStyle(Palette.secondaryText)
            }
            Button(isNew ? "Create" : "Rename", action: submit).disabled(!isComplete)
            Button { dismiss() } label: {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .onSubmit(submit)
        .onAppear {
            serverID = app.fleet?.servers.first?.id ?? ""
            if case .rename(let row) = editing { name = row.session.name }
        }
        .interactiveDismissDisabled(form.isBusy)
        .sheetSize()
        .preferredColorScheme(.dark)
    }

    private var isNew: Bool { if case .new = editing { true } else { false } }
    private var isComplete: Bool {
        guard isValidSessionName(name) else { return false }
        if case .rename(let row) = editing { return name != row.session.name }
        return !serverID.isEmpty
    }
    private var title: String {
        if case .rename(let row) = editing { "Rename \(row.session.name)" } else { "New session" }
    }

    private func submit() {
        guard isComplete else { return }
        form.run {
            switch editing {
            case .new:
                manager.created = try await app.createSession(
                    serverID: serverID, name: name, folder: folder, command: command)
            case .rename(let row): try await app.rename(row.key, to: name)
            }
            dismiss()
        }
    }
}
