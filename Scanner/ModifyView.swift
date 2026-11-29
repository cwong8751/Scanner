//
//  ModifyView.swift
//  Scanner
//

import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

// A photo chosen on the Modify tab: one already in the app's folder (to rename), or one from the
// photo album (to name, watermark and save a copy of into the app's folder)
struct PickedPhoto: Identifiable {
    enum Source {
        case file(URL)
        case album(UIImage, suggestedName: String?)
    }
    let id = UUID()
    let source: Source
}

// Renames a photo from the app's folder, or brings in a copy of one from the photo album
struct ModifyView: View {
    // Called after a successful rename or save so the app can return to the camera tab
    var onRenamed: () -> Void

    @State private var showSourceChoice = false
    @State private var showPicker = false
    @State private var showAlbumPicker = false
    @State private var selected: PickedPhoto?
    @State private var showNotOwnedAlert = false
    // A photo picked from the album is still loading (it may be downloading from iCloud)
    @State private var loadingAlbumPhoto = false
    @State private var showLoadFailedAlert = false

    private var documentsURL: URL { PhotoStore.folderURL }

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 60))
                    .foregroundColor(.secondary)
                Text("Choose a photo to rename")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button {
                    showSourceChoice = true
                } label: {
                    Label("Select Photo", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(loadingAlbumPhoto)
                if loadingAlbumPhoto {
                    ProgressView("Loading photo…")
                        .font(.subheadline)
                }
            }
            .padding()
            .navigationTitle(Text("Modify"))
            .confirmationDialog("Choose a photo from", isPresented: $showSourceChoice, titleVisibility: .visible) {
                Button("Files") { showPicker = true }
                Button("Photo Album") { showAlbumPicker = true }
                Button("Cancel", role: .cancel) {}
            }
            .alert(isPresented: $showNotOwnedAlert) {
                Alert(title: Text("Cannot modify this file"),
                      message: Text("You cannot modify files that are not owned by Scanner."),
                      dismissButton: .default(Text("OK")))
            }
            .sheet(isPresented: $showPicker) {
                PhotoFilePicker(directory: documentsURL) { url in
                    handlePicked(url)
                }
            }
            .sheet(isPresented: $showAlbumPicker) {
                PhotoAlbumPicker { provider in
                    showAlbumPicker = false
                    handleAlbumPick(provider)
                }
                .ignoresSafeArea()
            }
            .sheet(item: $selected) { photo in
                RenameSheet(photo: photo) {
                    selected = nil
                    onRenamed()
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        // Kept on a different view from the alert above: two alerts on one view don't both work on iOS 15
        .alert(isPresented: $showLoadFailedAlert) {
            Alert(title: Text("Could not load photo"), dismissButton: .default(Text("OK")))
        }
    }

    private func handlePicked(_ url: URL) {
        // Only files the app saved can be renamed here; anything else is left untouched
        let inAppFolder = url.resolvingSymlinksInPath().path
            .hasPrefix(documentsURL.resolvingSymlinksInPath().path + "/")
        if inAppFolder {
            // The picker is still dismissing; presenting right away is silently dropped
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { selected = PickedPhoto(source: .file(url)) }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showNotOwnedAlert = true }
        }
    }

    // Loads the photo picked from the album. Only a copy is used; the album is never changed.
    private func handleAlbumPick(_ provider: NSItemProvider?) {
        guard let provider = provider else { return } // Cancelled
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showLoadFailedAlert = true }
            return
        }
        let suggestedName = provider.suggestedName
        loadingAlbumPhoto = true
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            // Back on the main thread, after giving the picker time to finish closing
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                loadingAlbumPhoto = false
                if let image = object as? UIImage {
                    selected = PickedPhoto(source: .album(image, suggestedName: suggestedName))
                } else {
                    showLoadFailedAlert = true
                }
            }
        }
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

// Names a picked photo. A file from the app's folder is renamed (its watermark redrawn); a photo
// from the album is watermarked with the name and saved as a new file in the app's folder.
private struct RenameSheet: View {
    let photo: PickedPhoto
    var onDone: () -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var newName = ""
    @State private var finished = false
    @State private var alert: AppAlert?
    @FocusState private var focused: Bool
    // Whether the keyboard was showing when Submit was pressed
    @State private var keyboardWasUp = false
    // The file once it has been renamed or saved
    @State private var resultURL: URL?
    @State private var preview: UIImage?
    // A rename or save (and watermark drawing) is in progress
    @State private var working = false

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png"]

    private var fileURL: URL? {
        if case .file(let url) = photo.source { return url }
        return nil
    }

    // The file currently shown: the result once done, otherwise the picked file (nil for an album photo)
    private var shownURL: URL? { resultURL ?? fileURL }

    // Name the box starts with: the file's full name, or the album photo's name as a .jpg
    private var initialName: String {
        switch photo.source {
        case .file(let url):
            return url.lastPathComponent
        case .album(_, let suggestedName):
            guard let name = suggestedName, !name.isEmpty else { return "" }
            return (name as NSString).deletingPathExtension + ".jpg"
        }
    }

    // Added when the typed name has no image extension
    private var defaultExtension: String {
        if let url = fileURL, Self.imageExtensions.contains(url.pathExtension.lowercased()) {
            return url.pathExtension
        }
        return "jpg"
    }

    private var headerName: String {
        if let url = shownURL { return url.lastPathComponent }
        if case .album(_, let suggestedName) = photo.source, let name = suggestedName { return name }
        return ""
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                if let image = preview {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
                if fileURL == nil && resultURL == nil {
                    // A copy is saved; the photo in the album stays as it is
                    Label("From Photo Album", systemImage: "photo.on.rectangle")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if !headerName.isEmpty {
                    Text(verbatim: headerName)
                        .font(.body.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                HStack(spacing: 8) {
                    TextField("New name", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Done") { focused = false }
                            }
                        }
                    Button(action: submit) {
                        ZStack {
                            // Keeps the button's width while the spinner shows
                            Text("Submit").font(.subheadline.weight(.semibold)).opacity(working ? 0 : 1)
                            if working { ProgressView().tint(.white) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(finished || working)
                Spacer(minLength: 0)
            }
            .padding()
            // Start with the full current file name, extension included, ready to edit
            .onAppear {
                if newName.isEmpty { newName = initialName }
                if preview == nil { loadPreview() }
            }
            .contentShape(Rectangle())
            .onTapGesture { focused = false }
            .navigationTitle(Text("Modify"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert(alert?.message ?? "",
               isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }),
               presenting: alert) { item in
            Button("OK", role: .cancel) { item.onDismiss?() }
        }
    }

    // Decoded once, at screen size, rather than on every redraw of the sheet
    private func loadPreview() {
        let target = shownURL
        let source = photo.source
        DispatchQueue.global(qos: .userInitiated).async {
            var image: UIImage?
            if let target = target {
                image = ImageDecoder.downsampled(at: target, maxPixel: 1200)
            } else if case .album(let full, _) = source {
                let scale = min(1, 1200 / max(full.size.width, full.size.height, 1))
                image = full.preparingThumbnail(of: CGSize(width: full.size.width * scale,
                                                           height: full.size.height * scale)) ?? full
            }
            DispatchQueue.main.async { preview = image }
        }
    }

    private func fail(_ message: String) {
        present(AppAlert(message: message))
    }

    // An alert presented while the keyboard (and its toolbar) is still closing comes up with its
    // button greyed out and can't be dismissed, so wait for the keyboard to go away first
    private func present(_ item: AppAlert) {
        if keyboardWasUp {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { alert = item }
        } else {
            alert = item
        }
    }

    private func submit() {
        keyboardWasUp = focused
        focused = false
        guard !finished, !working else { return }
        // Path separators and colons aren't valid in a single file name
        let name = newName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: ":", with: "")
        guard !name.isEmpty else {
            fail(String(localized: "Enter a new name"))
            return
        }
        // The name is the full file name. Without an image extension (e.g. "ABC" or "1.5mm"),
        // the default one is added.
        let typedExtension = (name as NSString).pathExtension.lowercased()
        let fileName = Self.imageExtensions.contains(typedExtension) ? name : name + "." + defaultExtension
        let folder = fileURL?.deletingLastPathComponent() ?? PhotoStore.folderURL
        let destination = folder.appendingPathComponent(fileName)
        if let url = fileURL, destination == url {
            fail(String(localized: "That is already the name"))
            return
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            fail(String(localized: "A photo with that name already exists"))
            return
        }
        working = true
        switch photo.source {
        case .file(let url):
            // Renames the file and redraws its watermark with the new name
            PhotoStore.rename(url, to: destination) { result in
                switch result {
                case .renamed:
                    succeed(destination, message: String(localized: "Renamed successfully"))
                case .renamedWatermarkUnchanged:
                    succeed(destination, message: String(localized: "Renamed. This photo was taken before watermarks could be updated, so its watermark still shows the old name."))
                case .failed:
                    working = false
                    fail(String(localized: "Rename failed"))
                }
            }
        case .album(let image, _):
            // Saves a watermarked copy into the app's folder; the album photo is left as it is
            PhotoStore.importPhoto(image, to: destination) { saved in
                if saved {
                    succeed(destination, message: String(localized: "Saved to the Scanner folder"))
                } else {
                    working = false
                    fail(String(localized: "Save failed"))
                }
            }
        }
    }

    private func succeed(_ destination: URL, message: String) {
        working = false
        finished = true
        // Show the resulting photo (with its watermark) behind the alert
        resultURL = destination
        loadPreview()
        // Return to the camera tab once the success alert is dismissed
        present(AppAlert(message: message, onDismiss: onDone))
    }
}

// The system photo picker, one photo at a time. It runs outside the app, so no photo library
// permission is needed and the app only ever receives a copy of the chosen photo.
private struct PhotoAlbumPicker: UIViewControllerRepresentable {
    // Gets the chosen photo, or nil when the picker is cancelled
    let onPick: (NSItemProvider?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (NSItemProvider?) -> Void
        init(onPick: @escaping (NSItemProvider?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPick(results.first?.itemProvider)
        }
    }
}

// System file picker opened at the app's folder, limited to images
private struct PhotoFilePicker: UIViewControllerRepresentable {
    let directory: URL
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: false)
        picker.directoryURL = directory
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }
    }
}
