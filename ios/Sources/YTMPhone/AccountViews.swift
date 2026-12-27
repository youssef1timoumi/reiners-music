import AuthenticationServices
import LinkCore
import SwiftUI

/// Signing in with Google to a Reiner's Music server: no code to scan.
struct SignInCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.webAuthenticationSession) private var webAuth
    @AppStorage("account-server") private var server = AppModel.defaultServer
    @State private var editing = false

    var body: some View {
        VStack(spacing: 10) {
            Button { Task { await signIn() } } label: {
                HStack(spacing: 10) {
                    if model.signingIn {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "person.crop.circle.fill").font(.title3)
                    }
                    Text("Sign in with Google").font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(.white))
                .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .disabled(model.signingIn || server.trimmingCharacters(in: .whitespaces).isEmpty)
            if editing {
                TextField("Server", text: $server)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.08)))
            } else {
                Button("Server: \(server)") { editing = true }
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func signIn() async {
        guard let pending = await model.prepareSignIn(server: server) else { return }
        let callback = try? await webAuth.authenticate(using: pending.url, callbackURLScheme: pending.scheme, preferredBrowserSession: .shared)
        await model.finishSignIn(pending, callback: callback)
    }
}
