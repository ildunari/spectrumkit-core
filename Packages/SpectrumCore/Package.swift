// swift-tools-version: 6.2
// SpectrumCore holds the app's UI-free spectroscopy logic: data models, import,
// processing and fitting. Keeping it out of the app target lets it be tested with
// `swift test` without launching the app.
import PackageDescription

let package = Package(
    name: "SpectrumCore",
    platforms: [.macOS(.v15), .iOS(.v26)],
    products: [
        .library(name: "SpectrumCore", targets: ["SpectrumCore"])
    ],
    dependencies: [
        // CSV/TSV tokenizing (quotes, embedded delimiters). Pinned to the reviewed
        // revision recorded in docs/dependencies.md.
        .package(url: "https://github.com/swiftcsv/SwiftCSV.git", revision: "324d583f2e6eb587c62bcd8574693d5c4f9b6eff"),
        // Bounded least squares, used as a second fitter behind CurveFitter. It
        // imports Accelerate without a fallback, so it is linked on macOS only;
        // see docs/dependencies.md.
        .package(url: "https://github.com/ChrisGVE/NumericSwift.git", revision: "57c8005fc31dabec8fec37c3b6e637d14fb4e63d")
    ],
    targets: [
        .target(
            name: "SpectrumCore",
            dependencies: [
                "SwiftCSV",
                .product(name: "NumericSwift", package: "NumericSwift", condition: .when(platforms: [.macOS]))
            ],
            exclude: ["BandRules/SCORING.md"],
            resources: [.process("BandRules/Resources"), .copy("Library/ReferenceSeed")]
        ),
        .testTarget(
            name: "SpectrumCoreTests",
            dependencies: ["SpectrumCore"]
        )
    ]
)
