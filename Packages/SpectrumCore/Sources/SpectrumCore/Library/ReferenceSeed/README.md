# Bundled reference spectra

The 22 references SpectrumKit ships with. Each `seed.*.json` is one `ReferenceEntry`
(spectrum, identity, SMILES where one structure fits, and full provenance). The
values are stored exactly as the source files give them; nothing is smoothed,
baseline-corrected or resampled. `ReferenceLibrary.bundled()` reads this folder,
and every file's content hash is checked when it loads.

Do not edit these files by hand: run `scripts/build-reference-seed.sh`, which
downloads the original files, checks their SHA-256 against the values in the
script, and writes every entry with `spectrumkit library add`. It finishes with
`spectrumkit library check --as-bundled`, which fails on missing provenance or a
license that does not allow bundling (`ReferenceProvenanceCheck`).

## Sources and licenses

Only CC0-1.0 and CC-BY-4.0 data is bundled. CC-BY-4.0 asks that the authors are
credited when the data is shared; the app shows the credits under Help >
Acknowledgements (`NOTICE-ReferenceSpectra.txt`), and every entry carries its own
`attribution`.

| References | Source | License | Credit |
| --- | --- | --- | --- |
| Aspirin, ibuprofen and paracetamol tablets (the first of 50 spectra each) | [Zenodo 20517832](https://doi.org/10.5281/zenodo.20517832), `analgesics.csv` | CC-BY-4.0 | Herrera E.Z., Mello Román J.C. (2026) |
| 14 fibres: PET, nylon 6, nylon 6,6, PP, PE, acrylic, modacrylic, cellulose di- and triacetate, cotton, lyocell, silk, wool, para-aramid (one undyed sample each, original PerkinElmer `.sp` files, Frontier FT-IR with Universal ATR) | FasTEX, [Mendeley Data rx3fjgz96x v3](https://doi.org/10.17632/rx3fjgz96x.3) | CC-BY-4.0 | Parkar R., Jain A., Prendergast-Miller M., Stanton T., Sheridan K., Gallidabino M. (2026) |
| Irinotecan (CPT-11), chitosan | [Zenodo 18009054](https://doi.org/10.5281/zenodo.18009054) | CC-BY-4.0 | Piotrowska U., Orzechowska K. |
| Poly(acrylic acid) | [Dryad 10.5061/dryad.3bk3j9kmn](https://doi.org/10.5061/dryad.3bk3j9kmn) (Zenodo 6422486) | CC0-1.0 | Alberts E., Fernando P., Thornell T., George H., Koval A.M., Shukla M.K. |
| PHBV | [Zenodo 17195859](https://doi.org/10.5281/zenodo.17195859) | CC-BY-4.0 | Rebocho A.T., Torres C.A.V., Freitas F., et al. |
| Silk fibroin film | [Zenodo 17806064](https://doi.org/10.5281/zenodo.17806064) | CC-BY-4.0 | Fischer M., Seib F.P. |

## What to know before trusting a match

- The three drugs are commercial tablets, not pure drug substance. Their spectra
  include excipient bands, and some tablet brands match cotton or lyocell first
  because their cellulose filler dominates the spectrum.
- Where the source does not state the instrument or sampling technique, the entry
  says "Not stated by the source" instead of guessing.
- The analgesic files do not label their y axis; the values (about -0.1 to 0.5)
  are read as absorbance. The PHBV file says "a.u." for values from 27 to 101,
  read as % transmittance. Each entry's `notes` says so.
- Polymer SMILES describe the repeat unit with `*` at the attachment points.
  Copolymers, proteins and partly substituted cellulose have no SMILES.

Not bundled, and why: NIST and SDBS spectra are not openly licensed; the Open
Specy library's license is listed as "Other" on OSF; INFRA-ART (Zenodo 21993883)
is CC-BY-NC-4.0. Users can still add such spectra to their own library.

## How well matching works

`ReferenceSearchValidationTests` searches held-out spectra of the same materials
(different measurements, not in this folder) against these references with the
default settings (first-derivative correlation, 650–4000 cm⁻¹, CO₂ region left out):

- Analgesic tablets: 146 of 147 against the four drugs; 136 of 147 against the
  whole library (cellulose fillers), with the right drug in the top three for 142.
- Textile fibres from 26 subtypes: 134 of 146 by fibre type, 139 of 146 when
  natural and regenerated cellulose, and acrylic and modacrylic, count as the same
  polymer.
