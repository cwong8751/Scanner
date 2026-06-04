//
//  ContentView.swift
//  Scanner
//
//  Created by carl on 14/3/2022.
//

import SwiftUI
import CodeScanner
import AlertToast

struct ContentView: View {
    @State var bc: String = ""
    @State var scanSuccess: Bool = false
    @State var stopScanner: Bool = false

    @ObservedObject var serverModel: ServerModel
    @ObservedObject var socketManager = SocketIOManager.shared

    @State private var showErrorAlert: Bool = false
    @State private var showSuccessAlert: Bool = false
    @State private var errorString: String = ""
    @State private var successString: String = ""

    var body: some View {
        NavigationView {
            VStack {
                HStack {
                    Spacer()
                    VStack {
                        HStack(spacing: 8) {
                            Text("Scanner")
                                .font(.title)
                                .fontWeight(.bold)
                            Circle()
                                .fill(socketManager.connectionStatus == .connected ? Color.green :
                                      socketManager.connectionStatus == .connecting ? Color.yellow : Color.red)
                                .frame(width: 12, height: 12)
                        }
                        Text("To connect to the websocket server, scan the qr-code provided by the scanner-server.")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    Spacer()
                }
                .padding(.top, 15)
                .padding(.horizontal, 10)

                if #available(iOS 15.0, *) {
                    TextField("Enter barcode", text: $bc)
                        .textFieldStyle(.roundedBorder)
                        .padding()
                        .onSubmit {
                            scanSuccess = true
                        }
                }

                if !stopScanner {
                    CodeScannerView(codeTypes: [.code128, .qr], scanMode: .oncePerCode, showViewfinder: true) { response in
                        switch response {
                        case .success(let result):
                            print("Found code: \(result.string)")

                            if result.type == .qr && isSocketIOURL(result.string) {
                                serverModel.serverUrl = result.string
                                print(serverModel.serverUrl)
                                
                                DispatchQueue.main.async {
                                    if let url = URL(string: serverModel.serverUrl) {
                                        SocketIOManager.shared.connect(url: url) { isConnected in
                                            if isConnected {
                                                successString = String(localized: "Connection successful")
                                                showSuccessAlert = true
                                                SocketIOManager.shared.sendMessage(msgType: "message", message: "Hello from " + UIDevice.current.name)
                                            } else {
                                                errorString = String(localized: "Connection failed")
                                                showErrorAlert = true
                                            }
                                        }
                                    } else {
                                        print("Invalid URL")
                                    }
                                }
                            }
                            else if result.type == .code128 || result.type == .qr {
                                scanSuccess = true
                                stopScanner = true
                                bc = result.string
                            }
                            else{
                                // do nothing
                            }

                        case .failure(let error):
                            print(error.localizedDescription)
                        }
                    }
                    .edgesIgnoringSafeArea(.bottom)
                }

                HStack {
                    Text(bc)
                        .font(.system(size: 30))
                }
                .padding()
            }
            .sheet(isPresented: $scanSuccess) {
                AnalysisView(barcode: bc)
                    .onDisappear {
                        bc = ""
                        stopScanner = false
                    }
            }
            .toast(isPresenting: $showErrorAlert, duration: 2.0) {
                AlertToast(displayMode: .alert, type: .error(Color.red), title: errorString)
            }
            .toast(isPresenting: $showSuccessAlert, duration: 2.0) {
                AlertToast(displayMode: .alert, type: .systemImage("checkmark", Color.green), title: successString)
            }
            .padding(.top, 10)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    func isSocketIOURL(_ urlString: String) -> Bool {
        let pattern = #"^https?:\/\/[\w\-\.]+(:\d+)?(\/[^\s]*)?$"#
        let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        let range = NSRange(location: 0, length: urlString.utf16.count)
        return regex?.firstMatch(in: urlString, options: [], range: range) != nil
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(serverModel: ServerModel())
    }
}
