// swift-tools-version: 5.9
import PackageDescription

// MrkDiff = MrDiff（無料 CLI・MIT）の有償 GUI。**fork ではなく依存。**
//
//   MrDiffCore (public / MIT)  ──┐
//   MrLicense  (private)       ──┴─→ MrkDiffApp (library) ─→ MrkDiff (executable)
//
// 判定（BinaryDiff / PixelDiff / ImageLoading）は公開コアをそのまま引く。
// **見せる側（この repo）のコードは公開リポへ 1 行も入れない** ── 公開した瞬間に MIT になり、
// 取り消せない。.githooks/pre-push が公開リポ宛の push を URL で拒否する（sh scripts/setup.sh）。
//
// path 依存にしてあるのは、core を直しながら GUI を動かすため（`~/Git/MrDiff` と
// `~/Git/MrLicense` が隣にある前提）。**core の修正は必ず公開リポ側で書く。**
// MrkEditor（MrEditor の有償版）と同じ形。
let package = Package(
    name: "MrkDiff",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MrkDiff", targets: ["MrkDiff"]),
    ],
    dependencies: [
        .package(path: "../MrDiff"),
        .package(path: "../MrLicense"),
    ],
    targets: [
        // アプリの中身。**テストできるようライブラリにしてある**（実行ファイルは 1 行）。
        .target(
            name: "MrkDiffApp",
            dependencies: [
                .product(name: "MrDiffCore", package: "MrDiff"),
                .product(name: "MrLicense", package: "MrLicense"),
            ]
        ),
        .executableTarget(name: "MrkDiff", dependencies: ["MrkDiffApp"]),
        .testTarget(name: "MrkDiffAppTests", dependencies: ["MrkDiffApp"]),
    ]
)
