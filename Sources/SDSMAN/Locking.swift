// SPDX-License-Identifier: GPL-3.0-or-later
// The session is locked after a while without input. The pages are gone until its account, or the owner of the Mac, unlocks it.
import AppKit
import SDSCore
import SwiftUI

extension AppModel {
    /// Something that would be lost, or that is still going on, is not sitting idle.
    var canLock: Bool { isOpen && !isAsking && activities.isEmpty }

    func lockWhenIdle(now: ContinuousClock.Instant = .now) {
        let minutes = preferences.idleLockMinutes
        guard minutes > 0, isOpen else { return }
        if !canLock { lastInput = now } else if lastInput.duration(to: now) >= .seconds(minutes * 60) { lock() }
    }

    /// Looks at the time every few seconds; the clock goes on while the Mac sleeps.
    func watchInput() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .mouseMoved, .leftMouseDragged]) { event in
            MainActor.assumeIsolated { self.lastInput = .now }
            return event
        }
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                lockWhenIdle()
            }
        }
    }

    /// Takes a saved password after the owner of the Mac agreed.
    func savedPassword(_ user: String, on endpoint: Endpoint) async throws -> String? {
        guard await passwords.has(user, on: endpoint) else { return nil }
        try await confirmOwner(tr("Mac", "UseSavedPassword.Message", user))
        return try await passwords.read(user, on: endpoint)
    }

    /// With the password of the same account, typed or saved. A Kerberos ticket would let anybody in, so then the owner of the Mac has to agree.
    func unlock(password: String) async throws {
        guard let old = session, isLocked else { return }
        if old.method == .kerberos {
            try await confirmOwner(tr("Mac", "Unlock.Message"))
            do { let _: Account = try await old.client.get("api/auth/me") } catch let error as SDSError where error.kind == .status(401) {
                throw SDSError(tr("LinuxSignIn", "TicketGone.Message"), kind: error.kind)
            }
            if session === old, isLocked { resume(old) }
            return
        }
        let saved = password.isEmpty ? try await savedPassword(old.userName, on: old.endpoint) : nil
        guard let secret = saved ?? (password.isEmpty ? nil : password), !secret.isEmpty else { throw SDSError(tr("MainForm", "EnterPassword.Message")) }
        let new: Session
        do {
            new = try await Session.signIn(to: old.endpoint, method: old.method, userName: old.userName, password: secret, trust: preferences.trust)
        } catch let error as SDSError where error.kind == .status(401) {
            if saved != nil { await passwords.forget(old.userName, on: old.endpoint) }
            throw SDSError(saved != nil ? tr("MainForm", "PasswordSavedWindowsHelloNo.Message") : tr("MainForm", "WrongPasswordAccountCannotSign.Message"), kind: error.kind)
        }
        // The server signed in whoever the password was for: only the locked account may go on.
        let name = new.account.name ?? "", owner = old.account.name ?? ""
        guard name.caseInsensitiveCompare(owner) == .orderedSame else {
            await new.signOut()
            throw SDSError(tr("MainForm", "CannotUnlockConnectionSignedAs.Message", name, owner))
        }
        guard session === old, isLocked, !Task.isCancelled else { return await new.signOut() }
        resume(new)
        await old.signOut()
    }
}

struct LockView: View {
    let model: AppModel, session: Session
    @State private var password = ""
    @State private var hasSaved = false
    @State private var problem: String?
    @State private var attempt: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    private var asksForPassword: Bool { session.method != .kerberos }

    var body: some View {
        VStack(spacing: 18) {
            AccountPictureView(account: session.account.name ?? "", picture: model.picture, size: 84)
                .overlay(alignment: .bottomTrailing) { Image(systemName: "lock.circle.fill").font(.system(size: 28)).symbolRenderingMode(.palette).foregroundStyle(.white, Color(nsColor: .darkGray)).accessibilityHidden(true) }
            VStack(spacing: 6) {
                Text(tr("MainForm", "lblLockTitle.Text")).font(.title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Text("\(session.account.name ?? "") — \(session.endpoint.host)").foregroundStyle(.secondary)
            }
            Text(asksForPassword ? tr("LinuxShell", "Locked.Message") : tr("Mac", "UnlockOwner.Message"))
            if asksForPassword {
                SecureField(trLabel("MainForm", "lblLockPassword.Text"), text: $password,
                            prompt: Text(hasSaved ? tr("MainForm", "SavedLeaveEmptyUseWindows.Message") : trLabel("MainForm", "lblLockPassword.Text")))
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .frame(width: 300)
            }
            if let problem { ProblemLabel(text: problem) }
            HStack {
                if attempt != nil { ProgressView().controlSize(.small) }
                Button(trLabel("MainForm", "btnLockSignOut.Text")) {
                    attempt?.cancel()
                    model.askToSignOut()
                }
                Button(trLabel("MainForm", "btnUnlock.Text"), systemImage: hasSaved || !asksForPassword ? "touchid" : "lock.open", action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(attempt != nil)
            }
        }
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(SDSManagerApp.fullName)
        .task {
            isFocused = true
            if asksForPassword { hasSaved = await model.passwords.has(session.userName, on: session.endpoint) }
        }
        .onDisappear { attempt?.cancel() }
    }

    private func unlock() {
        guard attempt == nil else { return }
        problem = nil
        attempt = Task {
            do { try await model.unlock(password: password) } catch is CancellationError {} catch {
                problem = error.localizedDescription
                password = ""
                if asksForPassword { hasSaved = await model.passwords.has(session.userName, on: session.endpoint) }
            }
            attempt = nil
            isFocused = true
        }
    }
}
