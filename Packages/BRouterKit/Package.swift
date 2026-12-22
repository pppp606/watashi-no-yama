// swift-tools-version: 6.0
// 端末内の経路探索（BRouter を J2ObjC で変換したもの）。Artifacts は scripts/build-brouterkit.sh で生成する（Git 管理外）
import PackageDescription

let package = Package(
    name: "BRouterKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "BRouterKit", targets: ["BRouterKit"])],
    targets: [
        .binaryTarget(name: "BRouterKitC", path: "Artifacts/BRouterKitC.xcframework"),
        .binaryTarget(name: "JRE", path: "Artifacts/JRE.xcframework"),
        .target(
            name: "BRouterKit",
            dependencies: ["BRouterKitC", "JRE"],
            resources: [.copy("Profiles")],
            linkerSettings: [
                .linkedLibrary("iconv"), .linkedLibrary("z"), .linkedLibrary("c++"),
                .linkedFramework("Security"),
            ]
        ),
        .testTarget(name: "BRouterKitTests", dependencies: ["BRouterKit"]),
    ]
)
