// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BirdCamera",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [.library(name: "BirdCameraCore", targets: ["BirdCameraCore"])],
    dependencies: [
        // Automatic updates, in the Mac app only.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Everything without a window: the camera's web API, collecting, the picture folder.
        .target(name: "BirdCameraCore", path: "Sources/BirdCameraCore"),
        .executableTarget(name: "BirdCamera", dependencies: ["BirdCameraCore", .product(name: "Sparkle", package: "Sparkle", condition: .when(platforms: [.macOS]))], path: "Sources/BirdCamera",
                          swiftSettings: [.unsafeFlags(["-parse-as-library"])]),
        .testTarget(name: "BirdCameraCoreTests", dependencies: ["BirdCameraCore"], path: "Tests/BirdCameraCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
