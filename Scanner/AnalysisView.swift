//
//  AnalysisView.swift
//  Scanner
//
//  Created by carl on 14/3/2022.
//

import SwiftUI
import UIKit
import AlertToast

struct AnalysisView: View {
    var barcode: String
    @State var fileStatus: String = String(localized: "Searching for image...")
    @State var takePhoto: Bool = false
    @State private var showImagePicker: Bool = false
    @State private var image: UIImage? = nil
    @State private var showSuccessAlert = false
    @State private var imageAddress: UIImage? = nil
    @Environment(\.presentationMode) var presentationMode

    var body: some View {
        NavigationView{
            VStack{
                Spacer()
                Text(barcode)
                    .navigationTitle("Barcode Analysis")
                    .navigationBarTitleDisplayMode(.inline)
                    .font(.system(size: 40))
                    .onLoad{
                        let fileManager = FileManager.default
                        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        let folderContents = try? fileManager.contentsOfDirectory(atPath: documentsURL.path)
                        var fileFound = false

                        for i in folderContents ?? [] {
                            if i.contains(barcode) {
                                fileFound = true
                                fileStatus = String(localized: "Image found")
                                let fpath = documentsURL.path + "/" + i
                                let fpathURL = URL(fileURLWithPath: fpath)

                                do {
                                    let data = try Data(contentsOf: fpathURL)
                                    imageAddress = UIImage(data: data)
                                } catch {
                                    print(error)
                                }
                                break
                            }
                        }

                        if !fileFound {
                            fileStatus = String(localized: "No image found")
                            takePhoto = true
                        }
                    }

                if imageAddress != nil {
                    Image(uiImage: imageAddress!)
                        .resizable()
                }

                Text(fileStatus)

                Spacer()

                if takePhoto {
                    Button(action: {
                        self.showImagePicker = true
                    }) {
                        Text("Take Photo")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding()
                            .background(Color.blue)
                            .cornerRadius(10)
                            .buttonStyle(DefaultButtonStyle())
                    }

                    Spacer()
                }

            }.sheet(isPresented: $showImagePicker) {
                PhotoCaptureView(showImagePicker: $showImagePicker, image: $image)
                    .ignoresSafeArea(.all)
            }
            .toast(isPresenting: $showSuccessAlert) {
                AlertToast(type: .regular, title: String(localized: "Photo saved successfully"))
            }
            .onChange(of: image) { img in saveImage() }
        }.navigationViewStyle(StackNavigationViewStyle())
    }

    func saveImage() {
        let imageData = image?.jpegData(compressionQuality: 0.7)
        let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(barcode + ".jpeg")

        if (try? imageData?.write(to: path)) != nil {
            showSuccessAlert = true

            if let convImage = imageData?.base64EncodedString() {
                print(barcode)

                if let _ = image?.jpegData(compressionQuality: 0.5) {
                    SocketIOManager.shared.sendMessage(msgType: "barcode", message: barcode)
                    SocketIOManager.shared.sendMessageWithAck(msgType: "image", message: convImage) {
                        DispatchQueue.main.async {
                            self.presentationMode.wrappedValue.dismiss()
                        }
                    }
                }
            } else {
                print("image is not sent")
                DispatchQueue.main.async {
                    presentationMode.wrappedValue.dismiss()
                }
            }
        } else {
            print("save image error")
        }
    }
}

struct AnalysisView_Previews: PreviewProvider {
    static var previews: some View {
        AnalysisView(barcode: "NO_BARCODE")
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
