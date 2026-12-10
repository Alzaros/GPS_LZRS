// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "valhalla_router",
    platforms: [
        // valhalla-mobile requires iOS 16.4.
        .iOS("16.4")
    ],
    products: [
        .library(name: "valhalla-router", targets: ["valhalla_router"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        // Valhalla 3.6.3 compiled for iOS (prebuilt xcframework).
        .package(url: "https://github.com/Rallista/valhalla-mobile.git", exact: "0.6.6"),
        // Config models used by valhalla-mobile (same version range as it declares).
        .package(url: "https://github.com/Rallista/valhalla-openapi-models-swift.git", .upToNextMinor(from: "0.6.0"))
    ],
    targets: [
        .target(
            name: "valhalla_router",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "Valhalla", package: "valhalla-mobile"),
                .product(name: "ValhallaConfigModels", package: "valhalla-openapi-models-swift")
            ]
        )
    ]
)
