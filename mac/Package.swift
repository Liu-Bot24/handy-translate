// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HandyTranslate",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "HandyTranslate", targets: ["HandyTranslate"])],
    targets: [.executableTarget(name: "HandyTranslate")]
)
