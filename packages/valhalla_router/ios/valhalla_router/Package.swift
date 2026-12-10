// swift-tools-version: 5.9
import PackageDescription

// Valhalla 3.6.3 for iOS, from valhalla-mobile 0.6.6 (MIT, see
// LICENSE-valhalla-mobile.md). Only its prebuilt engine (binary target) and its
// small Objective-C++ bridge (Sources/ValhallaObjc, copied unchanged) are used:
// depending on the whole valhalla-mobile package pulled several extra Swift
// packages and package plugins whose resolution hung on the CI runner.
let valhallaMobileVersion = "0.6.6"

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
        .binaryTarget(
            name: "ValhallaWrapper",
            url: "https://github.com/Rallista/valhalla-mobile/releases/download/\(valhallaMobileVersion)/valhalla-wrapper.xcframework.zip",
            checksum: "b28e73f6d314fa7fea9f27f1ce8683867f3afec920411d35dddeb8419bbc5518"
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
