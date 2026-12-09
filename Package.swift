// swift-tools-version: 5.9
import PackageDescription

// MrkDiff = MrDiff（CLI）の macOS GUI。どちらも MIT。判定のコア（MrDiffCore）は MrDiff を依存として引く。
//
// コアを直しながら GUI を動かすときは、下の url を `.package(path: "../MrDiff")` に差し替える
// （MrDiff を隣に clone しておく）。コアの修正は MrDiff 側に書く。
let package = Package(
    name: "MrkDiff",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MrkDiff", targets: ["MrkDiff"]),
    ],
    dependencies: [
        .package(url: "https://github.com/MR-TABATA/MrDiff.git", from: "0.9.1"),
    ],
    targets: [
        // アプリの中身。**テストできるようライブラリにしてある**（実行ファイルは 1 行）。
        .target(
            name: "MrkDiffApp",
            dependencies: [
                .product(name: "MrDiffCore", package: "MrDiff"),
            ]
        ),
        .executableTarget(name: "MrkDiff", dependencies: ["MrkDiffApp"]),
        .testTarget(name: "MrkDiffAppTests", dependencies: ["MrkDiffApp"]),
    ]
)
