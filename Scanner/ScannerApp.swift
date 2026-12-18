//
//  ScannerApp.swift
//  Scanner
//
//  Created by carl on 14/3/2022.
//

import SwiftUI

@main
struct ScannerApp: App {
    @State private var selectedTab = 0

    init() {
        // Older photos were saved as .jpeg; switch them to .jpg before anything lists them
        PhotoStore.migrateJPEGExtension()
        // Build thumbnails for existing photos now, so the photo grid doesn't have to on first open
        ThumbnailLoader.shared.generateMissingThumbnails()
        // Make this device's permanent upload id on first launch
        _ = DeviceID.current
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                ContentView(serverModel: ServerModel(), isActive: selectedTab == 0)
                    .tag(0)
                    .tabItem {
                        Label("Take a Picture", systemImage: "camera")
                    }
                // FileView (the photo grid) is kept but hidden from the tab bar for now
                ModifyView { selectedTab = 0 }
                    .tag(2)
                    .tabItem {
                        Label("Modify", systemImage: "pencil")
                    }
            }
        }
    }
}
