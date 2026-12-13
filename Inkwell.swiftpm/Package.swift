// swift-tools-version: 5.8

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Inkwell",
    platforms: [
        .iOS("16.0")
    ],
    products: [
        .iOSApplication(
            name: "Inkwell",
            targets: ["AppModule"],
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .pencil),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ],
            capabilities: [
                .camera(purposeString: "Take a photo to insert into a note or save in your library.")
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: ".",
            resources: [
                .copy("Resources/MathModel"),
                .copy("Resources/KaTeX"),
                .copy("Resources/TopicBridge"),
                .copy("Resources/NativeCodexNotices")
            ]
        )
    ]
)
