//
//  ContentView.swift
//  Scanner
//
//  Created by carl on 14/3/2022.
//

import SwiftUI
import AVFoundation
import AlertToast

// A message shown in a native alert, optionally running something once it is dismissed
struct AppAlert: Identifiable {
    let id = UUID()
    let message: String
    var onDismiss: (() -> Void)?
}

// What feeds the barcode/name box: typing, the camera, or speech
enum InputMode { case text, scan, voice }

// The look of the Text / Scan / Voice buttons: grey until chosen, coloured while active
struct ModeButtonLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    let active: Bool
    var color: Color = .blue

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.subheadline)
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundColor(active ? .white : .secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(active ? color : Color(.systemGray5))
        .cornerRadius(10)
    }
}

struct ContentView: View {
    // The barcode passed to the photo screen, taken from the text box when "Take Photo" is pressed
    @State var bc: String = ""
    @State private var textInput: String = ""
    @State var scanSuccess: Bool = false

    @ObservedObject var serverModel: ServerModel
    // false while another tab is showing, so the camera is switched off
    var isActive: Bool = true
    @ObservedObject var socketManager = SocketIOManager.shared
    @StateObject private var speech = SpeechManager()
    // Keyboard while typing; a blinking cursor without the keyboard while scanning or listening
    @State private var fieldFocus: BarcodeTextField.Focus = .none
    @State private var mode: InputMode = .text
    // The image shown for a barcode that already has a photo
    @State private var existingImage: UIImage?
    @State private var showCamera = false
    // Set while the photo sheet closes so the camera can reopen for the same barcode
    @State private var retaking = false
    @State private var capturedImage: UIImage?
    // The most recent code the camera read, shown on the scanner view
    @State private var scannedCode: String = ""

    @State private var alert: AppAlert?
    // Self-dismissing toast shown after a photo is saved
    @State private var showSavedToast = false
    @State private var showSettings: Bool = false

    var body: some View {
        NavigationView {
            // The "Scanner" header (with the connection dot and settings button) is hidden for now;
            // add `header` back at the top of this stack to show it again
            VStack(spacing: 12) {
                Text(verbatim: DeviceID.current)
                    .font(.caption)
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .textSelection(.enabled)
                scannerView
                textEntryRow
                modeButtons
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .navigationBarHidden(true)
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $scanSuccess) {
                AnalysisView(barcode: bc, image: existingImage ?? UIImage(), onRetake: retakeImage)
                    .onDisappear {
                        if retaking { retaking = false } else { finishEntry() }
                    }
            }
            // The camera takes over the whole screen rather than sliding up as a sheet
            .fullScreenCover(isPresented: $showCamera) {
                PhotoCaptureView(showImagePicker: $showCamera, image: $capturedImage)
                    .ignoresSafeArea(.all)
                    .background(Color.black.ignoresSafeArea())
            }
            .onChange(of: capturedImage) { image in
                guard let image = image else { return }
                capturedImage = nil
                PhotoStore.save(image, barcode: bc) { saved, upload in
                    // The camera sheet is still closing; presenting right away would be dropped
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if saved {
                            finishEntry()
                            if let message = uploadAlertMessage(for: upload) {
                                alert = AppAlert(message: message)
                            } else {
                                showSavedToast = true
                            }
                        } else {
                            alert = AppAlert(message: String(localized: "Could not save photo"))
                        }
                    }
                }
            }
            .alert(item: $alert) { item in
                Alert(title: Text(verbatim: item.message), dismissButton: .default(Text("OK")))
            }
            .toast(isPresenting: $showSavedToast, duration: 1.5) {
                AlertToast(displayMode: .alert, type: .complete(.green),
                           title: String(localized: "Photo saved successfully"))
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        // Start in text mode without raising the keyboard; only the "Text" button does that
        .onAppear { setMode(.text, focus: false) }
        .onChange(of: fieldFocus) { focus in
            // Tapping the text box means the user wants to type
            if focus == .keyboard && mode != .text { setMode(.text, focus: true) }
        }
        .onChange(of: speech.transcript) { transcript in
            // Show what is heard as it is recognised
            if mode == .voice { textInput = transcript.filter { !$0.isWhitespace } }
        }
        .onChange(of: speech.isListening) { listening in
            // Voice entry finished (or stopped): go back to editing the text
            if !listening && mode == .voice { setMode(.text, focus: false) }
        }
        .onChange(of: speech.state) { state in
            if case .unavailable = state, mode == .voice { setMode(.text, focus: false) }
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 8) {
            Text("Scanner")
                .font(.title)
                .fontWeight(.bold)
            Circle()
                .fill(!socketManager.isEnabled ? Color.gray :
                      socketManager.connectionStatus == .connected ? Color.green :
                      socketManager.connectionStatus == .connecting ? Color.yellow : Color.red)
                .frame(width: 12, height: 12)
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title2)
                    .padding(8)
            }
            .accessibilityLabel(Text("Settings"))
        }
        .padding(.top, 8)
    }

    private var scannerView: some View {
        Group {
            if isActive && !scanSuccess {
                CameraScannerView(scanning: mode == .scan) { type, string in
                    handleScan(type: type, string: string)
                }
                .overlay(
                    // Viewfinder
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(mode == .scan ? 0.9 : 0.4), lineWidth: 3)
                        .frame(width: 180, height: 180)
                        .allowsHitTesting(false)
                )
                .overlay(alignment: .bottom) {
                    if !scannedCode.isEmpty {
                        Text(verbatim: scannedCode)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.6))
                            .cornerRadius(8)
                            .padding(.bottom, 8)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Color.black.opacity(0.1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var textEntryRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BarcodeTextField(placeholder: String(localized: "Enter barcode"),
                                 text: $textInput,
                                 focus: $fieldFocus,
                                 onSubmit: takePhoto)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: takePhoto) {
                    Text("Submit")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }
            if case .unavailable(let message) = speech.state {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modeButtons: some View {
        HStack(spacing: 8) {
            modeButton("Text", systemImage: "keyboard", target: .text)
            modeButton("Scan", systemImage: "barcode.viewfinder", target: .scan)
            modeButton(speech.isListening ? "Stop" : "Voice",
                       systemImage: speech.isListening ? "stop.circle.fill" : "mic.fill",
                       target: .voice)
        }
        // Keeps the labelled buttons on one line at larger text sizes
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    // Grey until chosen, blue while it is the active input mode
    private func modeButton(_ title: LocalizedStringKey, systemImage: String, target: InputMode) -> some View {
        Button {
            // Pressing an active Scan/Voice button again turns it off without raising the keyboard;
            // only pressing "Text" itself brings the keyboard up
            if mode == target && target != .text {
                setMode(.text, focus: false)
            } else {
                setMode(target, focus: target == .text)
            }
        } label: {
            ModeButtonLabel(title: title, systemImage: systemImage, active: mode == target)
        }
    }

    // MARK: - Actions

    // Switches what feeds the text box: typing, the camera, or speech.
    // `focus` raises the keyboard when switching to text mode. Scan and voice show a blinking
    // cursor in the text box (no keyboard) to show where the result goes.
    private func setMode(_ newMode: InputMode, focus: Bool) {
        if newMode != .voice && speech.isListening { speech.stop() }
        mode = newMode
        switch newMode {
        case .text:
            fieldFocus = focus ? .keyboard : .none
        case .scan:
            scannedCode = ""
            fieldFocus = .cursor
        case .voice:
            fieldFocus = .cursor
            speech.start()
        }
    }

    private func applyBarcode(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        textInput = trimmed
    }

    private func takePhoto() {
        fieldFocus = .none
        if speech.isListening { speech.stop() }
        // The text box is the barcode
        let trimmed = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alert = AppAlert(message: String(localized: "Enter or scan a barcode first"))
            return
        }
        bc = trimmed
        // A barcode with a saved photo shows it; otherwise go straight to the camera
        if let url = PhotoStore.existingImageURL(for: trimmed),
           let image = ImageDecoder.downsampled(at: url, maxPixel: 2000) {
            existingImage = image
            scanSuccess = true
        } else {
            showCamera = true
        }
    }

    // An alert for a server reply the user should know about; nil when the plain "saved" toast is enough
    private func uploadAlertMessage(for upload: ImageUploadResult) -> String? {
        switch upload {
        case .notSent, .notConnected:
            // Saved on the phone only; the connection dot shows the websocket state
            return nil
        case .stored(_, let duplicate, let warnings):
            var lines: [String] = []
            if duplicate { lines.append(String(localized: "This image was already uploaded.")) }
            lines.append(contentsOf: warnings)
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .rejected(let error):
            return String(localized: "Server rejected the image: \(error)")
        case .timedOut:
            return String(localized: "Photo saved, but the server did not respond.")
        case .invalidResponse:
            return String(localized: "Photo saved, but the server's reply was not understood.")
        }
    }

    private func retakeImage() {
        retaking = true
        scanSuccess = false
        // The photo sheet is still closing; presenting the camera right away would be dropped
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showCamera = true }
    }

    // Back to a clean text entry once a barcode has been dealt with
    private func finishEntry() {
        bc = ""
        textInput = ""
        scannedCode = ""
        existingImage = nil
        speech.transcript = ""
        setMode(.text, focus: false)
    }

    private func handleScan(type: AVMetadataObject.ObjectType, string: String) {
        print("Found code: \(string)")

        if type == .qr && isSocketIOURL(string) {
            guard socketManager.isEnabled else { return }
            serverModel.serverUrl = string

            DispatchQueue.main.async {
                if let url = URL(string: serverModel.serverUrl) {
                    SocketIOManager.shared.connect(url: url) { isConnected in
                        if isConnected {
                            alert = AppAlert(message: String(localized: "Connection successful"))
                            SocketIOManager.shared.sendMessage(msgType: "message", message: "Hello from " + UIDevice.current.name)
                        } else {
                            alert = AppAlert(message: String(localized: "Connection failed"))
                        }
                    }
                } else {
                    print("Invalid URL")
                }
            }
        } else {
            applyBarcode(string)
            scannedCode = string
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    func isSocketIOURL(_ urlString: String) -> Bool {
        let pattern = #"^https?:\/\/[\w\-\.]+(:\d+)?(\/[^\s]*)?$"#
        let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        let range = NSRange(location: 0, length: urlString.utf16.count)
        return regex?.firstMatch(in: urlString, options: [], range: range) != nil
    }
}

extension View {
    // Dragging the page down closes the keyboard (iOS 16+; older versions use the Done button / tap)
    @ViewBuilder func dismissKeyboardOnScroll() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }
}

struct SettingsView: View {
    @ObservedObject var socketManager = SocketIOManager.shared
    @Environment(\.presentationMode) var presentationMode

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Enable connection to websocket allows scanner to send scanner barcode and images to a computer.")) {
                    Toggle("Enable connection to websocket", isOn: $socketManager.isEnabled)
                }
            }
            .navigationTitle("Settings")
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

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(serverModel: ServerModel())
    }
}
