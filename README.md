# SpectrumKit Core

Swift libraries and a CLI to import, process, compare, and export spectroscopy data, including FTIR spectra. This is the standalone analysis engine and CLI, not the SwiftUI app or its signing and release infrastructure. App downloads live in [SpectrumKit Releases](https://github.com/ildunari/SpectrumKit-releases).

## Try it

Use Swift 6.2 or later. From the repository root:

```sh
swift run --package-path Packages/SpectrumCLI spectrumkit info examples/synthetic-ftir.csv -f table
swift test --package-path Packages/SpectrumCore
swift test --package-path Packages/SpectrumCLI
```

[`examples/synthetic-ftir.csv`](examples/synthetic-ftir.csv) contains simulated points solely to exercise import. It is not experimental or reference data.

The author's code is MIT-licensed. Third-party code and the published reference spectra retain their own terms. See [NOTICE](NOTICE), [licenses](licenses/) and the source and license metadata stored with each reference spectrum.
