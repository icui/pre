#if os(iOS)
import PreHostClient
import PreSSH
import SwiftUI
import UIKit
#if canImport(PreGit)
import PreGit
#endif

/// An SSH Git server that needs the person's attention before an operation can go on.
struct GitServerRequest {
    enum Kind {
        /// A server Pre doesn't know yet, with the key it offers.
        case trust(HostKeyOffer)
        /// The server's key isn't the one trusted for it.
        case changed
        /// The server doesn't accept this iPad's key.
        case keyRefused(user: String)
    }

    let kind: Kind
    let host: String
    /// The name the server's keys are filed under.
    let keyName: String
    var retry: @MainActor () -> Void

    #if canImport(PreGit)
    /// The request for `error`, reading an unknown server's key; nil when it's about something else.
    /// A server that can't be reached for its key leaves the original error to show.
    @MainActor
    static func make(for error: Error, retry: @escaping @MainActor () -> Void) async -> GitServerRequest? {
        func request(_ kind: Kind, _ address: GitSSHAddress) -> GitServerRequest {
            GitServerRequest(kind: kind, host: address.host, keyName: HostAddress.keyName(address.host, port: address.port), retry: retry)
        }
        switch error {
        case GitRemoteError.unknownServerKey(let address):
            guard let offer = try? await EmbeddedSSHTransport.fetchHostKey(user: address.user, host: address.host, port: address.port) else { return nil }
            return request(.trust(offer), address)
        case GitRemoteError.changedServerKey(let address): return request(.changed, address)
        case GitRemoteError.keyRefused(let address): return request(.keyRefused(user: address.user), address)
        default: return nil
        }
    }
    #else
    @MainActor
    static func make(for error: Error, retry: @escaping @MainActor () -> Void) async -> GitServerRequest? { nil }
    #endif

    var title: String {
        switch kind {
        case .trust: "Trust \(host)?"
        case .changed: "\(host) Has a Different Key"
        case .keyRefused: "\(host) Refused This iPad’s Key"
        }
    }

    var message: String {
        switch kind {
        case .trust(let offer):
            "Pre hasn’t connected to this server before. It offered this key:\n\n\(offer.fingerprints.map(Self.inLines).joined(separator: "\n"))\n\nTrust it only if it matches the fingerprint the server’s owner publishes."
        case .changed:
            "The server didn’t offer the key you trusted. Its key may have been replaced, or someone may be intercepting the connection. Nothing was sent.\n\nForget the old key only if you know why it changed. Pre then shows you the new one."
        case .keyRefused(let user):
            "Add this iPad’s public key to your account on the server, or to ~/.ssh/authorized_keys for \(user), then try again."
        }
    }

    /// The fingerprint broken into short lines, since an alert would hyphenate it, which reads
    /// as part of the fingerprint.
    static func inLines(_ fingerprint: String) -> String {
        guard let colon = fingerprint.lastIndex(of: ":") else { return fingerprint }
        let digest = Array(fingerprint[fingerprint.index(after: colon)...])
        let lines = stride(from: 0, to: digest.count, by: 22).map { String(digest[$0..<min($0 + 22, digest.count)]) }
        return ([String(fingerprint[...colon])] + lines).joined(separator: "\n")
    }

    /// Trusts the offered key, or forgets the old one, and runs the operation again.
    @MainActor
    func resolve() throws {
        switch kind {
        case .trust(let offer): try KnownHostsFile.trusted.trust(offer)
        case .changed: try KnownHostsFile.trusted.forget(keyName)
        case .keyRefused: UIPasteboard.general.string = try DeviceSSHKey.loadOrCreate().authorizedLine; return
        }
        retry()
    }
}

extension View {
    func gitServerAlert(_ request: Binding<GitServerRequest?>) -> some View {
        modifier(GitServerAlert(request: request))
    }
}

private struct GitServerAlert: ViewModifier {
    @Binding var request: GitServerRequest?
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .alert(request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                   presenting: request) { request in
                Button("Cancel", role: .cancel) {}
                switch request.kind {
                case .trust: Button("Trust") { resolve(request) }
                case .changed: Button("Forget Old Key", role: .destructive) { resolve(request) }
                case .keyRefused: Button("Copy Public Key") { resolve(request) }
                }
            } message: { Text($0.message) }
            .alert("Couldn’t Update the SSH Key", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") {}
            } message: { Text(problem ?? "") }
    }

    private func resolve(_ request: GitServerRequest) {
        do { try request.resolve() } catch { problem = error.localizedDescription }
    }
}
#endif
