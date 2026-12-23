//
//  LocalizationTests.swift
//  SodaCleanTests
//
//  Created by zt on 2026/12/17.
//

import XCTest

final class LocalizationTests: XCTestCase {
    private func formatSpecifiers(_ value: String) -> [String] {
        let pattern = #"%(?:%|(?:\d+\$)?(?:\.\d+)?(?:hh|h|ll|l|q|z|t)?[diuoxXfFeEgGaAcsp@])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(value.startIndex..., in: value)
        return regex.matches(in: value, range: range).compactMap {
            Range($0.range, in: value).map { String(value[$0]) }
        }
    }

    func testLocalizationTablesStayInSync() {
        let en = L10n.table(language: "en")
        let zh = L10n.table(language: "zh-Hans")
        XCTAssertFalse(en.isEmpty)
        XCTAssertFalse(zh.isEmpty)
        XCTAssertEqual(Set(en.keys), Set(zh.keys))
        XCTAssertEqual(en.count, zh.count)
        for key in ["连接", "快速删除", "可删除项", "提示", "视频", "运行日志", "未知容器", "应用名.提示", "应用名.视频", "内置规则", "共 %ld 个匹配项", "清理未完成", "规则源保存失败：%@"] {
            XCTAssertNotNil(en[key], "Missing English localization for \(key)")
            XCTAssertNotNil(zh[key], "Missing Chinese localization for \(key)")
        }
    }

    func testEnglishTableHasNoChineseCharactersAndKeepsPlaceholders() {
        let en = L10n.table(language: "en")
        let chinese = CharacterSet(charactersIn: "\u{4e00}"..."\u{9fff}")
        for (key, value) in en {
            XCTAssertNil(value.rangeOfCharacter(from: chinese), "English value contains Chinese: \(key) -> \(value)")
            XCTAssertFalse(value.isEmpty, "Empty English value for \(key)")
            XCTAssertEqual(formatSpecifiers(key), formatSpecifiers(value),
                           "Format placeholders mismatch (order and type): \(key) -> \(value)")
        }
    }

    func testEnglishSampleTranslations() {
        XCTAssertEqual(L10n.text("快速删除", language: "en"), "Quick Delete")
        XCTAssertEqual(L10n.text("提示", language: "en"), "Notice")
        XCTAssertEqual(L10n.text("视频", language: "en"), "Video")
        XCTAssertEqual(L10n.text("运行日志", language: "en"), "Run Log")
        XCTAssertEqual(L10n.text("应用名.提示", language: "en"), "Tips")
        XCTAssertEqual(L10n.text("应用名.视频", language: "en"), "TV")
        XCTAssertEqual(L10n.text("未知容器", language: "en"), "Unknown Container")
        XCTAssertEqual(L10n.text("创建：%@", language: "en"), "Created: %@")
        XCTAssertEqual(L10n.text("修改：%@", language: "en"), "Modified: %@")
        XCTAssertEqual(L10n.text("快速删除", language: "zh-Hans"), "快速删除")
        XCTAssertEqual(L10n.text("系统应用 · 高风险", language: "en"), "System App · High Risk")
        XCTAssertEqual(L10n.text("仍要删除（高风险）", language: "en"), "Delete Anyway (High Risk)")
        XCTAssertEqual(L10n.text("清理选中项（高风险）", language: "en"), "Clean Selected (High Risk)")
        XCTAssertEqual(L10n.text("内置规则", language: "en"), "Built-in Rules")
        XCTAssertEqual(RuleSourceDefaults.builtIn.name, RuleSourceDefaults.builtInName)
        XCTAssertEqual(RuleSourceDefaults.builtInName, L10n.text("内置规则"))
        XCTAssertEqual(UserFacingErrorText.localized("lstat failed errno=2"), L10n.text("无法读取路径信息"))
        XCTAssertEqual(SafetyRuleErrorText.localized("http-404"), L10n.format("服务器返回错误（%@）", "http-404"))
        XCTAssertEqual(SafetyReasonText.localized("rule-deny"), L10n.text("规则建议保留此路径"))
    }

    func testEnglishFormatProducesNaturalOutput() throws {
        let template = try XCTUnwrap(L10n.text("清理结果：已释放 %@，删除文件 %ld 个，目录 %ld 个", language: "en"))
        let output = String(format: template, locale: Locale(identifier: "en_US_POSIX"), "1 KB", 4, 5)
        XCTAssertEqual(output, "Cleanup result: reclaimed 1 KB · files: 4 · directories: 5")
        XCTAssertTrue(L10n.format("发现 %ld 台设备", 3).contains("3"))
    }

    func testFileTimestampSummaryUsesLocalizedLabels() {
        let summary = FileTimestamp.summary(createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                            modifiedAt: Date(timeIntervalSince1970: 1_700_000_060))
        XCTAssertTrue(summary.contains(L10n.format("创建：%@", "")))
        XCTAssertTrue(summary.contains(L10n.format("修改：%@", "")))
    }
}
