// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Rocket",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Rocket", targets: ["Rocket"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0")
    ],
    targets: [
        .target(name: "PublicHTTPS", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "RocketCore", dependencies: ["PublicHTTPS"]),
        .target(name: "LoginKeychain"),
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13304/llama-b13304-xcframework.zip",
            checksum: "3ebaf0c09aef6263a23a902cc6c4101692b62cb74fcde3f06d42db7d6059321d"
        ),
        .target(name: "RocketMetal", dependencies: ["RocketCore", "llama"]),
        .executableTarget(
            name: "Rocket",
            dependencies: [
                "RocketCore", "RocketMetal", "LoginKeychain", .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Apps",
            exclude: [
                "iOS", "macOS/README.md", "app.json", "eas.json", "package.json", "package-lock.json", "prepare_ios.py",
            ],
            sources: ["macOS/Rocket", "Shared"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "RocketCoreTests", dependencies: ["RocketCore"]),
        .testTarget(name: "RocketMetalTests", dependencies: ["RocketMetal", "RocketCore"]),
        .testTarget(name: "RocketTests", dependencies: ["Rocket", "RocketCore"]),
    ]
)
