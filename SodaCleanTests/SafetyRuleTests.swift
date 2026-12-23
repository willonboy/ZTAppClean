//
//  SafetyRuleTests.swift
//  SodaCleanTests
//
//  Created by zt on 2026/12/21.
//

import XCTest

final class SafetyRuleTests: XCTestCase {
    private func rule(_ id: String,
                      _ path: String,
                      _ match: SafetyRuleMatch,
                      _ action: SafetyRuleAction,
                      confidence: Double? = 0.9,
                      expiresAt: String? = nil) -> SafetyRule {
        SafetyRule(id: id,
                   path: path,
                   match: match,
                   action: action,
                   category: .cache,
                   confidence: confidence,
                   verifiedAt: nil,
                   expiresAt: expiresAt,
                   source: nil,
                   sourceName: nil,
                   sourceId: nil)
    }

    private func loaded(_ rules: [SafetyRule]) -> LoadedSafetyRules {
        LoadedSafetyRules(bundleId: "com.example.app",
                          source: .remote,
                          rules: rules,
                          updatedAt: "2026-12-21",
                          url: "https://example.com/rules.json",
                          error: nil,
                          sourceNames: ["Test"],
                          errors: [])
    }

    private func directory(_ path: String,
                           _ relativePath: String,
                           bytes: UInt64 = 100,
                           protectedFiles: Int = 0,
                           cleanable: Bool = true) -> [String: Any] {
        [
            "path": path,
            "relativePath": relativePath,
            "name": relativePath.split(separator: "/").last.map(String.init) ?? relativePath,
            "depth": relativePath.split(separator: "/").count,
            "bytes": bytes,
            "fileCount": 1,
            "dirCount": 1,
            "protectedFiles": protectedFiles,
            "cleanable": cleanable,
            "reason": "ok",
            "unreadable": false,
            "truncated": false
        ]
    }

    func testPathRegexSupportsSegmentWildcards() throws {
        let regex = try PathRegex(pattern: "Library/Caches/.*\\.mp4")
        XCTAssertTrue(regex.matches("Library/Caches/video.mp4"))
        XCTAssertFalse(regex.matches("Library/Caches/sub/video.mp4"))
        XCTAssertFalse(regex.matches("Library/Preferences/video.mp4"))
        XCTAssertFalse(regex.matches("Library/Caches/video.mov"))

        let recursive = try PathRegex(pattern: "Library/Caches/(.*/)?video\\.mp4")
        XCTAssertTrue(recursive.matches("Library/Caches/video.mp4"))
        XCTAssertTrue(recursive.matches("Library/Caches/sub/video.mp4"))
    }

    func testPathRegexSupportsCharacterClassesAndAlternation() throws {
        let regex = try PathRegex(pattern: "Library/(Caches|tmp)/[a-z]+\\.log")
        XCTAssertTrue(regex.matches("Library/Caches/error.log"))
        XCTAssertTrue(regex.matches("Library/tmp/debug.log"))
        XCTAssertFalse(regex.matches("Library/Caches/error.txt"))
        XCTAssertFalse(regex.matches("Library/Preferences/error.log"))
    }

    func testPathRegexRejectsUnsafeSyntax() {
        XCTAssertThrowsError(try PathRegex(pattern: "Library/\\d+"))
        XCTAssertThrowsError(try PathRegex(pattern: "Library/(?=Caches)"))
        XCTAssertThrowsError(try PathRegex(pattern: "Library/a**"))
        XCTAssertThrowsError(try PathRegex(pattern: "Library/a{2}"))
    }

    func testPathRegexHandlesNullableRepetition() throws {
        let regex = try PathRegex(pattern: "(a*)*")
        XCTAssertTrue(regex.matches(""))
        XCTAssertTrue(regex.matches("aaaa"))
        XCTAssertFalse(regex.matches("b"))
    }

    func testMatcherDenyWinsOverAllow() {
        let matcher = SafetyRuleMatcher(rules: [
            rule("allow", "Library/Caches", .prefix, .allow),
            rule("deny", "Library/Caches/OfflineMedia", .prefix, .deny)
        ])
        let result = matcher.assessment(relativePath: "Library/Caches/OfflineMedia",
                                        protectedFiles: 0,
                                        genericAllowed: false)
        XCTAssertEqual(result.decision, .deny)
    }

    func testMatcherDowngradesParentContainingDeniedDescendant() {
        let matcher = SafetyRuleMatcher(rules: [
            rule("allow", "Library/Caches", .prefix, .allow),
            rule("deny", "Library/Caches/OfflineMedia", .prefix, .deny)
        ])
        let result = matcher.assessment(relativePath: "Library/Caches",
                                        protectedFiles: 0,
                                        genericAllowed: true)
        XCTAssertEqual(result.decision, .review)
        XCTAssertTrue(result.containsDeniedDescendant)
    }

    func testMatcherExpiredAllowFallsBackToGenericOrReview() {
        let matcher = SafetyRuleMatcher(rules: [
            rule("allow", "Library/Caches", .prefix, .allow, expiresAt: "2020-01-01")
        ])
        let generic = matcher.assessment(relativePath: "Library/Caches",
                                         protectedFiles: 0,
                                         genericAllowed: true)
        XCTAssertEqual(generic.decision, .allow)
        XCTAssertEqual(generic.source, .generic)

        let noGeneric = matcher.assessment(relativePath: "Library/Caches",
                                           protectedFiles: 0,
                                           genericAllowed: false)
        XCTAssertEqual(noGeneric.decision, .review)
    }

    func testMatcherSupportsRegexAllowAndGlobFilePattern() {
        let matcher = SafetyRuleMatcher(rules: [
            rule("regex", "Library/Caches/.*\\.mp4", .regex, .allow),
            rule("glob", "Library/Caches/*.log", .glob, .allow)
        ])
        XCTAssertEqual(matcher.assessment(relativePath: "Library/Caches/a.mp4",
                                          protectedFiles: 0,
                                          genericAllowed: false).decision, .allow)
        XCTAssertEqual(matcher.assessment(relativePath: "Library/Caches/a.log",
                                          protectedFiles: 0,
                                          genericAllowed: false).decision, .allow)
        XCTAssertEqual(matcher.assessment(relativePath: "Library/Caches/a.txt",
                                          protectedFiles: 0,
                                          genericAllowed: false).decision, .review)
    }

    func testValidationRejectsUnknownJSONFields() throws {
        let data = """
        {
          "schemaVersion": 1,
          "bundleId": "com.example.app",
          "updatedAt": "2026-12-21",
          "rules": [
            {"id": "cache", "path": "Library/Caches", "match": "prefix", "action": "allow", "extra": true}
          ]
        }
        """.data(using: .utf8)!
        XCTAssertEqual(SafetyRuleValidation.validateRawKeys(data), "unknown-field")
    }

    func testValidationRejectsInvalidDateOrder() {
        let file = SafetyRuleFile(schemaVersion: 1,
                                  bundleId: "com.example.app",
                                  updatedAt: "2026-12-21",
                                  source: nil,
                                  rules: [
                                    SafetyRule(id: "cache",
                                               path: "Library/Caches",
                                               match: .prefix,
                                               action: .allow,
                                               category: nil,
                                               confidence: 0.9,
                                               verifiedAt: "2027-01-01",
                                               expiresAt: "2026-01-01",
                                               source: nil,
                                               sourceName: nil,
                                               sourceId: nil)
                                  ])
        XCTAssertEqual(SafetyRuleValidation.validate(file: file, expectedBundleId: "com.example.app"),
                       "invalid-date-order")
    }

    func testValidationRejectsBroadAllowRegex() {
        let file = SafetyRuleFile(schemaVersion: 1,
                                  bundleId: "com.example.app",
                                  updatedAt: "2026-12-21",
                                  source: nil,
                                  rules: [rule("broad", ".*", .regex, .allow)])
        XCTAssertEqual(SafetyRuleValidation.validate(file: file, expectedBundleId: "com.example.app"),
                       "dangerous-allow-path")
    }

    func testValidationAcceptsFileRegexUnderCacheDirectory() {
        let file = SafetyRuleFile(schemaVersion: 1,
                                  bundleId: "com.example.app",
                                  updatedAt: "2026-12-21",
                                  source: nil,
                                  rules: [rule("video", "Library/Caches/.*\\.mp4", .regex, .allow)])
        XCTAssertNil(SafetyRuleValidation.validate(file: file, expectedBundleId: "com.example.app"))
    }

    func testValidationRejectsFixedDirectoryAllow() {
        let file = SafetyRuleFile(schemaVersion: 1,
                                  bundleId: "com.example.app",
                                  updatedAt: "2026-12-21",
                                  source: nil,
                                  rules: [rule("documents", "Documents", .exact, .allow)])
        XCTAssertEqual(SafetyRuleValidation.validate(file: file, expectedBundleId: "com.example.app"),
                       "dangerous-allow-path")
    }

    func testEnricherAddsRemoteMatchesAndKeepsGenericCandidates() {
        let raw: [String: Any] = [
            "ok": true,
            "root": "/r",
            "directories": [
                directory("/r/Library/Caches", "Library/Caches", bytes: 200),
                directory("/r/Library/Preferences", "Library/Preferences", bytes: 50)
            ],
            "candidates": [
                directory("/r/Library/Caches", "Library/Caches", bytes: 200)
            ]
        ]
        let enriched = SafetyScanEnricher.enrich(raw: raw,
                                                 bundleId: "com.example.app",
                                                 loaded: loaded([
                                                    rule("prefs", "Library/Preferences", .prefix, .allow)
                                                 ])) { name in
            name.lowercased() == "caches"
        }
        let candidates = enriched["candidates"] as? [[String: Any]] ?? []
        XCTAssertEqual(candidates.count, 2)
        XCTAssertNotNil(candidates.first { ($0["relativePath"] as? String) == "Library/Preferences" })
        let ruleset = enriched["ruleset"] as? [String: Any]
        XCTAssertEqual(ruleset?["source"] as? String, "remote")
    }

    func testEnricherRemovesDeniedDirectoryFromCandidates() {
        let raw: [String: Any] = [
            "ok": true,
            "root": "/r",
            "directories": [
                directory("/r/Library/Caches", "Library/Caches", bytes: 200)
            ],
            "candidates": [
                directory("/r/Library/Caches", "Library/Caches", bytes: 200)
            ]
        ]
        let enriched = SafetyScanEnricher.enrich(raw: raw,
                                                 bundleId: "com.example.app",
                                                 loaded: loaded([
                                                    rule("deny", "Library/Caches", .prefix, .deny)
                                                 ])) { _ in true }
        let candidates = enriched["candidates"] as? [[String: Any]] ?? []
        let kept = enriched["kept"] as? [[String: Any]] ?? []
        XCTAssertTrue(candidates.isEmpty)
        XCTAssertEqual(kept.count, 1)
    }

    func testTargetResolverFindsFileMatches() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-rules-\(UUID().uuidString)", isDirectory: true)
        let nested = root.appendingPathComponent("Library/Caches/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let video = nested.appendingPathComponent("video.mp4")
        let text = nested.appendingPathComponent("note.txt")
        try Data("video".utf8).write(to: video)
        try Data("text".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: root) }

        let matches = SafetyRuleTargetResolver.resolve(
            root: root.path,
            directories: [],
            loaded: loaded([
                rule("video", "Library/Caches/.*/.*\\.mp4", .regex, .allow)
            ])
        )
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.relativePath, "Library/Caches/sub/video.mp4")
        XCTAssertEqual(matches.first?.isDirectory, false)
        XCTAssertEqual(matches.first?.safety?.decision, .allow)
    }

    func testTargetResolverFindsExactFileMatches() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-rules-\(UUID().uuidString)", isDirectory: true)
        let cache = root.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let log = cache.appendingPathComponent("error.log")
        try Data("log".utf8).write(to: log)
        defer { try? FileManager.default.removeItem(at: root) }

        let matches = SafetyRuleTargetResolver.resolve(
            root: root.path,
            directories: [],
            loaded: loaded([
                rule("log", "Library/Caches/error.log", .exact, .allow)
            ])
        )
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.relativePath, "Library/Caches/error.log")
    }

    func testTargetResolverFindsFileMatchesInExtraRoots() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-rules-root-\(UUID().uuidString)", isDirectory: true)
        let group = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-rules-group-\(UUID().uuidString)", isDirectory: true)
        let rootCache = root.appendingPathComponent("Library/Caches", isDirectory: true)
        let groupCache = group.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: rootCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: groupCache, withIntermediateDirectories: true)
        try Data("root".utf8).write(to: rootCache.appendingPathComponent("root.tmp"))
        try Data("group".utf8).write(to: groupCache.appendingPathComponent("group.tmp"))
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: group)
        }

        let matches = SafetyRuleTargetResolver.resolve(
            root: root.path,
            extraRoots: [group.path],
            directories: [],
            loaded: loaded([
                rule("tmp", "Library/Caches/*.tmp", .glob, .allow)
            ])
        )
        XCTAssertEqual(matches.map(\.path), [
            groupCache.appendingPathComponent("group.tmp").path,
            rootCache.appendingPathComponent("root.tmp").path,
        ])
        XCTAssertEqual(matches.map(\.relativePath), [
            "Library/Caches/group.tmp",
            "Library/Caches/root.tmp",
        ])
    }

    func testRuleSourceDefaultTemplateIsValidAndResolvable() {
        XCTAssertTrue(RuleSourceValidation.isValidURL(RuleSourceDefaults.builtInTemplate))
        let source = RuleSourceDefaults.builtIn
        let url = source.resolvedURL(for: "com.tencent.xin")
        XCTAssertEqual(url?.absoluteString,
                       "https://raw.githubusercontent.com/willonboy/SodaClean/master/rules/com.tencent.xin.json")
    }

    func testAppNameConfigValidationAcceptsValidConfig() throws {
        let data = """
        {
          "schemaVersion": 1,
          "updatedAt": "2026-12-21",
          "names": {
            "com.example.demo": "示例应用"
          }
        }
        """.data(using: .utf8)!
        let result = AppNameConfigValidation.decode(data)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.names?["com.example.demo"], "示例应用")
    }

    func testAppNameConfigValidationRejectsInvalidFields() {
        let unknownField = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"com.example.demo":"示例"},"extra":true}
        """.data(using: .utf8)!
        XCTAssertEqual(AppNameConfigValidation.decode(unknownField).error, "unknown-field")

        let uppercaseKey = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"Com.Example.Demo":"示例"}}
        """.data(using: .utf8)!
        XCTAssertEqual(AppNameConfigValidation.decode(uppercaseKey).error, "invalid-bundle-id")

        let emptyName = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"com.example.demo":"  "}}
        """.data(using: .utf8)!
        XCTAssertEqual(AppNameConfigValidation.decode(emptyName).error, "invalid-name")

        let badSchema = """
        {"schemaVersion":2,"updatedAt":"2026-12-21","names":{"com.example.demo":"示例"}}
        """.data(using: .utf8)!
        XCTAssertEqual(AppNameConfigValidation.decode(badSchema).error, "unsupported-schema-version")

        let badDate = """
        {"schemaVersion":1,"updatedAt":"2026/12/21","names":{"com.example.demo":"示例"}}
        """.data(using: .utf8)!
        XCTAssertEqual(AppNameConfigValidation.decode(badDate).error, "invalid-updated-at")
    }

    func testAppNameLookupSupportsExactPrefixAndGroupIdentifiers() {
        let names = [
            "com.tencent": "腾讯",
            "com.tencent.xin": "微信"
        ]
        XCTAssertEqual(AppNameLookup.name(for: "com.tencent.xin", in: names), "微信")
        XCTAssertEqual(AppNameLookup.name(for: "group.com.tencent.xin", in: names), "微信")
        XCTAssertEqual(AppNameLookup.name(for: "com.tencent.xin.share", in: names), "微信")
        XCTAssertEqual(AppNameLookup.name(for: "com.tencent.xin-extension", in: names), "微信")
        XCTAssertEqual(AppNameLookup.name(for: "com.tencent.mqq", in: names), "腾讯")
        XCTAssertNil(AppNameLookup.name(for: "com.example.demo", in: names))
    }

    func testContainerAppliesRemoteDisplayNameOnlyWhenUnresolved() {
        let names = ["com.example.demo": "示例应用"]
        let unresolved = InstalledContainer(uuid: "u1",
                                            identifier: "com.example.demo",
                                            displayName: "com.example.demo",
                                            kind: "App",
                                            path: "/app/u1")
        XCTAssertEqual(unresolved.applyingRemoteDisplayName(names).displayName, L10n.text("示例应用"))
        XCTAssertEqual(unresolved.applyingRemoteDisplayName([:]).displayName, "com.example.demo")

        let uuidFallback = InstalledContainer(uuid: "u2",
                                              identifier: "com.example.demo",
                                              displayName: "u2",
                                              kind: "App",
                                              path: "/app/u2")
        XCTAssertEqual(uuidFallback.applyingRemoteDisplayName(names).displayName, L10n.text("示例应用"))

        let resolved = InstalledContainer(uuid: "u3",
                                          identifier: "com.example.demo",
                                          displayName: "System Name",
                                          kind: "App",
                                          path: "/app/u3")
        XCTAssertEqual(resolved.applyingRemoteDisplayName(names).displayName, "System Name")
    }

    func testRepositoryLoadsCachesAndFallsBackToRemoteAppNames() async throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-appnames-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AppNameMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let payload = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"com.example.demo":"示例应用"}}
        """.data(using: .utf8)!

        AppNameMockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let expectedPath = "/willonboy/SodaClean/master/config/app-names.json"
            guard url.host == "raw.githubusercontent.com", url.path == expectedPath else {
                let response = HTTPURLResponse(url: url,
                                               statusCode: 404,
                                               httpVersion: nil,
                                               headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: url,
                                           statusCode: 200,
                                           httpVersion: nil,
                                           headerFields: ["ETag": "\"v1\""])!
            return (response, payload)
        }

        let repository = SafetyRuleRepository(session: session, cacheDirectory: cacheDirectory)
        let first = await repository.loadAppNames()
        XCTAssertEqual(first["com.example.demo"], "示例应用")

        AppNameMockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let cachedRepository = SafetyRuleRepository(session: session, cacheDirectory: cacheDirectory)
        let cached = await cachedRepository.loadAppNames()
        XCTAssertEqual(cached["com.example.demo"], "示例应用")

        let refreshed = await cachedRepository.loadAppNames(forceRefresh: true)
        XCTAssertEqual(refreshed["com.example.demo"], "示例应用")
    }

    func testRepositoryUsesMirrorWhenPrimaryAppNameSourceIsBlocked() async throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-appnames-mirror-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AppNameMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let payload = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"com.example.demo":"示例应用"}}
        """.data(using: .utf8)!

        AppNameMockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.host {
            case "raw.githubusercontent.com":
                throw URLError(.cannotConnectToHost)
            case "gcore.jsdelivr.net":
                guard url.path == "/gh/willonboy/SodaClean@master/config/app-names.json" else {
                    throw URLError(.badURL)
                }
                let response = HTTPURLResponse(url: url,
                                               statusCode: 200,
                                               httpVersion: nil,
                                               headerFields: nil)!
                return (response, payload)
            default:
                let response = HTTPURLResponse(url: url,
                                               statusCode: 404,
                                               httpVersion: nil,
                                               headerFields: nil)!
                return (response, Data())
            }
        }

        let repository = SafetyRuleRepository(session: session, cacheDirectory: cacheDirectory)
        let names = await repository.loadAppNames()
        XCTAssertEqual(names["com.example.demo"], "示例应用")

        let cacheFile = cacheDirectory
            .appendingPathComponent("AppNames", isDirectory: true)
            .appendingPathComponent("app-names.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile.path))
    }
}

private final class AppNameMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
