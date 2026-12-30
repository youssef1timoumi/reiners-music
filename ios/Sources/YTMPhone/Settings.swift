import LinkCore
import SwiftUI

/// The Settings tab: who you are, where the music plays, and what's linked.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var youtube: YouTubeAccount
    @State private var editing = false
    @State private var devices = false
    @State private var together = false
    @EnvironmentObject var jam: JamModel
    @State private var signingIn = false
    @State private var leavingYouTube = false

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var server: String {
        if model.serverLink == nil { return "Premium" }
        return !model.useServer ? "Off" : model.serverUp ? "On" : "Not answering"
    }

    var body: some View {
        List {
            Section {
                Button { editing = true } label: {
                    HStack(spacing: 14) {
                        Avatar(size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.shownName).font(.title3.bold())
                            Text("Edit profile").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listRowBackground(Color.card)
            section("YouTube Music") {
                if youtube.signedIn {
                    SettingRow(icon: "person.crop.circle", title: youtube.name ?? "Signed in", value: "Signed in")
                    Button { leavingYouTube = true } label: { SettingRow(icon: "rectangle.portrait.and.arrow.right", title: "Sign out of YouTube Music") }
                } else {
                    Button { signingIn = true } label: { SettingRow(icon: "person.crop.circle.badge.plus", title: "Sign in", value: "For your Home and library") }
                }
            }
            section("Playback") {
                Button { devices = true } label: {
                    SettingRow(icon: "hifispeaker.and.homepod", title: "Play on", value: model.output == .phone ? "This iPhone" : model.computerName, more: true)
                }
                Button { together = true } label: {
                    SettingRow(icon: "person.2.wave.2", title: "Jam", value: jam.active ? "\(jam.count) listening" : "Listen together", more: true)
                }
            }
            section("Connections") {
                ForEach(model.computers.all) { c in
                    NavigationLink { ComputerDetail(id: c.id) } label: {
                        SettingRow(icon: "desktopcomputer", title: c.shownName, value: model.about(c))
                    }
                }
                NavigationLink { LinkComputer() } label: {
                    SettingRow(icon: "plus", title: model.link == nil ? "Link a computer" : "Add another computer")
                }
                NavigationLink { ServerDetail() } label: { SettingRow(icon: "server.rack", title: "Server", value: server) }
            }
            .looksAtComputers(model)
            section("About") {
                SettingRow(icon: "info.circle", title: "Version", value: version)
                Link(destination: URL(string: "https://github.com/youssef1timoumi/reiners-music")!) {
                    SettingRow(icon: "chevron.left.forwardslash.chevron.right", title: "Source code", link: true)
                }
                Link(destination: URL(string: "https://github.com/youssef1timoumi/reiners-music/blob/main/PRIVACY.md")!) {
                    SettingRow(icon: "hand.raised", title: "Privacy", link: true)
                }
            }
        }
        .buttonStyle(.plain)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 8, for: .scrollContent)
        .clearOfPlayer()
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack { Text("Settings").font(.title2.bold()); Spacer() }
                .frame(height: 44).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
                .pageBackground()
        }
        .pageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Settings")
        .sheet(isPresented: $editing) { EditProfile() }
        .sheet(isPresented: $devices) { DevicesView().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $together) { JamView() }
        .sheet(isPresented: $signingIn) { YouTubeSignIn() }
        .confirmationDialog("Sign out of YouTube Music?", isPresented: $leavingYouTube, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                store.forget("home")
                Task { await youtube.signOut() }
            }
        } message: {
            Text("Your sign-in is deleted from this iPhone. Your downloads stay.")
        }
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            Text(title).font(.headline).foregroundStyle(.primary).textCase(nil)
        }
        .listRowBackground(Color.card)
    }
}

/// A Settings row: an icon, a name, and what it's set to.
struct SettingRow: View {
    let icon: String
    let title: String
    var value: String?
    var link = false
    var more = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.body).foregroundStyle(.secondary).frame(width: 26)
            Text(title).foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 8)
            if let value { Text(value).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            if link { Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            if more { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }
}

private extension AppModel {
    /// How a linked computer is, in a word or two.
    func about(_ c: LinkedComputer) -> String {
        if c.id == computers.current?.id {
            let state = connected ? "Connected" : "Not open"
            return computers.all.count == 1 ? state : connected ? "In use" : "In use, not open"
        }
        return switch others[c.id] {
        case .open: "Open"
        case .away: "Not open"
        case .unlinked: "Has a new code"
        case nil: ""
        }
    }
}

/// How to link a computer: it's free, and plays songs straight away.
private struct LinkComputer: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Play songs straight from your computer, control it from here, and change your playlists.")
                        .foregroundStyle(.secondary)
                    step(1, "Open Reiner's Music on your computer.")
                    step(2, "Go to Settings, then Connections, and turn on Phone link.")
                    step(3, "Scan the code it shows with this iPhone's Camera app.")
                }
                .font(.subheadline)
                .padding(.vertical, 8)
            } footer: {
                Text("Free. Both need to be on the same Wi-Fi, or on Tailscale away from home."
                     + (model.link == nil ? "" : " You can link as many computers as you like, and pick which one to use in Play on or in Settings."))
            }
            .listRowBackground(Color.card)
        }
        .detailPage(model.link == nil ? "Link a computer" : "Add another computer")
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(.footnote.weight(.bold)).foregroundStyle(.black)
                .frame(width: 24, height: 24).background(Circle().fill(Color.gold))
            Text(text)
        }
    }
}

private struct ComputerDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var unlinking = false

    private var computer: LinkedComputer? { model.computers[id] }
    private var used: Bool { model.computers.current?.id == id }

    var body: some View {
        List {
            Section {
                if let computer { LabeledContent("Status", value: model.about(computer)) }
                if used, let pc = model.pc, model.connected, !pc.title.isEmpty {
                    LabeledContent(pc.playing ? "Playing" : "Paused", value: "\(pc.title) · \(pc.artist)")
                } else if !used, case .open(let song?) = model.others[id] {
                    LabeledContent("Playing", value: song)
                }
                if let host = computer?.link.hosts.first { LabeledContent("Address", value: host) }
            } footer: {
                Text("With Reiner's Music open on it, songs play straight away, without downloading. Away from home, Tailscale on both keeps them linked.")
            }
            .listRowBackground(Color.card)
            if !used, let computer {
                Section {
                    Button("Use this computer") { model.use(computer) }.disabled(model.moving != nil)
                } footer: {
                    Text("Your library and songs come from it instead. Your downloads stay.")
                }
                .listRowBackground(Color.card)
            }
            Section {
                Button("Unlink this computer", role: .destructive) { unlinking = true }.disabled(model.moving != nil)
            }
            .listRowBackground(Color.card)
        }
        .looksAtComputers(model)
        .detailPage(computer?.shownName ?? "Computer")
        .confirmationDialog("Unlink \(computer?.shownName ?? "this computer")?", isPresented: $unlinking, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) {
                if let computer { model.unlink(computer) }
                dismiss()
            }
        } message: {
            Text("Your downloads stay. To link again, scan the code in Reiner's Music."
                 + (model.computers.all.count > 1 ? " Playlist changes it hasn't been told yet are lost." : ""))
        }
    }
}

/// The server: Premium. Whether this iPhone has it is for the server to say, which knows who it lets in.
private struct ServerDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var unlinking = false

    var body: some View {
        List {
            if model.serverLink == nil {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Premium").font(.title2.bold())
                        perk("play.circle", "Play any song straight away, without downloading it, with your computer off")
                        perk("iphone.and.arrow.forward", "Move your music between your devices, from anywhere")
                        perk("headphones", "Play on Discord with your computer off")
                        SignInCard()
                    }
                    .padding(.vertical, 8)
                } footer: {
                    Text("Sign in with a Google account that has Premium. Everything else works without it.")
                }
                .listRowBackground(Color.card)
            } else {
                Section {
                    Toggle("Use the server", isOn: $model.useServer).tint(.gold)
                } footer: {
                    Text(model.useServer
                         ? "Songs play straight away, and pages and lyrics can come from the server, with your computer off."
                         : "This iPhone doesn't talk to the server. Songs that aren't downloaded can't play straight away, unless your computer is open. Everything else works.")
                }
                .listRowBackground(Color.card)
                Section {
                    LabeledContent("Plan", value: "Premium")
                    LabeledContent("Status", value: !model.useServer ? "Off" : model.serverUp ? "Online" : "Not answering")
                    if let email = model.account?.email { LabeledContent("Account", value: email) }
                    if let host = model.serverLink?.hosts.first { LabeledContent("Address", value: host) }
                }
                .listRowBackground(Color.card)
                Section {
                    Button(model.account == nil ? "Unlink the server" : "Sign out of the server", role: .destructive) { unlinking = true }
                }
                .listRowBackground(Color.card)
            }
        }
        .detailPage("Server")
        .confirmationDialog(model.account == nil ? "Unlink the server?" : "Sign out of the server?", isPresented: $unlinking, titleVisibility: .visible) {
            Button(model.account == nil ? "Unlink" : "Sign out", role: .destructive) {
                if model.account == nil { model.unlinkServer() } else { model.signOut() }
                dismiss()
            }
        } message: {
            Text(model.account == nil ? "Your downloads stay. To link again, you need a new server code." : "Your downloads stay. Your other devices stop seeing this iPhone.")
        }
    }

    private func perk(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.body).foregroundStyle(Color.gold).frame(width: 26)
            Text(text).font(.subheadline)
        }
    }
}

private extension View {
    func detailPage(_ title: String) -> some View {
        scrollContentBackground(.hidden)
            .clearOfPlayer()
            .pageBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}
