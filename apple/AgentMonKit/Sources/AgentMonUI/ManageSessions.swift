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

struct SessionForm: View {
    let app: AppModel
    let manager: SessionManager
    let editing: SessionManager.Editing
    let servers: [ServerSummary]
    @State private var name: String
    @State private var new: NewSession
    @State private var form = FormState()
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, manager: SessionManager, editing: SessionManager.Editing, servers: [ServerSummary]? = nil) {
        let servers = servers ?? app.fleet?.servers ?? []
        self.app = app
        self.manager = manager
        self.editing = editing
        self.servers = servers
        name = if case .rename(let row) = editing { row.session.name } else { "" }
        new = NewSession(on: servers.first, settings: app.settings)
    }

    var body: some View {
        FormPage(title: title, form: form) {
            if isNew {
                Picker("Server", selection: server) {
                    ForEach(servers) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !new.programs.isEmpty {
                    Picker("Kind", selection: $new.agent) {
                        ForEach(new.programs, id: \.self) { Text($0.name).tag(Provider?.some($0)) }
                        Text("Terminal").tag(Provider?.none)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if new.agent != nil {
                    LabeledContent("Permissions") {
                        Picker("Permissions", selection: $new.skipsChecks) {
                            Text("Skips all checks").tag(true)
                            Text("As set on the host").tag(false)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            TextField("Name", text: $name).plainText().accessibilityIdentifier("name")
            if isNew {
                TextField("Folder (optional)", text: $new.folder).plainText().accessibilityIdentifier("folder")
                if new.agent == nil {
                    TextField("Command (optional)", text: $new.command).plainText().accessibilityIdentifier("command")
                }
            }
        } action: {
            if !name.isEmpty, !isValidSessionName(name) {
                Text("Letters, digits, “_” and “-” only; must start with a letter or digit (max 64).")
                    .font(.callout)
                    .foregroundStyle(Palette.secondaryText)
            }
            if isNew, let note = new.note {
                Text(note).font(.callout).foregroundStyle(Palette.secondaryText)
            }
            Button(isNew ? "Create" : "Rename", action: submit).disabled(!isComplete)
            Button { dismiss() } label: {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .onSubmit(submit)
        .interactiveDismissDisabled(form.isBusy)
        .sheetSize(macHeight: isNew ? 620 : 440)
        .preferredColorScheme(.dark)
    }

    private var isNew: Bool { if case .new = editing { true } else { false } }
    private var isComplete: Bool {
        guard isValidSessionName(name) else { return false }
        if case .rename(let row) = editing { return name != row.session.name }
        return new.server != nil
    }
    private var server: Binding<String> {
        Binding { new.server?.id ?? "" } set: { id in new.server = servers.first { $0.id == id } }
    }
    private var title: String {
        if case .rename(let row) = editing { "Rename \(row.session.name)" } else { "New session" }
    }

    private func submit() {
        guard isComplete else { return }
        form.run {
            switch editing {
            case .new:
                manager.created = try await app.createSession(name: name, as: new)
            case .rename(let row): try await app.rename(row.key, to: name)
            }
            dismiss()
        }
    }
}
