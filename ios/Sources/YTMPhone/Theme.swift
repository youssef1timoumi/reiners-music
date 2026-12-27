import LinkCore
import SwiftUI

extension Color {
    /// The app's accent: the gold of its icon's play badge. What's on it is black.
    static let gold = Color(red: 0.96, green: 0.77, blue: 0.36)
    static let deepGold = Color(red: 0.83, green: 0.58, blue: 0.2)
    /// Behind every page, and a step up from it for what sits on one.
    static let page = Color(white: 0.06)
    static let card = Color(white: 0.13)
}

extension ShapeStyle where Self == Color {
    static var gold: Color { Color.gold }
}

extension LinearGradient {
    static let gold = LinearGradient(colors: [.gold, .deepGold], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// A wide button: white for what matters most, see-through for the rest. Its icon and words
/// are drawn as they are: in a list, a system button's icon takes the accent color, and
/// disappears on a button of the same color.
struct PillButton: View {
    let title: String
    let icon: String
    var main = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 15, weight: .bold))
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
        }
        .buttonStyle(Solid(fill: main ? .white : .card, ink: main ? .black : .white))
    }
}

/// A filled capsule (a circle when it's as wide as it's tall) that gives a little when pressed.
struct Solid: ButtonStyle {
    let fill: Color
    let ink: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(ink)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: Room for the player

private struct PlayerRoom: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// How much of the bottom of a page the small player covers.
    var playerRoom: CGFloat {
        get { self[PlayerRoom.self] }
        set { self[PlayerRoom.self] = newValue }
    }
}

extension View {
    /// On each page's own list: its last row scrolls up clear of the small player. Room given
    /// outside a page's navigation doesn't get to the list in it.
    func clearOfPlayer() -> some View { modifier(ClearOfPlayer()) }

    /// A song's row in a list, on the page's own color with no line under it.
    func songRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 8))
    }

    /// The page's color, all the way up and down.
    func pageBackground() -> some View { background(Color.page.ignoresSafeArea()) }
}

private struct ClearOfPlayer: ViewModifier {
    @Environment(\.playerRoom) private var room

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: room + 12).allowsHitTesting(false) }
    }
}

// MARK: Pages

/// The top of each tab: your picture (to Settings), the page's name, and its buttons. It
/// stays while the page scrolls under it.
struct PageHeader<Buttons: View>: View {
    @EnvironmentObject var model: AppModel
    let title: String
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(spacing: 12) {
            Button { model.tab = .settings } label: { Avatar(size: 34) }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            Text(title).font(.title2.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !model.net, !model.online {
                Label("Offline", systemImage: "wifi.slash")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(Color.card))
            }
            HStack(spacing: 18) { buttons }.font(.title3).foregroundStyle(.primary).tint(.primary)
        }
        .frame(height: 44)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }
}

extension PageHeader where Buttons == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// What a page shows, to pick from: one chip is lit.
struct Chips<Kind: Hashable & RawRepresentable>: View where Kind.RawValue == String {
    let all: [Kind]
    @Binding var picked: Kind

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(all, id: \.self) { kind in
                    Button { withAnimation(.snappy(duration: 0.2)) { picked = kind } } label: {
                        Text(kind.rawValue)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(picked == kind ? Color.gold : Color.card))
                            .foregroundStyle(picked == kind ? .black : .white)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked == kind ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// A search box, as the music apps have it.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    /// White, for the page that's about searching.
    var bright = false
    var focus: FocusState<Bool>.Binding
    var submit: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.body.weight(.semibold)).foregroundStyle(bright ? .black : .secondary)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(bright ? Color.black.opacity(0.6) : Color.secondary))
                .foregroundStyle(bright ? .black : .white)
                .tint(bright ? .black : .gold)
                .focused(focus)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit(submit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(bright ? Color.black.opacity(0.5) : .secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: bright ? 46 : 38)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bright ? Color.white : Color.card))
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = true }
    }
}

/// Gray shapes where a row of covers is about to be.
struct LoadingShelf: View {
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 4).frame(width: 160, height: 18)
            HStack(spacing: 14) {
                ForEach(0 ..< 3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 6).frame(width: 148, height: 148)
                        RoundedRectangle(cornerRadius: 3).frame(width: 110, height: 11)
                    }
                }
            }
        }
        .foregroundStyle(Color.card)
        .opacity(dim ? 0.5 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16)
        .clipped()
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
        .accessibilityLabel("Loading")
    }
}

// MARK: Colors from covers

/// The color a cover is mostly made of, kept dark enough for white words on it.
@MainActor
enum CoverColor {
    private static var known: [String: Color] = [:]

    static func of(_ url: URL?) async -> Color? {
        guard let url else { return nil }
        if let color = known[url.absoluteString] { return color }
        guard let data = await Pictures.shared.data(url) else { return nil }
        let color = await Task.detached { pick(data) }.value
        known[url.absoluteString] = color
        return color
    }

    /// The strongest hue wins, by how much of the picture has it and how vivid it is.
    private nonisolated static func pick(_ data: Data) -> Color? {
        let side = 24
        guard let image = UIImage(data: data)?.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let at = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            at.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var bins = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[i]) / 255, g = CGFloat(pixels[i + 1]) / 255, b = CGFloat(pixels[i + 2]) / 255
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            let w = s * v, at = min(Int(h * 12), 11)
            bins[at].weight += w
            bins[at].r += r * w
            bins[at].g += g * w
            bins[at].b += b * w
        }
        guard let best = bins.max(by: { $0.weight < $1.weight }), best.weight > CGFloat(side * side) * 0.02 else { return Color(white: 0.24) }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        UIColor(red: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        return Color(hue: Double(h), saturation: Double(min(s, 0.62)), brightness: Double(min(max(v, 0.3), 0.42)))
    }
}

/// `content` with a cover's color, changing softly when the cover does.
struct Tinted<Content: View>: View {
    @EnvironmentObject var store: SongStore
    var url: String?
    var songID: String?
    @ViewBuilder var content: (Color) -> Content
    @State private var color = Color(white: 0.2)

    private var from: URL? { songID.flatMap { store.cover($0) } ?? url.flatMap { URL(string: $0) } }

    var body: some View {
        content(color)
            .animation(.easeInOut(duration: 0.5), value: color)
            .task(id: from) { color = await CoverColor.of(from) ?? Color(white: 0.2) }
    }
}

/// A cover's color, fading into the page from the top.
struct CoverWash: View {
    var url: String?
    var liked = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.page
            Tinted(url: url) { color in
                LinearGradient(colors: [liked ? Color(red: 0.36, green: 0.28, blue: 0.68) : color, .page], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 460)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
