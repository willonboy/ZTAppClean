//
//  DeviceDisplayName.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation
import UIKit

enum DeviceDisplayName {
    private static let customKey = "SodaCleanDeviceDisplayName"

    static var current: String {
        if let custom = UserDefaults.standard.string(forKey: customKey),
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sanitize(custom)
        }

        let deviceName = UIDevice.current.name
        if !isGeneric(deviceName) {
            return sanitize(deviceName)
        }

        let host = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "", options: .caseInsensitive)
        if !host.isEmpty, !isGeneric(host) {
            return sanitize(host)
        }
        return sanitize(deviceName)
    }

    static func sanitize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init)
            .joined()
        let value = filtered.isEmpty ? "iPhone" : filtered
        var result = ""
        for character in value {
            let candidate = result + String(character)
            if candidate.utf8.count > 50 { break }
            result = candidate
        }
        return result.isEmpty ? "iPhone" : result
    }

    static func isGeneric(_ value: String) -> Bool {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty ||
            lower == "iphone" ||
            lower == "ipad" ||
            lower == "ipod" ||
            lower.hasPrefix("iphone ") ||
            lower.hasPrefix("ipad ")
    }
}
