// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

struct SignInView: View {
    let model: AppModel

    private enum Field { case server, userName, password }

    private var preferences: Preferences { model.preferences }
    @State private var method = SignInMethod.password
    @State private var remembers = false
    @State private var hasSaved = false
    @State private var server = ""
    @State private var https = true
    @State private var userName = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var question: CertificateQuestion?
    @State private var attempt: Task<Void, Never>?
    @FocusState private var focus: Field?

    private var isBusy: Bool { attempt != nil }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                Text(verbatim: "SDS Manager").font(.title).fontWeight(.semibold)
                Text(trLabel("MainForm", "Label2.Text")).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 20)

            Form {
                Section {
                    TextField(trLabel("MainForm", "Label3.Text"), text: $server, prompt: Text(verbatim: "sds.example.com"))
                        .focused($focus, equals: .server)
                        .help(tr("LinuxSignIn", "ServerHint.Message"))
                    Toggle(isOn: $https) {
                        Text(trLabel("MainForm", "cbHttps.Text"))
                        if !https, method == .password {
                            Text(tr("Mac", "HttpWarning.Message")).foregroundStyle(Tone.warningText)
                        }
                    }
                }
                Section {
                    Picker(tr("Mac", "SignInMethod.Label"), selection: $method) {
                        Text(tr("MainForm", "rbPasswordSignIn.Text")).tag(SignInMethod.password)
                        Text(tr("MainForm", "rbWindowsSignIn.Text")).tag(SignInMethod.kerberos)
                        Text(tr("MainForm", "rbOtherUserSignIn.Text")).tag(SignInMethod.windows)
                    }
                    if method != .kerberos { account }
                }
                if let problem = problem ?? model.farewell {
                    Section { ProblemLabel(text: problem) }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true) // the button stays right below the fields
            .autocorrectionDisabled()
            .disabled(isBusy)

            HStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                    Text(tr("MainForm", "Signing.Message")).foregroundStyle(.secondary)
                }
                Spacer()
                if isBusy {
                    Button(trLabel("MessageBox", "Cancel.Button"), role: .cancel) { attempt?.cancel() }
                        .keyboardShortcut(.cancelAction)
                }
                Button(trLabel("MainForm", "btnSignIn.Text"), action: signIn)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $question) { question in
            CertificateView(question: question) { trusted in
                self.question = nil
                if trusted {
                    var trust = preferences.trust
                    trust.trust(question.certificate, of: question.endpoint)
                    preferences.trust = trust
                    signIn()
                } else {
                    refuse(tr("MainForm", "SignCancelledServersCertificateNot.Message"), .server)
                }
            }
        }
        .onAppear {
            server = LaunchArguments.server ?? preferences.serverAddress
            https = preferences.useHttps
            method = preferences.signInMethod
            remembers = preferences.rememberPassword
            userName = method == .windows ? preferences.windowsUserName : preferences.userName
            focus = server.isEmpty ? .server : userName.isEmpty ? .userName : .password
        }
        .onChange(of: method) { old, new in
            problem = nil
            if new != .kerberos, userName.isEmpty || userName == (new == .windows ? preferences.userName : preferences.windowsUserName) {
                userName = new == .windows ? preferences.windowsUserName : preferences.userName
            }
        }
        // The password field says when one is saved for this account on this server.
        .task(id: [server, String(https), userName]) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await lookForSaved() }
        }
    }

    @ViewBuilder private var account: some View {
        TextField(trLabel("MainForm", "lblUserName.Text"), text: $userName, prompt: Text(verbatim: "DOMAIN\\user"))
            .focused($focus, equals: .userName)
            .textContentType(.username)
        SecureField(trLabel("MainForm", "lblPassword.Text"), text: $password, prompt: hasSaved ? Text(tr("MainForm", "SavedLeaveEmptyUseWindows.Message")) : nil)
            .focused($focus, equals: .password)
            .textContentType(.password)
        Toggle(tr("MainForm", "cbRememberWithHello.Text"), isOn: $remembers)
    }

    private func lookForSaved() async {
        guard let endpoint = try? Endpoint(server, https: https), !userName.isEmpty else { return hasSaved = false }
        let there = await model.passwords.has(userName, on: endpoint)
        if !Task.isCancelled { hasSaved = there }
    }

    private func signIn() {
        guard attempt == nil else { return }
        problem = nil
        let endpoint: Endpoint
        do {
            endpoint = try Endpoint(server, https: https)
        } catch {
            refuse(error.message, .server)
            return
        }
        let user = userName.trimmingCharacters(in: .whitespaces), method = method, typed = password
        if method != .kerberos, user.isEmpty { return refuse(tr("MainForm", "EnterUserNameDOMAINUser.Message"), .userName) }
        attempt = Task {
            defer { attempt = nil }
            var usesSaved = false
            do {
                var secret = typed
                if method != .kerberos, secret.isEmpty {
                    guard let saved = try await model.savedPassword(user, on: endpoint) else { return refuse(tr("MainForm", "EnterPassword.Message"), .password) }
                    (secret, usesSaved) = (saved, true)
                }
                let session = try await Session.signIn(to: endpoint, method: method, userName: user, password: secret, trust: preferences.trust)
                if Task.isCancelled {
                    Task { await session.signOut() }
                    return
                }
                preferences.serverAddress = server.trimmingCharacters(in: .whitespaces)
                preferences.useHttps = https
                preferences.signInMethod = method
                password = ""
                model.signedIn(session)
                if method == .kerberos { return }
                if method == .windows { preferences.windowsUserName = user } else { preferences.userName = user }
                preferences.rememberPassword = remembers
                do {
                    if !remembers { await model.passwords.forget(user, on: endpoint) } else if !usesSaved { try await model.passwords.save(secret, user, on: endpoint) }
                } catch { model.problem = tr("MainForm", "PasswordCouldNotSavedWindows.Message", error.localizedDescription) }
            } catch is CancellationError {
            } catch let error as SDSError where error.certificate != nil {
                question = error.certificate.map { CertificateQuestion(certificate: $0, endpoint: endpoint) }
            } catch {
                let isAccount = switch (error as? SDSError)?.kind { case .status(401), .status(403): true; default: false }
                if isAccount { password = "" }
                if usesSaved, (error as? SDSError)?.kind == .status(401) { // changed on the server since
                    await model.passwords.forget(user, on: endpoint)
                    hasSaved = false
                    return refuse(tr("MainForm", "PasswordSavedWindowsHelloNo.Message"), .password)
                }
                refuse(error.localizedDescription, isAccount ? .password : .server)
            }
        }
    }

    private func refuse(_ text: String, _ field: Field) {
        problem = text
        // After the fields are enabled again.
        Task { focus = field }
    }
}

enum LaunchArguments {
    /// `--server host[:port]` fills in the address, as in the other clients.
    static var server: String? {
        let arguments = CommandLine.arguments
        guard let at = arguments.firstIndex(of: "--server"), at + 1 < arguments.count else { return nil }
        return arguments[at + 1]
    }
}
