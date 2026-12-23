//
//  ContainerListTests.swift
//  SodaCleanTests
//
//  Created by zt on 2026/12/21.
//

import XCTest

final class ContainerListTests: XCTestCase {
    private func container(name: String, identifier: String, path: String) -> InstalledContainer {
        InstalledContainer(uuid: path, identifier: identifier, displayName: name, kind: "App", path: path)
    }

    func testFilterMatchesDisplayNameAndBundleIdentifierCaseInsensitively() {
        let wechat = container(name: "微信", identifier: "com.tencent.xin", path: "/app/wechat")
        let alipay = container(name: "支付宝", identifier: "com.alipay.iphoneclient", path: "/app/alipay")
        let containers = [wechat, alipay]

        XCTAssertEqual(containers.filtered(matching: "微信").map(\.id), [wechat.id])
        XCTAssertEqual(containers.filtered(matching: "TENCENT").map(\.id), [wechat.id])
        XCTAssertEqual(containers.filtered(matching: "Alipay").map(\.id), [alipay.id])
    }

    func testFilterWithBlankQueryReturnsAllContainers() {
        let containers = [
            container(name: "微信", identifier: "com.tencent.xin", path: "/app/wechat"),
            container(name: "支付宝", identifier: "com.alipay.iphoneclient", path: "/app/alipay"),
        ]

        XCTAssertEqual(containers.filtered(matching: "   ").map(\.id), containers.map(\.id))
        XCTAssertTrue(containers.filtered(matching: "not-installed").isEmpty)
    }

    func testSortedByDiskSizePlacesKnownSizesFirstAndMissingSizesLast() {
        let large = container(name: "Large", identifier: "com.example.large", path: "/app/large")
        let small = container(name: "Small", identifier: "com.example.small", path: "/app/small")
        let unknown = container(name: "Unknown", identifier: "com.example.unknown", path: "/app/unknown")

        let sorted = [unknown, small, large].sortedByDiskSize([
            large.id: 5_000,
            small.id: 100,
        ])

        XCTAssertEqual(sorted.map(\.id), [large.id, small.id, unknown.id])
    }
}
