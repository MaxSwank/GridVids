// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GridVids",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "GridVids",
            targets: ["GridVids"]
        ),
    ],
    dependencies: [
        .package(path: "/home/troys/.cache/xtool-builds/AMSMB2"),
    ],
    targets: [
        .target(
            name: "GridVids",
            dependencies: [
                .product(name: "AMSMB2", package: "AMSMB2"),
            ],
            path: "GridVids",
            exclude: [
                "Info.plist",
                "Assets.xcassets",
                ".DS_Store",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "ios", "-Xlinker", "17.0", "-Xlinker", "27.1"]),
            ]
        ),
    ]
)
