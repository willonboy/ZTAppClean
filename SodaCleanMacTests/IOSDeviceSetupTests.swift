//
//  IOSDeviceSetupTests.swift
//  SodaCleanMacTests
//
//  Created by zt on 2026/12/22.
//

import XCTest

final class IOSDeviceSetupTests: XCTestCase {
    func testDoctorReportDecodesCLIJSON() throws {
        let json = """
        {
          "schemaVersion": 1,
          "cliVersion": "1.0.0",
          "platform": "darwin/arm64",
          "supportLevel": "stable",
          "dataRoot": "/tmp/sodaclean-install",
          "interactive": false,
          "cider": {
            "available": true,
            "path": "/tmp/cider",
            "version": "cider 0.1.6"
          },
          "devices": [
            {"udid": "00008110-0018092122EA801E", "name": "iPhone 13 zt"},
            {"udid": "00008110-001878D01EBA201E"}
          ],
          "loggedIn": true,
          "appleId": "user@example.com",
          "accountLines": ["● user@example.com team"]
        }
        """.data(using: .utf8)!

        let report = try JSONDecoder().decode(IOSDoctorReport.self, from: json)
        XCTAssertEqual(report.schemaVersion, 1)
        XCTAssertEqual(report.cider.version, "cider 0.1.6")
        XCTAssertTrue(report.loggedIn)
        XCTAssertEqual(report.appleId, "user@example.com")
        XCTAssertEqual(report.devices.count, 2)
        XCTAssertEqual(report.devices[0].displayName, "iPhone 13 zt")
        XCTAssertEqual(report.devices[1].displayName, "00008110-001878D01EBA201E")
    }

    func testAppleIDExtractionFromAccountLines() {
        XCTAssertEqual(
            IOSAppleID.extract(from: ["Saved accounts", "● user@example.com name · TEAM"]),
            "user@example.com"
        )
        XCTAssertNil(IOSAppleID.extract(from: ["Saved accounts", "Apple ID 已登录"]))
        XCTAssertEqual(
            IOSAppleID.extract(from: ["Saved accounts", "user@old.example", "● user@active.example"]),
            "user@active.example"
        )
    }

    func testStatusReportDecodesExpiry() throws {
        let json = """
        {
          "schemaVersion": 1,
          "recorded": true,
          "udid": "00008110-0018092122EA801E",
          "bundleId": "com.zt.appclean",
          "teamId": "L9KQN2Q894",
          "installedAtUnix": 1797905085,
          "expiresAtUnix": 1798509885,
          "remainingSeconds": 590415,
          "expired": false
        }
        """.data(using: .utf8)!

        let report = try JSONDecoder().decode(IOSStatusReport.self, from: json)
        XCTAssertTrue(report.recorded)
        XCTAssertEqual(report.udid, "00008110-0018092122EA801E")
        XCTAssertEqual(report.expiresAtUnix, 1_798_509_885)
        XCTAssertEqual(report.expired, false)
        XCTAssertEqual(report.remainingSeconds, 590_415)
        XCTAssertNil(report.installState)
        XCTAssertNil(report.detectionMethod)

        let record = try XCTUnwrap(IOSInstallRecord.from(status: report, name: "iPhone 13 zt"))
        XCTAssertEqual(record.udid, report.udid)
        XCTAssertEqual(record.name, "iPhone 13 zt")
        XCTAssertEqual(record.bundleId, "com.zt.appclean")
        XCTAssertEqual(record.teamId, "L9KQN2Q894")
        XCTAssertEqual(record.installedAt, Date(timeIntervalSince1970: 1_797_905_085))
        XCTAssertEqual(record.expiresAt, Date(timeIntervalSince1970: 1_798_509_885))
        XCTAssertEqual(record.lastStatus, "installed")
    }

    func testStatusReportDecodesDeviceInstallDetection() throws {
        let json = """
        {
          "schemaVersion": 1,
          "recorded": false,
          "udid": "00008110-0018092122EA801E",
          "installState": "installed",
          "detectionMethod": "devicectl"
        }
        """.data(using: .utf8)!

        let report = try JSONDecoder().decode(IOSStatusReport.self, from: json)
        XCTAssertFalse(report.recorded)
        XCTAssertEqual(report.udid, "00008110-0018092122EA801E")
        XCTAssertEqual(report.installState, "installed")
        XCTAssertEqual(report.detectionMethod, "devicectl")
        XCTAssertNil(IOSInstallRecord.from(status: report, name: ""))
        XCTAssertEqual(IOSInstallState.normalize(report.installState), IOSInstallState.installed)
        XCTAssertEqual(IOSInstallState.normalize("not-installed"), IOSInstallState.notInstalled)
        XCTAssertEqual(IOSInstallState.normalize("unexpected"), IOSInstallState.unknown)
        XCTAssertEqual(IOSInstallState.normalize(nil), IOSInstallState.unknown)
    }

    func testInstallRecordStoreRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ios-device-records-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("records.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let record = IOSInstallRecord(udid: "00008110-0018092122EA801E",
                                      name: "iPhone 13 zt",
                                      bundleId: "com.zt.appclean",
                                      source: "/tmp/SodaClean-unsigned.ipa",
                                      sha256: String(repeating: "a", count: 64),
                                      teamId: "L9KQN2Q894",
                                      installedAt: Date(timeIntervalSince1970: 1_797_905_085),
                                      expiresAt: Date(timeIntervalSince1970: 1_798_509_885),
                                      refreshedAt: nil,
                                      lastStatus: "installed")
        try IOSInstallRecordStore.save([record.udid: record], to: url)

        let loaded = IOSInstallRecordStore.load(from: url)
        XCTAssertEqual(loaded[record.udid], record)
        XCTAssertFalse(loaded[record.udid]?.isExpired ?? true)
    }

    func testCLILocatorHonorsEnvironmentOverride() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)

        let located = SodaCleanInstallerCLI.locate(
            environment: [SodaCleanInstallerCLI.environmentKey: url.path, "PATH": ""]
        )
        XCTAssertEqual(located?.path, url.path)
    }

    func testInstallArgumentsForLocalIPAExpandHomeAndNeverIncludeCredentials() {
        let args = IOSInstallerArguments.install(udid: "UDID-1",
                                                 bundleID: " com.zt.appclean ",
                                                 source: "~/Downloads/SodaClean-unsigned.ipa",
                                                 sha256: " abcdef ")
        XCTAssertEqual(args, [
            "install", "--udid", "UDID-1",
            "--bundle-id", "com.zt.appclean",
            "--ipa", (("~/Downloads/SodaClean-unsigned.ipa" as NSString).expandingTildeInPath),
            "--sha256", "abcdef",
        ])
        XCTAssertFalse(args.contains { $0.lowercased().contains("password") })
    }

    func testInstallArgumentsForAutomaticLatestRelease() {
        let args = IOSInstallerArguments.install(udid: " UDID-3 ",
                                                 bundleID: " com.zt.appclean ",
                                                 source: "  ",
                                                 sha256: "")
        XCTAssertEqual(args, [
            "install", "--udid", " UDID-3 ",
            "--bundle-id", "com.zt.appclean",
        ])
    }

    func testInstallArgumentsForRemoteIPADropEmptyOverrides() {
        let args = IOSInstallerArguments.install(udid: "UDID-2",
                                                 bundleID: "  ",
                                                 source: "https://example.com/SodaClean-unsigned.ipa",
                                                 sha256: "")
        XCTAssertEqual(args, [
            "install", "--udid", "UDID-2",
            "--ipa-url", "https://example.com/SodaClean-unsigned.ipa",
        ])
    }

    func testBundleIdentifierIsGeneratedLocallyAndNeverUsesLegacyDefault() throws {
        let generated = IOSBundleIdentifier.ensure(nil)
        XCTAssertNotEqual(generated, IOSBundleIdentifier.legacyDefault)
        XCTAssertTrue(generated.hasPrefix("com.sodaclean.app.a"))
        XCTAssertGreaterThan(generated.count, "com.sodaclean.app.a".count)
        let forEmpty = IOSBundleIdentifier.ensure("")
        XCTAssertTrue(forEmpty.hasPrefix("com.sodaclean.app.a"))
        XCTAssertNotEqual(forEmpty, IOSBundleIdentifier.legacyDefault)
        let forLegacy = IOSBundleIdentifier.ensure(IOSBundleIdentifier.legacyDefault)
        XCTAssertTrue(forLegacy.hasPrefix("com.sodaclean.app.a"))
        XCTAssertNotEqual(forLegacy, IOSBundleIdentifier.legacyDefault)
        XCTAssertEqual(IOSBundleIdentifier.ensure(generated), generated)
        XCTAssertEqual(IOSBundleIdentifier.ensure("com.example.custom"), "com.example.custom")
        XCTAssertNotEqual(IOSBundleIdentifier.generate(), generated)

        let suiteName = "IOSDeviceSetupTests.bundleID.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "installerBundleID"
        let first = IOSBundleIdentifier.loadOrGenerate(defaults: defaults, key: key)
        XCTAssertTrue(first.hasPrefix("com.sodaclean.app.a"))
        XCTAssertEqual(defaults.string(forKey: key), first)
        XCTAssertEqual(IOSBundleIdentifier.loadOrGenerate(defaults: defaults, key: key), first)
        defaults.set(IOSBundleIdentifier.legacyDefault, forKey: key)
        let migrated = IOSBundleIdentifier.loadOrGenerate(defaults: defaults, key: key)
        XCTAssertNotEqual(migrated, IOSBundleIdentifier.legacyDefault)
        XCTAssertEqual(defaults.string(forKey: key), migrated)
    }

    func testVisibleTextHidesBundleAndTeamIdentifiers() {
        let raw = """
        [OK] 已签名并安装到设备 UDID-1，Bundle ID: com.example.private
        Team ID: TEAMPRIVATE
        设备: UDID-1
        signing com.example.private
        bundle-id=com.example.private
        Team ID 已保存
        签名组件已就绪
        """
        let visible = IOSVisibleText.sanitize(raw,
                                             hiddenIDs: ["com.example.private", "TEAMPRIVATE"])
        for forbidden in ["Bundle ID", "Team ID", "bundle-id", "team-id", "com.example.private", "TEAMPRIVATE"] {
            XCTAssertFalse(visible.lowercased().contains(forbidden.lowercased()), "leaked \(forbidden): \(visible)")
        }
        XCTAssertTrue(visible.contains("已签名并安装到设备 UDID-1"))
        XCTAssertTrue(visible.contains("设备: UDID-1"))
        XCTAssertTrue(visible.contains("签名组件已就绪"))
    }

    func testRefreshArgumentsAndLoginCommand() {
        XCTAssertEqual(IOSInstallerArguments.refresh(udid: "UDID-1", bundleID: "com.zt.appclean"),
                       ["refresh", "--udid", "UDID-1", "--bundle-id", "com.zt.appclean"])
        XCTAssertEqual(IOSInstallerArguments.refresh(udid: "UDID-1", bundleID: " "),
                       ["refresh", "--udid", "UDID-1"])
        XCTAssertEqual(IOSInstallerArguments.logout, ["logout"])

        let command = IOSInstallerArguments.loginCommand(cliPath: "/tmp/My Tools/sodaclean-install",
                                                         email: "user+tag@example.com")
        XCTAssertEqual(command, "'/tmp/My Tools/sodaclean-install' login --apple-id 'user+tag@example.com'")
        XCTAssertFalse(command.lowercased().contains("password"))
    }

    func testInstallRecordFromStatusFallsBackForMissingInstallTimestamp() throws {
        let now = Date(timeIntervalSince1970: 1_797_905_085)
        let status = IOSStatusReport(schemaVersion: 1,
                                     recorded: true,
                                     udid: "UDID-1",
                                     bundleId: "com.example.b",
                                     teamId: nil,
                                     sourceIpa: nil,
                                     sourceUrl: nil,
                                     sourceSha256: nil,
                                     installedAtUnix: nil,
                                     expiresAtUnix: 1_798_509_885,
                                     refreshedAtUnix: 1_797_990_000,
                                     remainingSeconds: 100,
                                     expired: false,
                                     ciderVersion: nil,
                                     installState: "installed",
                                     detectionMethod: "devicectl")
        let record = try XCTUnwrap(IOSInstallRecord.from(status: status, name: "Device", now: now))
        XCTAssertEqual(record.installedAt, now)
        XCTAssertEqual(record.expiresAt, Date(timeIntervalSince1970: 1_798_509_885))
        XCTAssertEqual(record.bundleId, "com.example.b")
    }

    func testMergedRecordPreservesLocalMetadataWhenStatusIsPartial() throws {
        let existing = IOSInstallRecord(udid: "UDID-1",
                                        name: "iPhone 13 zt",
                                        bundleId: "com.example.a",
                                        source: "/tmp/a.ipa",
                                        sha256: "abc",
                                        teamId: "TEAM_A",
                                        installedAt: Date(timeIntervalSince1970: 1_797_800_000),
                                        expiresAt: Date(timeIntervalSince1970: 1_798_400_000),
                                        refreshedAt: nil,
                                        lastStatus: "installed")
        let status = IOSStatusReport(schemaVersion: 1,
                                     recorded: true,
                                     udid: "UDID-1",
                                     bundleId: nil,
                                     teamId: nil,
                                     sourceIpa: nil,
                                     sourceUrl: nil,
                                     sourceSha256: nil,
                                     installedAtUnix: nil,
                                     expiresAtUnix: 1_798_509_885,
                                     refreshedAtUnix: 1_797_990_000,
                                     remainingSeconds: 100,
                                     expired: false,
                                     ciderVersion: nil,
                                     installState: nil,
                                     detectionMethod: nil)
        let merged = try XCTUnwrap(IOSInstallRecord.merged(status: status,
                                                           into: existing,
                                                           name: "UDID-1"))
        XCTAssertEqual(merged.name, "iPhone 13 zt")
        XCTAssertEqual(merged.bundleId, "com.example.a")
        XCTAssertEqual(merged.source, "/tmp/a.ipa")
        XCTAssertEqual(merged.sha256, "abc")
        XCTAssertEqual(merged.teamId, "TEAM_A")
        XCTAssertEqual(merged.installedAt, existing.installedAt)
        XCTAssertEqual(merged.expiresAt, Date(timeIntervalSince1970: 1_798_509_885))
        XCTAssertEqual(merged.refreshedAt, Date(timeIntervalSince1970: 1_797_990_000))
        XCTAssertEqual(merged.lastStatus, "refreshed")
    }

    func testPreferredNameUsesConnectedNameWhenRecordNameIsUDID() {
        XCTAssertEqual(IOSInstallRecord.preferredName(recordName: "iPhone 13 zt",
                                                       udid: "UDID-1",
                                                       connectedName: "Other"),
                       "iPhone 13 zt")
        XCTAssertEqual(IOSInstallRecord.preferredName(recordName: "UDID-1",
                                                       udid: "UDID-1",
                                                       connectedName: "iPhone 13 zt"),
                       "iPhone 13 zt")
        XCTAssertEqual(IOSInstallRecord.preferredName(recordName: "",
                                                       udid: "UDID-1",
                                                       connectedName: "UDID-1"),
                       "UDID-1")
        XCTAssertEqual(IOSInstallRecord.preferredName(recordName: "UDID-1",
                                                       udid: "UDID-1",
                                                       connectedName: nil),
                       "UDID-1")
    }

    func testInstallRecordExpiryStates() {
        let active = IOSInstallRecord(udid: "UDID-1",
                                      name: "Device",
                                      bundleId: "com.zt.appclean",
                                      source: "/tmp/a.ipa",
                                      sha256: nil,
                                      teamId: nil,
                                      installedAt: Date(),
                                      expiresAt: Date().addingTimeInterval(2 * 86_400 + 3_600),
                                      refreshedAt: nil,
                                      lastStatus: "installed")
        XCTAssertFalse(active.isExpired)
        XCTAssertEqual(active.remainingDays, 2)

        let expired = IOSInstallRecord(udid: "UDID-1",
                                       name: "Device",
                                       bundleId: "com.zt.appclean",
                                       source: "/tmp/a.ipa",
                                       sha256: nil,
                                       teamId: nil,
                                       installedAt: Date().addingTimeInterval(-10 * 86_400),
                                       expiresAt: Date().addingTimeInterval(-60),
                                       refreshedAt: nil,
                                       lastStatus: "installed")
        XCTAssertTrue(expired.isExpired)
        XCTAssertEqual(expired.remainingDays, 0)
    }
}
