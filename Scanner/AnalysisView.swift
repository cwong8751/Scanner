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
                    .cornerRadius(12)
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

    // A saved photo whose name is exactly this barcode
    static func existingImageURL(for barcode: String) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil)) ?? []
        return files.first {
            ["jpeg", "jpg", "png"].contains($0.pathExtension.lowercased())
                && $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(barcode) == .orderedSame
        }
    }

    // Draws the barcode in black on a white box at the bottom right corner. Redrawing also bakes in
    // the camera's rotation, so the saved file is upright.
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

    // Saves the photo as <barcode>.jpeg and, when the websocket is enabled, sends it to the computer.
    // `completion` gets whether the photo was saved, once any sending has finished.
    static func save(_ photo: UIImage, barcode: String, completion: @escaping (Bool) -> Void) {
        let image = watermarked(photo, text: barcode)
        guard let imageData = image.jpegData(compressionQuality: 0.7) else {
            print("image is not sent")
            completion(false)
            return
        }
        let path = documentsURL.appendingPathComponent(barcode + ".jpeg")
        guard (try? imageData.write(to: path)) != nil else {
            print("save image error")
            completion(false)
            return
        }
        ThumbnailLoader.shared.storeThumbnail(fromJPEG: imageData, savedAt: path)
        // A retake replaces the old photo, which may have a different extension or letter case
        if let old = existingImageURL(for: barcode), old.lastPathComponent != path.lastPathComponent {
            try? FileManager.default.removeItem(at: old)
        }

        if SocketIOManager.shared.isEnabled, let sendData = image.jpegData(compressionQuality: 0.5) {
            SocketIOManager.shared.sendMessage(msgType: "barcode", message: barcode)
            SocketIOManager.shared.sendMessageWithAck(msgType: "image", message: sendData.base64EncodedString()) {
                DispatchQueue.main.async { completion(true) }
            }
        } else {
            DispatchQueue.main.async { completion(true) }
        }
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
