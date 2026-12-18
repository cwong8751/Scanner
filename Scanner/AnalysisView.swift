//
//  AnalysisView.swift
//  Scanner
//
//  Created by carl on 14/3/2022.
//

import SwiftUI
import UIKit

// Shows the saved photo for a barcode. Barcodes with no photo go straight to the camera instead
// (see ContentView), so this sheet only ever appears for an image that exists.
struct AnalysisView: View {
    var barcode: String
    var image: UIImage
    var onRetake: () -> Void
    @Environment(\.presentationMode) var presentationMode

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                Button(action: onRetake) {
                    Label("Retake Image", systemImage: "camera.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
                .padding()
                .navigationTitle(Text(verbatim: barcode))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Done") { presentationMode.wrappedValue.dismiss() }
                    }
                }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

enum PhotoStore {
    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // Unmarked, upright copies of each photo, named like the photo they belong to. Kept out of
    // Documents so they don't show in the Files app or the rename picker. Renaming redraws the
    // watermark from these, so the photo is only ever compressed once from a clean image.
    private static let originalsURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("originals", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    // Quality of the saved photo, and of the clean copy it can be redrawn from
    private static let photoQuality: CGFloat = 0.7
    private static let originalQuality: CGFloat = 0.9

    private static func originalURL(for photo: URL) -> URL {
        originalsURL.appendingPathComponent(photo.lastPathComponent)
    }

    // Photos used to be saved as .jpeg; renames them to .jpg (skipped if a .jpg of that name exists)
    static func migrateJPEGExtension() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "jpeg" {
            let target = file.deletingPathExtension().appendingPathExtension("jpg")
            if !fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: file, to: target)
                try? fm.moveItem(at: originalURL(for: file), to: originalURL(for: target))
            }
        }
    }

    // A saved photo whose name is exactly this barcode
    static func existingImageURL(for barcode: String) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil)) ?? []
        return files.first {
            ["jpeg", "jpg", "png"].contains($0.pathExtension.lowercased())
                && $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(barcode) == .orderedSame
        }
    }

    // The text a photo's watermark shows: its file name without the extension
    private static func watermarkText(for photo: URL) -> String {
        photo.deletingPathExtension().lastPathComponent
    }

    // Redraws the image so it is upright (bakes in the camera's rotation)
    private static func upright(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    // Draws the barcode in black on a white box at the bottom right corner. Saving and renaming both
    // use this, so a renamed photo's watermark has exactly the same format as a new one.
    private static func watermarked(_ image: UIImage, text: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))

            let fontSize = min(image.size.width, image.size.height) * 0.035
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.black
            ]
            let textSize = (text as NSString).size(withAttributes: attributes)
            let padding = fontSize * 0.4
            let margin = fontSize
            let box = CGRect(
                x: image.size.width - textSize.width - padding * 2 - margin,
                y: image.size.height - textSize.height - padding * 2 - margin,
                width: textSize.width + padding * 2,
                height: textSize.height + padding * 2)
            UIColor.white.setFill()
            UIRectFill(box)
            (text as NSString).draw(at: CGPoint(x: box.minX + padding, y: box.minY + padding), withAttributes: attributes)
        }
    }

    private static func encoded(_ image: UIImage, for url: URL) -> Data? {
        url.pathExtension.lowercased() == "png" ? image.pngData() : image.jpegData(compressionQuality: photoQuality)
    }

    // Saves the photo as <barcode>.jpg (plus its unmarked copy) and, when the websocket is enabled,
    // sends it to the computer as one "image" event. `completion` runs on the main thread with
    // whether the photo was saved and how the server answered, once any sending has finished.
    static func save(_ photo: UIImage, barcode: String,
                     completion: @escaping (_ saved: Bool, _ upload: ImageUploadResult) -> Void) {
        let createdAt = Date()
        // Drawing and encoding a full-size photo takes a moment; keep it off the main thread
        DispatchQueue.global(qos: .userInitiated).async {
            let finish: (Bool, ImageUploadResult) -> Void = { saved, upload in
                DispatchQueue.main.async { completion(saved, upload) }
            }
            let path = documentsURL.appendingPathComponent(barcode + ".jpg")
            // A retake overwrites the photo it replaces
            guard let image = writeNewPhoto(photo, to: path, replacing: true) else {
                print("save image error")
                finish(false, .notSent)
                return
            }
            // A retake replaces the old photo, which may have a different extension. A name that
            // differs only in letter case is the same file (already overwritten above), so keep it.
            if let old = existingImageURL(for: barcode),
               old.lastPathComponent.caseInsensitiveCompare(path.lastPathComponent) != .orderedSame {
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.removeItem(at: originalURL(for: old))
            }

            guard SocketIOManager.shared.isEnabled, let sendData = image.jpegData(compressionQuality: 0.5) else {
                finish(true, .notSent)
                return
            }
            DispatchQueue.main.async {
                SocketIOManager.shared.sendImage(barcode: barcode, imageData: sendData, createdAt: createdAt) { upload in
                    finish(true, upload)
                }
            }
        }
    }

    // Watermarks the photo with the file's name and writes it, plus the unmarked copy a later rename
    // redraws from. Returns the watermarked image, or nil if it couldn't be saved.
    private static func writeNewPhoto(_ photo: UIImage, to destination: URL, replacing: Bool) -> UIImage? {
        let base = upright(photo)
        let image = watermarked(base, text: watermarkText(for: destination))
        guard let data = encoded(image, for: destination) else { return nil }
        do {
            try data.write(to: destination, options: replacing ? [] : .withoutOverwriting)
        } catch {
            return nil
        }
        // Without this the photo still works; only a later rename can't redraw its watermark
        if let originalData = base.jpegData(compressionQuality: originalQuality) {
            try? originalData.write(to: originalURL(for: destination), options: .atomic)
        }
        ThumbnailLoader.shared.storeThumbnail(fromJPEG: data, savedAt: destination)
        return image
    }

    // Folder the app's photos are saved in (shown as "Scanner" in the Files app)
    static var folderURL: URL { documentsURL }

    // Saves a copy of a photo picked from the photo album into the app's folder under the given
    // name, watermarked with that name. The photo in the album itself is never touched.
    // `completion` runs on the main thread with whether it was saved.
    static func importPhoto(_ photo: UIImage, to destination: URL, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Never replaces an existing photo of the same name
            let saved = writeNewPhoto(photo, to: destination, replacing: false) != nil
            DispatchQueue.main.async { completion(saved) }
        }
    }

    enum RenameResult {
        // The file was renamed and its watermark redrawn with the new name
        case renamed
        // Renamed, but the photo has no unmarked copy (taken before these were kept), so its
        // watermark still shows the old name
        case renamedWatermarkUnchanged
        case failed
    }

    // Renames a photo and redraws its watermark to show the new name. The new file is written in
    // full before the old one is removed, so a failure leaves the original photo untouched.
    // `completion` runs on the main thread.
    static func rename(_ url: URL, to destination: URL, completion: @escaping (RenameResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = performRename(url, to: destination)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func performRename(_ url: URL, to destination: URL) -> RenameResult {
        let fm = FileManager.default
        let oldOriginal = originalURL(for: url)

        guard let original = UIImage(contentsOfFile: oldOriginal.path) else {
            // No clean copy to redraw from: rename the file only
            do {
                try fm.moveItem(at: url, to: destination)
                return .renamedWatermarkUnchanged
            } catch {
                return .failed
            }
        }

        let image = watermarked(original, text: watermarkText(for: destination))
        guard let data = encoded(image, for: destination) else { return .failed }
        do {
            // Fails instead of replacing if a file of that name has appeared in the meantime
            try data.write(to: destination, options: .withoutOverwriting)
        } catch {
            return .failed
        }
        do {
            try fm.removeItem(at: url)
        } catch {
            // Couldn't remove the old photo; undo so there aren't two copies
            try? fm.removeItem(at: destination)
            return .failed
        }
        try? fm.moveItem(at: oldOriginal, to: originalURL(for: destination))
        ThumbnailLoader.shared.storeThumbnail(fromJPEG: data, savedAt: destination)
        return .renamed
    }
}

struct AnalysisView_Previews: PreviewProvider {
    static var previews: some View {
        AnalysisView(barcode: "NO_BARCODE", image: UIImage(), onRetake: {})
    }
}

struct ViewDidLoadModifier: ViewModifier {
    @State private var didLoad = false
    private let action: (() -> Void)?

    init(perform action: (() -> Void)? = nil) {
        self.action = action
    }

    func body(content: Content) -> some View {
        content.onAppear {
            if didLoad == false {
                didLoad = true
                action?()
            }
        }
    }
}

extension View {
    func onLoad(perform action: (() -> Void)? = nil) -> some View {
        modifier(ViewDidLoadModifier(perform: action))
    }
}
