//
//  ZTAppCleanMacApp.swift
//  ZTAppCleanMac
//
//  Created by zt on 2026/12/17.
//

import AppKit
import SwiftUI

final class ZTAppCleanMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MacCleanerModel.cleanupDefaultPreviewCache()
    }
}

@main
struct ZTAppCleanMacApp: App {
    @NSApplicationDelegateAdaptor(ZTAppCleanMacAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            MacContentView()
                .frame(minWidth: 1080, minHeight: 720)
        }
        .windowResizability(.contentMinSize)
    }
}
