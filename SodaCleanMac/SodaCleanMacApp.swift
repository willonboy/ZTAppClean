//
//  SodaCleanMacApp.swift
//  SodaCleanMac
//
//  Created by zt on 2026/12/17.
//

import AppKit
import SwiftUI

final class SodaCleanMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MacCleanerModel.cleanupDefaultPreviewCache()
    }
}

@main
struct SodaCleanMacApp: App {
    @NSApplicationDelegateAdaptor(SodaCleanMacAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            MacContentView()
                .frame(minWidth: 1080, minHeight: 720)
        }
        .windowResizability(.contentMinSize)
    }
}
