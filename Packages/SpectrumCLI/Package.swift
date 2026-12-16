// swift-tools-version: 6.2
// The `spectrumkit` command-line tool: SpectrumCore's import, processing, analysis,
// fitting, band rules, export and project files, for scripts and pipelines
// (docs/cli.md). It is a separate package so the app never resolves the
// argument parser, and it uses SpectrumCore only, so it builds and is tested on
// Linux as well as macOS.
import PackageDescription

let package = Package(
    name: "SpectrumCLI",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "spectrumkit", targets: ["spectrumkit"])
    ],
    dependencies: [
        .package(path: "../SpectrumCore"),
        // Subcommands, options and help text. Pinned to the reviewed revision
        // recorded in docs/dependencies.md (1.7.1).
        .package(url: "https://github.com/apple/swift-argument-parser.git", revision: "626b5b7b2f45e1b0b1c6f4a309296d1d21d7311b")
    ],
    targets: [
        // Every command lives in the library so tests can parse and run them in
        // process; the executable only calls `SpectrumKitCommand.main()`.
        .target(
            name: "SpectrumCLIKit",
            dependencies: [
                .product(name: "SpectrumCore", package: "SpectrumCore"),
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .executableTarget(
            name: "spectrumkit",
            dependencies: ["SpectrumCLIKit"]
        ),
        .testTarget(
            name: "SpectrumCLITests",
            dependencies: ["SpectrumCLIKit"]
        )
    ]
)
