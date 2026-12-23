//
//  BridgeProtocol.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import Foundation

enum BridgeProtocol {
    static let bonjourServiceType = "_sodaclean._tcp"
    static let defaultPort: UInt16 = 18787
    static let protocolVersion = 2
    static let maxFrameBytes = 96 * 1024 * 1024

    static func encodeObject(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [])
    }

    static func encodeLine(_ object: [String: Any]) -> Data? {
        guard var data = encodeObject(object) else { return nil }
        data.append(0x0A)
        return data
    }

    static func decodeObject(_ data: Data) -> [String: Any]? {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: []) else { return nil }
        if let dict = value as? [String: Any] { return dict }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (key, val) in dict {
                if let key = key as? String { out[key] = val }
            }
            return out
        }
        return nil
    }

    static func makeRequest(id: String = UUID().uuidString,
                            command: String,
                            params: [String: Any] = [:]) -> Data? {
        encodeLine(["id": id, "command": command, "params": params])
    }

    static func makeResponse(id: String,
                             ok: Bool,
                             result: [String: Any]? = nil,
                             error: String? = nil) -> Data? {
        var object: [String: Any] = ["id": id, "ok": ok]
        if let result { object["result"] = result }
        if let error { object["error"] = error }
        return encodeLine(object)
    }

    static func makeRequestPayload(id: String = UUID().uuidString,
                                   command: String,
                                   params: [String: Any] = [:]) -> Data? {
        encodeObject(["id": id, "command": command, "params": params])
    }

    static func makeResponsePayload(id: String,
                                    ok: Bool,
                                    result: [String: Any]? = nil,
                                    error: String? = nil) -> Data? {
        var object: [String: Any] = ["id": id, "ok": ok]
        if let result { object["result"] = result }
        if let error { object["error"] = error }
        return encodeObject(object)
    }

    static func string(_ dict: [String: Any], _ key: String) -> String {
        if let value = dict[key] as? String { return value }
        if let value = dict[key] as? NSString { return value as String }
        return ""
    }

    static func bool(_ dict: [String: Any], _ key: String) -> Bool {
        if let number = dict[key] as? NSNumber { return number.boolValue }
        if let value = dict[key] as? Bool { return value }
        return false
    }

    static func int(_ dict: [String: Any], _ key: String) -> Int {
        if let number = dict[key] as? NSNumber { return number.intValue }
        if let value = dict[key] as? Int { return value }
        return 0
    }

    static func uint64(_ dict: [String: Any], _ key: String) -> UInt64 {
        if let number = dict[key] as? NSNumber { return number.uint64Value }
        if let value = dict[key] as? UInt64 { return value }
        return 0
    }

    static func double(_ dict: [String: Any], _ key: String) -> Double {
        if let number = dict[key] as? NSNumber { return number.doubleValue }
        return 0
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
