// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmallharborAnalytics",
    platforms: [.iOS(.v14), .macOS(.v11), .tvOS(.v14)],
    products: [
        .library(name: "SmallharborAnalytics", targets: ["SmallharborAnalytics"]),
    ],
    targets: [
        .target(name: "SmallharborAnalytics", path: "ios/Sources/SmallharborAnalytics"),
        .testTarget(name: "SmallharborAnalyticsTests", dependencies: ["SmallharborAnalytics"], path: "ios/Tests/SmallharborAnalyticsTests"),
    ]
)
