// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "M04SCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "M04SCore", targets: ["M04SCore"])],
    targets: [
        .target(name: "M04SCore"),
        .target(name: "PrintHelperSupport", path: "Mac/HelperManagement"),
        .testTarget(name: "PrintHelperTests", dependencies: ["PrintHelperSupport"]),
        .testTarget(name: "M04SCoreTests", dependencies: ["M04SCore"])
    ],
    swiftLanguageModes: [.v5]
)
