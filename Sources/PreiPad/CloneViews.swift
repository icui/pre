#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
#if canImport(PreGit)
import PreGit
#endif

/// Clones an HTTPS or SSH repository into a new project in On My iPad › Pre with embedded Git.
struct CloneRepositoryView: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.dismiss) private var dismiss
    let opened: (Identity<Workspace>) -> Void

    @EnvironmentObject private var hosts: HostsModel
    @State private var fromHost = false
    @State private var url = UserDefaults.standard.string(forKey: "PreiPadCloneURL") ?? ""
    @State private var branch: String?
    @State private var name = ""
    @State private var nameEdited = false
    @State private var user = ""
    @State private var secret = ""
    @State private var isCloning = false
    @State private var error: String?
    @State private var signInNote: String?
    @State private var serverRequest: GitServerRequest?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Source", selection: $fromHost) {
                    Text("URL").tag(false)
                    Text("Copy from Host").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                if fromHost {
                    #if canImport(PreGit)
                    HostCloneFields(hosts: hosts, preferred: model.runHost?.id, busy: $isCloning, parent: model.library.documents) { bundle, folder, branch in
                        try await Task.detached { try GitRepository.cloneBundle(bundle, into: folder, branch: branch) }.value
                    } opened: { cloned, host in
                        model.refreshProjects()
                        if let project = model.library.projects.first(where: { $0.location == .appManaged(name: cloned.lastPathComponent) }) {
                            model.select(project.id)
                            if let host { model.chooseRunHost(host) }
                            opened(project.id)
                        }
                        dismiss()
                    }
                    .listRowBackground(PaneColors.cardBackground)
                    #endif
                } else {
                    Section {
                        TextField("https://github.com/owner/repository.git", text: $url)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: url) { _, value in branch = nil; if !nameEdited { name = Self.folderName(value) } }
                            .accessibilityIdentifier("PreCloneURL")
                        TextField("Project name", text: Binding(get: { name }, set: { name = $0; nameEdited = true }))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("Repository")
                    } footer: {
                        Text(verbatim: "An HTTPS or SSH address, such as git@github.com:owner/repository.git. The project appears in On My iPad › Pre.")
                    }
                    .listRowBackground(PaneColors.cardBackground)
                    if isSSH {
                        DeviceKeySection(footer: "SSH repositories sign in with this key. Add it to your account on the server (on GitHub, Settings › SSH and GPG keys). The private key stays in this iPad’s Keychain.")
                            .listRowBackground(PaneColors.cardBackground)
                    } else {
                        Section {
                            TextField("User name", text: $user)
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Password or access token", text: $secret)
                        } header: {
                            Text("Sign In")
                        } footer: {
                            Text(signInNote ?? "Only for private repositories. Leave empty to use credentials saved for this server. Pre saves new ones in this iPad’s Keychain once the clone works.")
                        }
                        .listRowBackground(PaneColors.cardBackground)
                    }
                    if let branch {
                        Section {
                            LabeledContent("Branch", value: branch)
                            Text("On My iPad › Pre › \(name)")
                        }
                        .listRowBackground(PaneColors.cardBackground)
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(.red) }
                            .listRowBackground(PaneColors.cardBackground)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(PaneColors.canvasBackground)
            .disabled(isCloning)
            .navigationTitle("Clone Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isCloning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCloning {
                        ProgressView()
                    } else if !fromHost {
                        Button(branch == nil ? "Preview" : "Clone") { clone() }
                            .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isCloning)
            .gitServerAlert($serverRequest)
        }
    }

    private var isSSH: Bool {
        #if canImport(PreGit)
        GitRemoteURL.isSSH(url.trimmingCharacters(in: .whitespacesAndNewlines))
        #else
        false
        #endif
    }

    private func clone() {
        error = nil
        isCloning = true
        let typed = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential = typed.isEmpty || secret.isEmpty ? nil : GitCredentialRequest.Entered(user: typed, secret: secret)
        Task {
            let outcome = await model.cloneRepository(from: url, named: name, credential: credential, preview: branch == nil)
            isCloning = false
            switch outcome {
            case .preview(let value): branch = value
            case .cloned:
                if let id = model.selectedProject {
                    opened(id)
                }
                dismiss()
            case .failed(let message):
                error = message
            case .server(var request):
                request.retry = { clone() }
                serverRequest = request
            case .needsCredentials(let host, let refused):
                secret = ""
                error = refused ? "\(host) refused these credentials." : "\(host) needs a user name and access token."
                signInNote = "Enter the user name and a password or access token for \(host)."
            }
        }
    }

    /// `https://host/owner/repo.git` or `git@host:repo.git` → `repo`.
    static func folderName(_ url: String) -> String {
        var last = url.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/").last.map(String.init) ?? ""
        if last.hasSuffix(".git") { last.removeLast(4) }
        if !url.contains("://"), let colon = last.lastIndex(of: ":") { last = String(last[last.index(after: colon)...]) }
        return last.contains(":") ? "" : last
    }
}

/// Settings › Git Credentials: servers with a saved user name and token, each removable.
struct GitCredentialsSection: View {
    @State private var entries: [(key: String, user: String)] = []
    @State private var error: String?

    var body: some View {
        #if canImport(PreGit)
        Section {
            if entries.isEmpty {
                Text("None saved").foregroundStyle(.paneSecondary)
            }
            ForEach(entries, id: \.key) { entry in
                LabeledContent(entry.key, value: entry.user)
                    .swipeActions {
                        Button("Remove", role: .destructive) { remove(entry.key) }
                    }
                    .compactContextMenu(wholeRow: true) {
                        ContextMenuItem.button("Remove", systemImage: "trash", role: .destructive) { remove(entry.key) }
                    }
            }
            if let error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("Git Credentials")
        } footer: {
            Text("User names and access tokens for HTTPS remotes, kept in this iPad’s Keychain. Pre asks again when a server refuses them. Execution hosts keep their own sign-ins.")
        }
        .onAppear(perform: reload)
        #endif
    }

    #if canImport(PreGit)
    private func reload() { entries = GitCredentialStore().entries() }

    private func remove(_ key: String) {
        do { try GitCredentialStore().remove(key: key) } catch { self.error = error.localizedDescription }
        reload()
    }
    #endif
}
#endif
