// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BirdCamera",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "BirdCameraCore", targets: ["BirdCameraCore"])],
    targets: [
        // Everything without a window: the camera's web API, collecting, the picture folder.
        .target(name: "BirdCameraCore", path: "Sources/BirdCameraCore"),
        .executableTarget(name: "BirdCamera", dependencies: ["BirdCameraCore"], path: "Sources/BirdCamera",
                          swiftSettings: [.unsafeFlags(["-parse-as-library"])]),
        .testTarget(name: "BirdCameraCoreTests", dependencies: ["BirdCameraCore"], path: "Tests/BirdCameraCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
