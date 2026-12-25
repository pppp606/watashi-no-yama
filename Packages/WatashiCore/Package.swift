// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WatashiCore",
    defaultLocalization: "ja",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "WatashiCore", targets: ["WatashiCore"]),
        .library(name: "WatashiServices", targets: ["WatashiServices"]),
    ],
    dependencies: [
        // 端末内の経路探索（BRouter を J2ObjC で変換）。事前に scripts/build-brouterkit.sh が必要
        .package(path: "../BRouterKit"),
        // シリーズ共有のコード（隣に置いた watashi-no-kihon）
        .package(path: "../../../watashi-no-kihon"),
    ],
    targets: [
        /// 純粋な計算ロジック（ルート照合、標高、予測、交通、検証）。UI・通信に依存しない
        .target(name: "WatashiCore"),
        /// 通信・端末内保存（LLM、BRouter、国土地理院、Overpass、Keychain）
        .target(name: "WatashiServices", dependencies: ["WatashiCore", .product(name: "BRouterKit", package: "BRouterKit"), .product(name: "SeriesShared", package: "watashi-no-kihon")]),
        .testTarget(
            name: "WatashiCoreTests",
            dependencies: ["WatashiCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "WatashiServicesTests",
            dependencies: ["WatashiServices", "WatashiCore", .product(name: "SeriesShared", package: "watashi-no-kihon")]
        ),
    ]
)
