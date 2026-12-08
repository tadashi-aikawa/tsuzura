// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tsuzura",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Tsuzura", targets: ["Tsuzura"])],
    dependencies: [
        .package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0"),
        // Command Line Toolsでもテスト用の内部モジュールが解決できるバージョンに固定する。
        .package(url: "https://github.com/swiftlang/swift-testing.git", exact: "0.12.0"),
    ],
    targets: [
        .target(name: "TsuzuraCore", dependencies: ["TOMLKit"]),
        .executableTarget(name: "Tsuzura", dependencies: ["TsuzuraCore"]),
        .testTarget(name: "TsuzuraCoreTests", dependencies: [
            "TsuzuraCore", .product(name: "Testing", package: "swift-testing"),
        ]),
        .testTarget(name: "TsuzuraTests", dependencies: [
            "Tsuzura", "TsuzuraCore", .product(name: "Testing", package: "swift-testing"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
