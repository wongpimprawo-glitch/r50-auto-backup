// swift-tools-version: 5.9
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "R50Spike",
    platforms: [.iOS("17.0")],
    products: [
        .iOSApplication(
            name: "R50Spike",
            targets: ["AppModule"],
            bundleIdentifier: "io.github.r50backup.spike",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.pad],
            supportedInterfaceOrientations: [.portrait, .landscapeRight, .landscapeLeft, .portraitUpsideDown(.when(deviceFamilies: [.pad]))]
        )
    ],
    targets: [
        .executableTarget(name: "AppModule", path: ".")
    ]
)
