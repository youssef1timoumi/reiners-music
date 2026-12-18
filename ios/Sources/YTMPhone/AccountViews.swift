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

/// The account's other devices: tapped, the music goes on there.
struct AccountDeviceRow: View {
    @EnvironmentObject var model: AppModel
    let device: AccountDevice

    private var icon: String {
        switch device.kind {
        case "iphone": "iphone"
        case "macos": "laptopcomputer"
        default: "desktopcomputer"
        }
    }

    private var status: String {
        guard device.online else { return "Open Reiner's Music on it to play there" }
        if let title = device.now?.title, !title.isEmpty {
            let artist = device.now?.artist.map { " · \($0)" } ?? ""
            return (device.now?.playing == true ? "Playing " : "Paused: ") + title + artist
        }
        return "Ready"
    }

    var body: some View {
        Button { model.playOn(device) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name).font(.headline).lineLimit(1)
                    Text(status).font(.caption).foregroundStyle(device.now?.playing == true ? .red : .secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if device.online {
                    Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.red)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!device.online)
        .opacity(device.online ? 1 : 0.55)
    }
}

/// Signed in, or how to sign in: for the Devices tab.
struct AccountSection: View {
    @EnvironmentObject var model: AppModel
    @State private var signingOut = false

    var body: some View {
        Section {
            if let account = model.account {
                HStack(spacing: 14) {
                    Text(String(account.email.prefix(1)).uppercased())
                        .font(.title2.weight(.bold))
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(LinearGradient(colors: [.red, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.name?.isEmpty == false ? account.name! : "Signed in").font(.headline)
                        Text(account.email).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                Button("Sign out", role: .destructive) { signingOut = true }
            } else {
                SignInCard().listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
        } header: {
            Text("Account")
        } footer: {
            Text(model.account == nil
                 ? "Sign in with the same Google account here and in Reiner's Music on your computer: your devices find each other from anywhere, with no code to scan."
                 : "Your devices find each other through your server, from anywhere.")
        }
        .confirmationDialog("Sign out?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { model.signOut() }
        } message: {
            Text("Your downloads stay. Your other devices stop seeing this iPhone.")
        }
        if !model.devices.isEmpty {
            Section("Your devices") {
                ForEach(model.devices) { device in
                    AccountDeviceRow(device: device)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }
        }
    }
}
