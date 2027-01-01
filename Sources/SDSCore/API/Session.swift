// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The ways to sign in.
public enum SignInMethod: String, CaseIterable, Sendable { case password = "Password", kerberos = "Kerberos", windows = "OtherAccount" }

/// Someone who is signed in to a server.
public final class Session: Sendable {
    public let client: RestClient
    public let account: Account
    public let method: SignInMethod
    /// Who signed in, as it was typed, or the owner of the ticket.
    public let userName: String

    public var endpoint: Endpoint { client.endpoint }

    init(client: RestClient, account: Account, method: SignInMethod = .password, userName: String = "") {
        self.client = client
        self.account = account
        self.method = method
        self.userName = userName
    }

    /// Signs in. A certificate that is not trusted ends the attempt before anything is sent.
    public static func signIn(to endpoint: Endpoint, method: SignInMethod = .password, userName: String = "", password: String = "", trust: CertificateTrust = CertificateTrust()) async throws -> Session {
        var userName = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let client: RestClient
        if method == .kerberos {
            do { userName = try await NegotiateClient.ticketOwner() } catch {
                throw SDSError(tr("LinuxSignIn", "NoTicket.Message", endpoint.host, error.localizedDescription), kind: .status(401))
            }
            client = RestClient(endpoint, trust: trust, account: .ticket)
        } else {
            guard !userName.isEmpty else { throw SDSError(tr("MainForm", "EnterUserNameDOMAINUser.Message")) }
            guard !password.isEmpty else { throw SDSError(tr("MainForm", "EnterPassword.Message")) }
            client = RestClient(endpoint, trust: trust, account: method == .windows ? .ntlm(NTLM(userName: userName, password: password)) : nil)
        }

        let account: Account
        do {
            if method == .password { try await client.send("POST", "api/auth/login", .json(["userName": userName, "password": password])) }
            account = try await client.get("api/auth/me")
        } catch let error as SDSError {
            switch error.kind {
            case .status(401):
                let text = switch method {
                case .password: tr("MainForm", "WrongUserNamePasswordAccount.Message")
                case .kerberos: tr("LinuxSignIn", "TicketRejected.Message")
                case .windows: tr("LinuxSignIn", "AccountRejected.Message")
                }
                throw SDSError(text, kind: error.kind, isExplained: true)
            case .status(404) where !error.isExplained || method != .password, .status(300..<400):
                throw SDSError(tr("MainForm", "ServerDoesNotOfferSDS.Message"), kind: error.kind)
            default:
                throw error
            }
        }
        guard let name = account.name, !name.isEmpty, account.signedIn != false else {
            throw SDSError(tr("AuthService", "ServerDidNotSignYou.Message"), kind: .status(401))
        }
        let session = Session(client: client, account: account, method: method, userName: userName)
        guard account.isAdmin == true || account.isReader == true else {
            await session.signOut()
            throw SDSError(tr("AuthService", "NotAuthorizedManageSDSMust.Message", name), kind: .status(403), isExplained: true)
        }
        return session
    }

    /// Ends the session on the server, as far as that is possible in a few seconds.
    public func signOut() async {
        if method == .password { _ = try? await client.send("POST", "api/auth/logout", timeout: 5) } else { client.close() }
    }

    public func serverInfo() async throws -> ServerInfo {
        try await client.get("api/server")
    }
}
