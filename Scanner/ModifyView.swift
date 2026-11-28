//
//  ModifyView.swift
//  Scanner
//

import SwiftUI
import UniformTypeIdentifiers

// Renames a photo from the app's folder: pick it, see it, type a new name
struct ModifyView: View {
    // Called after a successful rename so the app can return to the camera tab
    var onRenamed: () -> Void

    @State private var showPicker = false
    @State private var selected: URL?
    @State private var showNotOwnedAlert = false

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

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
                    showPicker = true
                } label: {
                    Label("Select Photo", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .navigationTitle(Text("Modify"))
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
            .sheet(item: $selected) { url in
                RenameSheet(url: url) {
                    selected = nil
                    onRenamed()
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func handlePicked(_ url: URL) {
        // Only files the app saved can be renamed here; anything else is left untouched
        let inAppFolder = url.resolvingSymlinksInPath().path
            .hasPrefix(documentsURL.resolvingSymlinksInPath().path + "/")
        if inAppFolder {
            // The picker is still dismissing; presenting right away is silently dropped
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { selected = url }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showNotOwnedAlert = true }
        }
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

private struct RenameSheet: View {
    let url: URL
    var onDone: () -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var newName = ""
    @State private var finished = false
    @State private var alert: AppAlert?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                if let image = ImageDecoder.downsampled(at: url, maxPixel: 1200) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .cornerRadius(12)
                }
                Text(verbatim: url.lastPathComponent)
                    .font(.body.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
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
                        Text("Submit").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(finished)
                Spacer(minLength: 0)
            }
            .padding()
            .contentShape(Rectangle())
            .onTapGesture { focused = false }
            .alert(item: $alert) { item in
                Alert(title: Text(verbatim: item.message),
                      dismissButton: .default(Text("OK"), action: item.onDismiss))
            }
            .navigationTitle(Text("Modify"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func fail(_ message: String) {
        alert = AppAlert(message: message)
    }

    private func submit() {
        focused = false
        guard !finished else { return }
        // Path separators and colons aren't valid in a single file name
        let name = newName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: ":", with: "")
        guard !name.isEmpty else {
            fail(String(localized: "Enter a new name"))
            return
        }
        let destination = url.deletingLastPathComponent()
            .appendingPathComponent(name)
            .appendingPathExtension(url.pathExtension)
        guard destination != url else {
            fail(String(localized: "That is already the name"))
            return
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            fail(String(localized: "A photo with that name already exists"))
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            finished = true
            // Return to the camera tab once the success alert is dismissed
            alert = AppAlert(message: String(localized: "Renamed successfully"), onDismiss: onDone)
        } catch {
            fail(String(localized: "Rename failed"))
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
