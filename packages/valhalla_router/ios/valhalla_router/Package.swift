// swift-tools-version: 5.9
import PackageDescription

// Valhalla 3.6.3 for iOS, from valhalla-mobile 0.6.6 (MIT, see
// LICENSE-valhalla-mobile.md). Only its prebuilt engine (binary target) and its
// small Objective-C++ bridge (Sources/ValhallaObjc, copied unchanged) are used:
// depending on the whole valhalla-mobile package pulled several extra Swift
// packages and package plugins whose resolution hung on the CI runner.
let package = Package(
    name: "valhalla_router",
    platforms: [
        .iOS("16.4")
    ],
    products: [
        .library(name: "valhalla-router", targets: ["valhalla_router"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        // Downloaded by tool/fetch_valhalla_engine.sh (not in git): letting
        // Xcode download it hung the CI build.
        .binaryTarget(
            name: "ValhallaWrapper",
            path: "Frameworks/valhalla-wrapper.xcframework"
        ),
        .target(
            name: "ValhallaObjc",
            dependencies: ["ValhallaWrapper"],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(
            name: "valhalla_router",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "ValhallaObjc",
            ],
            resources: [
                // Valhalla's default service config and the IANA time zone
                // database its date library reads from Library/tzdata.
                .copy("Resources/default.json"),
                .copy("Resources/tzdata.tar"),
            ]
        ),
    ],
    cLanguageStandard: .gnu17,
    cxxLanguageStandard: .cxx20
)
