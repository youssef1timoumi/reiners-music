import LinkCore
import SwiftUI

// What every sheet has: a bar with its name, what's just been done, and what went wrong.

extension Color {
    /// Behind a sheet: a step up from a page.
    static let sheet = Color(white: 0.085)
}

/// The top of a sheet: its name on the left, and a round button that closes it.
struct SheetBar: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var about: String?

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let about { Text(about).font(.footnote).foregroundStyle(.secondary).lineLimit(1).contentTransition(.numericText()) }
            }
            Spacer(minLength: 12)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.12)))
                    .frame(width: 44, height: 44, alignment: .trailing).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

/// Bars that move while the song does, as on every music app's playing row.
struct PlayingBars: View {
    var playing: Bool
    var size: CGFloat = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { time in
            let t = time.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: size * 0.17) {
                ForEach(0 ..< 3, id: \.self) { i in
                    // Different speeds, so they never line up.
                    let wave = (sin(t * (5.1 + Double(i) * 1.7) + Double(i) * 2) + 1) / 2
                    Capsule().frame(width: size * 0.22, height: size * (playing ? 0.3 + 0.7 * wave : 0.3))
                }
            }
            .frame(width: size, height: size, alignment: .bottom)
        }
        .accessibilityElement()
        .accessibilityLabel("Playing now")
    }
}

extension View {
    /// What was just done, for a moment, or what's on its way: on the screen in front.
    func toasts() -> some View { modifier(Toasts()) }

    /// What went wrong, on whichever screen is in front. `root`: the one under every sheet.
    func problems(root: Bool = false) -> some View { modifier(Problems(root: root)) }
}

private struct Toasts: ViewModifier {
    @EnvironmentObject var model: AppModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { toast.padding(.top, 6) }
            .overlay(alignment: .top) { VolumeNote(far: model.far).padding(.top, 6) }
            .animation(.spring(duration: 0.3), value: model.added)
            .animation(.spring(duration: 0.3), value: model.getting)
    }

    @ViewBuilder private var toast: some View {
        if let song = model.getting {
            bubble { ProgressView().controlSize(.small).tint(.black) } text: { Text("Getting \(song.title)") }
        } else if let text = model.added {
            bubble { Image(systemName: "checkmark") } text: { Text(text) }
        }
    }

    private func bubble(@ViewBuilder icon: () -> some View, @ViewBuilder text: () -> some View) -> some View {
        HStack(spacing: 8) {
            icon()
            text().lineLimit(1)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.black)
        .padding(.horizontal, 14).frame(height: 36)
        .background(Capsule().fill(.white))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .padding(.horizontal, 24)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

/// An alert only shows from the sheet on top: each counts how deep it is.
private struct Problems: ViewModifier {
    @EnvironmentObject var model: AppModel
    let root: Bool
    @State private var depth: Int?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard depth == nil else { return }
                if !root { model.sheets += 1 }
                depth = model.sheets
            }
            .onDisappear {
                guard !root, depth != nil else { return }
                model.sheets -= 1
                depth = nil
            }
            .alert("Something went wrong", isPresented: Binding(get: { depth == model.sheets && model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.error ?? "")
            }
    }
}
