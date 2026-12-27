import PhotosUI
import SwiftUI

extension AppModel {
    private static var photoFile: URL {
        URL.applicationSupportDirectory.appending(path: "profile.jpg")
    }

    static func savedPhoto() -> Data? {
        try? Data(contentsOf: photoFile)
    }

    static func savePhoto(_ data: Data?) {
        if let data {
            try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            try? data.write(to: photoFile, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: photoFile)
        }
    }

    /// The name shown for you: the one chosen here, else your Google account's.
    var shownName: String {
        let mine = profileName.trimmingCharacters(in: .whitespaces)
        if !mine.isEmpty { return mine }
        if let name = account?.name, !name.isEmpty { return name }
        if let name = youtube.name, !name.isEmpty { return name }
        return "You"
    }
}

/// Your picture, or your initial on gold.
struct Avatar: View {
    @EnvironmentObject var model: AppModel
    let size: CGFloat

    var body: some View {
        Group {
            if let data = model.profilePhoto, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(model.shownName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.43, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.gold)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Your picture and name, as this iPhone shows them.
struct EditProfile: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 14) {
                        ZStack {
                            Avatar(size: 120)
                            if loading { ProgressView().tint(.white) }
                        }
                        PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                            Text(model.profilePhoto == nil ? "Add a photo" : "Change photo")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.gold)
                        }
                        if model.profilePhoto != nil {
                            Button("Remove photo", role: .destructive) { model.profilePhoto = nil }
                                .font(.subheadline)
                                .buttonStyle(.borderless)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField(model.account?.name ?? "Your name", text: $name)
                        .textContentType(.name)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .listRowBackground(Color.white.opacity(0.07))
                } header: {
                    Text("Name")
                } footer: {
                    if let email = model.account?.email { Text("Signed in as \(email).") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.sheet.ignoresSafeArea())
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.foregroundStyle(.secondary) }
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: save).fontWeight(.semibold).foregroundStyle(Color.gold) }
            }
        }
        .onAppear { name = model.profileName }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            loading = true
            Task {
                defer { loading = false }
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    model.profilePhoto = squareJPEG(image, side: 512)
                }
            }
        }
    }

    private func save() {
        model.profileName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
    }

}

/// Cut to a square from the middle, `px` pixels across, as a JPEG.
func squareJPEG(_ image: UIImage, side px: CGFloat) -> Data? {
    let side = min(image.size.width, image.size.height)
    guard side > 0 else { return nil }
    let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let out = UIGraphicsImageRenderer(size: CGSize(width: px, height: px), format: format).image { _ in
        image.draw(in: CGRect(x: -crop.minX * px / side, y: -crop.minY * px / side, width: image.size.width * px / side, height: image.size.height * px / side))
    }
    return out.jpegData(compressionQuality: 0.85)
}
