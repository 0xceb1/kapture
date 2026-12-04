// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kapture",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Kapture",
            path: "Sources/Kapture",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("WebKit"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
