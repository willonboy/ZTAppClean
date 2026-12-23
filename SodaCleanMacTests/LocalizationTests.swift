//
//  LocalizationTests.swift
//  SodaCleanMacTests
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
        for key in ["主机", "刷新发现", "应用沙盒", "真机总清理空间", "备份记录", "上一项", "下一项", "未连接", "内置规则", "共 %ld 个匹配项", "清理未完成", "规则源保存失败：%@"] {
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
        XCTAssertEqual(L10n.text("主机", language: "en"), "Host")
        XCTAssertEqual(L10n.text("刷新发现", language: "en"), "Refresh Discovery")
        XCTAssertEqual(L10n.text("应用沙盒", language: "en"), "App Sandboxes")
        XCTAssertEqual(L10n.text("真机总清理空间", language: "en"), "Total Cleaned on Devices")
        XCTAssertEqual(L10n.text("上一项", language: "en"), "Previous")
        XCTAssertEqual(L10n.text("主机", language: "zh-Hans"), "主机")
        XCTAssertEqual(L10n.text("系统应用 · 高风险", language: "en"), "System App · High Risk")
        XCTAssertEqual(L10n.text("高风险操作：确认清理系统应用？", language: "en"), "High-Risk Operation: Clean System App?")
        XCTAssertEqual(L10n.text("仍要清理（高风险）", language: "en"), "Clean Anyway (High Risk)")
        XCTAssertEqual(L10n.text("内置规则", language: "en"), "Built-in Rules")
        XCTAssertEqual(RuleSourceDefaults.builtIn.name, RuleSourceDefaults.builtInName)
        XCTAssertEqual(RuleSourceDefaults.builtInName, L10n.text("内置规则"))
        XCTAssertEqual(UserFacingErrorText.localized("lstat failed errno=2"), L10n.text("无法读取路径信息"))
        XCTAssertEqual(SafetyRuleErrorText.localized("http-404"), L10n.format("服务器返回错误（%@）", "http-404"))
        XCTAssertEqual(SafetyReasonText.localized("rule-deny"), L10n.text("规则建议保留此路径"))
    }

    func testEnglishRestoreSummaryKeepsArgumentOrder() throws {
        let template = try XCTUnwrap(L10n.text("恢复完成：%@ 写回 %ld 个文件（%@）", language: "en"))
        let output = String(format: template, locale: Locale(identifier: "en_US_POSIX"), "Library/Caches", 3, "1 KB")
        XCTAssertEqual(output, "Restore complete: Library/Caches · files written back: 3 · 1 KB")
    }

    func testPreviewKindDisplayNamesAreLocalized() {
        XCTAssertEqual(PreviewKind.image.displayName, L10n.text("图片"))
        XCTAssertEqual(PreviewKind.text.displayName, L10n.text("文本"))
        XCTAssertEqual(PreviewKind.video.displayName, L10n.text("视频"))
    }
}
