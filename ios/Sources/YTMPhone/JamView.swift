import CoreImage.CIFilterBuiltins
import LinkCore
import SwiftUI

/// Listen together: start a jam or join one, then who's in it and what they may do.
struct JamView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var jam: JamModel

    var body: some View {
        VStack(spacing: 0) {
            SheetBar(title: "Jam", about: !jam.active ? nil : jam.reconnecting ? "Reconnecting…" : jam.count == 1 ? "Only you so far" : "\(jam.count) listening")
            if jam.active { JamRoom() } else { JamLobby() }
        }
        .background {
            Tinted(url: model.current?.cover, songID: model.current?.id) { color in
                LinearGradient(colors: [color.opacity(0.7), .sheet], startPoint: .top, endPoint: .center)
            }
            .background(Color.sheet)
            .ignoresSafeArea()
        }
        .animation(.snappy(duration: 0.3), value: jam.active)
        .presentationBackground(Color.sheet)
        .presentationDragIndicator(.visible)
        .toasts()
        .problems()
    }
}

// MARK: Not in one

private struct JamLobby: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SongStore
    @EnvironmentObject var jam: JamModel
    @State private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if !typing { covers.padding(.top, 18).padding(.bottom, 30).transition(.opacity) }
                Text("Listen together").font(.title.bold())
                Text("Same song, same moment, on any phone or computer.")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(.top, 6)
                Button { typing = false; typed = ""; jam.start() } label: {
                    ZStack {
                        if jam.connecting, typed.isEmpty { ProgressView().tint(.black) } else { Text("Start a jam").font(.body.weight(.bold)) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 52)
                }
                .buttonStyle(Solid(fill: .white, ink: .black))
                .disabled(jam.connecting)
                .padding(.top, 28)
                HStack(spacing: 14) {
                    line
                    Text("or join with a code").font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.6)).fixedSize()
                    line
                }
                .padding(.vertical, 26)
                CodeField(code: $typed, focus: $typing, wrong: jam.problem != nil) { jam.join(typed) }
                    .disabled(jam.connecting)
                Group {
                    if jam.connecting, !typed.isEmpty {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Joining…") }.foregroundStyle(.white.opacity(0.7))
                    } else if let problem = jam.problem {
                        Text(problem).foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4)).multilineTextAlignment(.center)
                    } else {
                        HStack(spacing: 8) { Avatar(size: 20); Text("You join as \(model.shownName)") }.foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.footnote)
                .padding(.top, 18)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .animation(.snappy(duration: 0.25), value: typing)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: typed) { if !typed.isEmpty { jam.problem = nil } }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.14)).frame(height: 1) }

    /// Your own music, fanned out: what plays, and what's next.
    private var covers: some View {
        let next = model.shownIndex.map { Array(model.shownQueue.dropFirst($0 + 1).prefix(12)) } ?? []
        var seen = Set<String>()
        let songs = Array(((model.current.map { [$0] } ?? []) + next + store.downloaded.prefix(12)).filter { $0.cover != nil && seen.insert($0.cover!).inserted }.prefix(3))
        return ZStack {
            if songs.isEmpty {
                Image(systemName: "person.2.fill").font(.system(size: 46)).foregroundStyle(.black)
                    .frame(width: 128, height: 128).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.gold))
            }
            ForEach(Array(songs.enumerated()).reversed(), id: \.element.id) { i, song in
                let side: Double = i == 0 ? 0 : i == 1 ? 1 : -1
                Cover(url: song.cover, songID: song.id, size: i == 0 ? 136 : 108, corner: 8)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
                    .rotationEffect(.degrees(side * 9))
                    .offset(x: side * 82, y: abs(side) * 6)
                    .opacity(i == 0 ? 1 : 0.85)
            }
        }
        .frame(height: 146)
        .accessibilityHidden(true)
    }
}

/// Six boxes to type a code in; it joins by itself at the last one. A pasted link works too.
private struct CodeField: View {
    @Binding var code: String
    var focus: FocusState<Bool>.Binding
    let wrong: Bool
    let full: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0 ..< 6, id: \.self) { i in
                let letters = Array(code)
                Text(i < letters.count ? String(letters[i]) : "")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1)))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(wrong && !code.isEmpty ? Color(red: 1, green: 0.45, blue: 0.4) : focus.wrappedValue && i == min(letters.count, 5) ? .white : .clear, lineWidth: 2)
                    }
            }
        }
        .accessibilityHidden(true)
        .overlay {
            // The real field, over the boxes with nothing of its own to see: it's tapped and pasted in.
            TextField("", text: $code)
                .foregroundStyle(.clear).tint(.clear)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.join)
                .focused(focus)
                .onSubmit(full)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { focus.wrappedValue = true }
                .accessibilityLabel("Jam code")
        }
        .onChange(of: code) { was, now in
            let clean = now.count > 6 ? Jam.code(in: now) ?? letters(now) : letters(now)
            if clean != now { return code = clean }
            if clean.count == 6, clean != was { focus.wrappedValue = false; full() }
        }
    }

    private func letters(_ text: String) -> String {
        String(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(6))
    }
}

// MARK: In one

private struct JamRoom: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var jam: JamModel
    @EnvironmentObject var player: Player
    @State private var showSound = false
    @State private var leaving = false
    @State private var copied = 0
    @State private var picture: UIImage?

    private var code: String { jam.code ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if let song = model.current {
                    VStack(alignment: .leading, spacing: 12) {
                        NowCard(song: song)
                        if let whose = jam.soundOf, let mix = player.roomSound {
                            HStack(spacing: 8) {
                                Image(systemName: "slider.horizontal.3").foregroundStyle(Color.gold)
                                Text(whose).fontWeight(.semibold).foregroundStyle(.white)
                                Text(mix.about).lineLimit(1)
                            }
                            .font(.footnote).foregroundStyle(.white.opacity(0.65))
                            .accessibilityElement(children: .combine)
                        }
                    }
                } else {
                    Text(jam.hosting ? "Play a song, and everyone hears it." : "Waiting for the host to play something.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                }
                invite
                people
                yourSound
                if jam.hosting { rights }
                VStack(alignment: .leading, spacing: 14) {
                    Text(note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button {
                        if jam.hosting, jam.count > 1 { leaving = true } else { jam.leave() }
                    } label: {
                        Text(jam.hosting ? "End jam" : "Leave jam").font(.body.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 50)
                    }
                    .buttonStyle(Solid(fill: .white.opacity(0.09), ink: Color(red: 1, green: 0.45, blue: 0.4)))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .task(id: code) { picture = Self.qr(Jam.link(code).absoluteString) }
        .sensoryFeedback(.success, trigger: copied)
        .sensoryFeedback(.impact(weight: .light), trigger: jam.count)
        .confirmationDialog("End the jam for everyone?", isPresented: $leaving, titleVisibility: .visible) {
            Button("End jam", role: .destructive) { jam.leave() }
        } message: {
            Text("Your music goes on here.")
        }
    }

    /// The code three ways: to scan, to read out, and to send.
    private var invite: some View {
        VStack(spacing: 16) {
            HStack(spacing: 18) {
                Group {
                    if let picture { Image(uiImage: picture).interpolation(.none).resizable() } else { Color.white }
                }
                .frame(width: 96, height: 96)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white))
                .accessibilityLabel("Code to scan with a camera")
                VStack(alignment: .leading, spacing: 8) {
                    Text("Scan to join, or type").font(.footnote).foregroundStyle(.white.opacity(0.65))
                    Text(code).font(.system(size: 30, weight: .heavy, design: .rounded)).kerning(3).lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    Button {
                        UIPasteboard.general.string = code
                        model.added = "Code copied"
                        copied += 1
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc").font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(height: 30)
                    }
                    .buttonStyle(Solid(fill: .white.opacity(0.12), ink: .white))
                }
                Spacer(minLength: 0)
            }
            ShareLink(item: Jam.link(code), message: Text("Join my jam on Reiner's Music. The code is \(code).")) {
                Label("Invite friends", systemImage: "square.and.arrow.up").font(.body.weight(.bold)).frame(maxWidth: .infinity).frame(height: 48)
            }
            .buttonStyle(Solid(fill: .gold, ink: .black))
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.07)))
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Listening").font(.title3.bold())
            ForEach(jam.members) { member in
                HStack(spacing: 14) {
                    if member.id == jam.you { Avatar(size: 42) } else { Initial(name: member.name, size: 42) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.name).font(.body.weight(.medium)).lineLimit(1)
                        if member.id == jam.host || member.id == jam.you {
                            Text([member.id == jam.host ? "Host" : nil, member.id == jam.you ? "You" : nil].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if member.id == jam.host { Image(systemName: "crown.fill").font(.footnote).foregroundStyle(Color.gold).accessibilityHidden(true) }
                }
                .accessibilityElement(children: .combine)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: jam.members)
    }

    /// What your songs play with here, for everyone; a tap changes it.
    private var yourSound: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your songs sound like").font(.title3.bold())
            Button { showSound = true } label: {
                HStack(spacing: 14) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 16, weight: .semibold)).foregroundStyle(jam.sound == nil ? .white.opacity(0.8) : Color.gold)
                        .frame(width: 42, height: 42).background(Circle().fill(.white.opacity(0.09)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(EffectsView.name(player.sound, mine: player.myMix)).font(.body.weight(.medium))
                        Text(jam.sound?.about ?? "Just as they are").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.white.opacity(0.3))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("Everyone hears your songs this way, and other people's songs their way.").font(.footnote).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showSound) { EffectsView() }
    }

    private var rights: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Guests can").font(.title3.bold())
            right("text.badge.plus", "Add songs", "Up to \(JamModel.mostWaiting) waiting each", Binding(get: { jam.adding }, set: { jam.allow(control: jam.control, adding: $0) }))
            right("playpause.fill", "Control the music", "Play, pause, skip and seek", Binding(get: { jam.control }, set: { jam.allow(control: $0, adding: jam.adding) }))
        }
    }

    private func right(_ icon: String, _ name: String, _ about: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 42, height: 42).background(Circle().fill(.white.opacity(0.09)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body.weight(.medium))
                    Text(about).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .tint(.gold)
    }

    private var note: String {
        let can = switch (jam.hosting, jam.adding, jam.control) {
        case (true, _, _): "Everyone hears what you play."
        case (_, true, true): "You can add songs, and play, pause and skip for everyone."
        case (_, true, false): "Tap any song to add it to the jam. The host controls what plays."
        case (_, false, true): "You can play, pause and skip for everyone."
        case (_, false, false): "The host controls what plays."
        }
        return can + " Songs that aren't on this iPhone are downloaded for one time."
    }

    private static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let drawn = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: drawn)
    }
}

/// Someone else's initial, on a color that's always theirs.
private struct Initial: View {
    let name: String
    let size: CGFloat

    private static let colors: [Color] = [
        Color(red: 0.36, green: 0.55, blue: 0.93), Color(red: 0.87, green: 0.42, blue: 0.52), Color(red: 0.3, green: 0.68, blue: 0.53),
        Color(red: 0.62, green: 0.48, blue: 0.9), Color(red: 0.9, green: 0.53, blue: 0.32), Color(red: 0.27, green: 0.65, blue: 0.74),
    ]

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.43, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Self.colors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.colors.count]))
            .accessibilityHidden(true)
    }
}

extension View {
    /// A jam's link was opened: asked before joining, as any page can open one.
    func asksToJoin(_ jam: JamModel, open: @escaping () -> Void) -> some View {
        alert("Join this jam?", isPresented: Binding(get: { jam.invited != nil }, set: { if !$0 { jam.invited = nil } }), presenting: jam.invited) { code in
            Button("Join") { jam.join(code); open() }
            Button("Cancel", role: .cancel) {}
        } message: { code in
            Text("Code \(code). What plays here stops, and you hear what the host plays. The others see your name.")
        }
    }
}
