# Band-rule scoring

How `BandRuleScorer` turns picked peaks into tentative functional-group assignments
(D09, roadmap M6). The catalog is `Resources/band-rules.json`; its layout is in
`docs/data-model.md` ("Band rules").

**Confidence is calibrated, not measured.** It starts from how likely a group is before
looking at the spectrum, and every expected band that is found or missing moves it up
or down by how surprising that is. On the 24 labelled real spectra of the band-rule
benchmark (`Tests/SpectrumCoreTests/Fixtures/BandBenchmark/`), groups shown above 80%
were present 93% of the time, groups below 20% 7% of the time, and in every band in
between the share present was within about 25 points of the confidence shown. That makes the percentages comparable between groups. It does not make
them a measured probability for a new sample: the benchmark is small, and its
constants were chosen while looking at it (see "Known limits"). Band positions
support tentative assignments, not compound identification
(docs/research-validation.md).

## Inputs

- Peaks in cm⁻¹, each with a strength (prominence by default) and, when measured, a
  FWHM. `Spectrum.assignBands(catalog:)` converts nm or µm axes to cm⁻¹ point by point,
  then picks peaks with a minimum prominence of 2% of the y span, at least 4 cm⁻¹ apart,
  so the same data give the same bands in any supported x unit.
- The measured wavenumber range. A band outside it counts as **not measured** and is
  left out instead of counting against the rule. A rule whose primary band lies
  outside it is not evaluated.
- Relative strength is a peak's strength divided by the strongest peak between
  `referenceRange` (600–4000 cm⁻¹), leaving out `referenceExclusion` (2280–2400 cm⁻¹,
  atmospheric CO₂). Detector-edge artefacts below 600 cm⁻¹ are often the tallest peaks
  in a file, and counting them made every real band look weak.

## One band: how well a peak fits

For each expected band the scorer tries every peak not already used by this rule and
keeps the one with the highest band score:

```text
band score = position × strength × width
```

| Factor | Rule | Default |
| --- | --- | --- |
| position | 1 inside the range; falls linearly to 0 at `positionTolerance` outside it | 15 cm⁻¹ |
| strength | relative strength r. "strong" needs r ≥ `strongFraction`, "medium" r ≥ `mediumFraction`; below that the factor falls linearly from 1 to `factorFloor` at r = 0. "weak" and "variable" always give 1 | 0.4, 0.08, floor 0.3 |
| width | "broad" needs FWHM ≥ `broadMinimumWidth` (else linear from `factorFloor`); "sharp" needs FWHM ≤ `sharpMaximumWidth` (else `sharpMaximumWidth ÷ FWHM`, not below the floor). Unknown FWHM gives 1 | 100 cm⁻¹, 50 cm⁻¹ |

A band whose best score is below `minimumBandScore` (0.2) counts as **missing**.
Primary bands are matched first, so the strongest evidence gets first pick of the
peaks, and a peak serves at most one band within a rule. Among equal band scores the
stronger peak wins, then the one nearer the middle of the range. Different rules may
share a peak; overlap is real in IR.

`strongFraction` was 0.25 in the first version. Real ATR spectra put many bands of
unrelated groups above a quarter of the strongest peak, so "strong" now means at least
40% of it.

## Evidence: how much a found band says

A peak at the right place means little if a peak usually sits there anyway. For each
band the scorer works out two probabilities:

- **q**, the chance the band shows when the group is present: 0.5 + 0.4 × weight, so
  0.9 for a primary band and 0.7 for a default supporting band (weight 0.5).
- **p**, the chance a peak that fits turns up anyway, in a spectrum without the group.

p comes from `BandBackground.typical`, a table of how many picked peaks a typical
mid-IR spectrum has per cm⁻¹ in each region (600–900, 900–1200, …, 3700–4000 cm⁻¹),
counted at three strengths (any, at least 8%, at least 25% of the strongest peak) with
the share of sharp and broad peaks in each region. Above 25% the count falls off by a
measured tail (half as many peaks at 50%, 15% as many at 100%). The table was measured
on the 24 benchmark spectra, counting every peak whatever the sample contains.

```text
expected peaks = Σ over regions  density(at least the found peak's strength)
                                 × overlap with the band's range ± tolerance/2
                                 × the region's share of peaks with the band's width
p = 1 − e^(−expected peaks), kept between 0.01 and 0.99
```

The found peak's strength is capped at `strengthCreditCap` (0.5) for this: some peak
has to be the strongest, and it is usually in the crowded fingerprint, so "the
strongest peak is here" is weaker evidence than the counts alone say.

Typical values: a peak at least half the strongest at 1070–1150 cm⁻¹ (ether C–O–C)
turns up by chance in about one spectrum in five; a sharp peak a tenth of the
strongest at 2210–2260 cm⁻¹ (nitrile) in about one in thirty.

Each band then multiplies the odds that the group is present:

| Band | Odds multiplied by |
| --- | --- |
| found | (q + p − qp) ÷ p. The numerator is the chance of seeing a peak there if the group is present: its own band or a chance one |
| missing | 1 − q |
| partly fitting (band score s) | the found factor to the power s times the missing factor to the power 1 − s, so a poor fit counts partly against the group |
| not measured | 1 |

## One rule

- Every primary band must be found, or the rule does not match at all.
- Start from the prior odds: the rule's `prior` from the catalog, or
  `BandScoringOptions.prior` (0.12, the share of (sample, group) pairs that are
  present in the benchmark). Nitro, azide, terminal alkyne, nitrile, sulfonamide,
  thiol, phosphate and anhydride set `prior` 0.03: none of them occurs in the 24
  benchmark samples, and a typical drug-delivery or biomaterials lab rarely measures
  them, so a chance pair of fingerprint peaks should not make them look likely.
- Multiply by every band's factor and turn the odds back into a probability.
- **One band is never enough.** When only one expected band is found, confidence is
  held at `singleBandCap` (50%) however well it fits, with a sentence saying so.
  Single-band rules (ether, nitrile, azide, thiol, tertiary amide) can therefore show
  as "possible" but never as likely.
- `foundCount` of `measuredCount` gives the "2 of 3" support column in the band report.

## Explaining away

A supporting band whose peak a more confident rule also uses (for any band) counts for
less: its positive evidence is multiplied by 1 − that rule's confidence, and the band's
sentence names the rule. This is the "supporting bands in crowded regions are easily
matched by another group's band" problem of the first version. Confidences from before
this step are used throughout, so the order of rules does not matter. Primary bands
shared between rules are handled by conflicts instead.

## Conflicts

Rules list the rules that read the same band differently (ketone, ester and acid C=O;
amide I and the water bend; ester, ether and phosphate C–O). Two such rules conflict
when they share a peak that at least one of them uses for a primary band.

The weaker rule's confidence is multiplied by `ambiguityPenalty` (0.5), once however
many conflicts it loses. "Weaker" is decided in this order:

1. A rule with no evidence of its own (every found band sits on a peak the other rule
   also uses) loses to one that has some. This is why the 1085 cm⁻¹ peak in a
   phosphodiester goes to phosphate (which also has 1230 cm⁻¹) rather than ether.
2. Lower base confidence.
3. Lower explained weight (weight × band score summed over found bands).

On a full tie neither is lowered. Both rules get the other's id in `alternatives` and a
sentence in `explanation`, so the report can show the alternative instead of hiding it.
A conflict says one explanation is better, not that the other group is absent: a
PEG–PLGA copolymer has both ether and ester.

Matches below `minimumConfidence` (0.05) are dropped. The likely groups card uses
`BandRuleReport.likely(threshold: 0.6)` and `hiddenCount(threshold:)`. Matches are
sorted by confidence, then explained weight, then id.

## Explanations

Each match carries one sentence per expected band (where the peak is relative to the
range, its relative strength and width, its band score, how often such a peak turns up
by chance, whether another rule already accounts for it, or that it is missing or not
measured), a summary line first ("Ester C=O: confidence 91%, 3 of 3 expected bands
found."), a line when the one-band cap applies and a line per conflict. The structured
numbers are on `BandEvidence` (`score`, `chance`, `evidence`, `explainedBy`) for the
report table.

## Benchmark

`Fixtures/BandBenchmark/benchmark.json` labels 24 real spectra from `TestData/spectra`
(drugs, polyesters, poly(acrylic acid), chitosan and polysaccharide hydrogels,
proteins, cells, plasma, silica, chert, soil). For each sample a group is present,
absent, or not judged (minor components, groups the rule cannot fairly be asked
about). `BandBenchmarkTests` runs the whole pipeline (peak picking and scoring) and
checks precision, recall, Brier score, ranking AUC and calibration against thresholds.
The numbers before and after this method are in that folder's README.

## Known limits

- The background table, `strongFraction`, the rare-group priors and the conflict order
  were chosen while looking at the benchmark, so its numbers are an optimistic,
  in-sample estimate. Measuring the background on half the spectra and testing on the
  other half gave precision 0.83 and recall 0.31 instead of 0.90 and 0.38. New
  labelled spectra are the honest test.
- The benchmark leans towards biopolymers and proteins, which makes 1500–1700 and
  3000–3700 cm⁻¹ look crowded. Spectra of synthetic small molecules may be scored
  more cautiously than they deserve.
- Shoulders that peak picking does not resolve cannot be matched. Weak C–H stretches
  on a broad O–H band are the common case (aspirin, polysaccharides); curve fitting
  (M7) can supply component centres as peaks instead.
- Relative strength depends on the strongest peak. A sample dominated by one very
  strong band (Si–O in glass, water) makes everything else look weak.
- A hydrochloride salt's broad N–H⁺ band looks like an acid O–H (irinotecan scores as
  an acid).
- Single-band groups (ether in particular, whose one band sits in the crowded C–O
  region) can never be called likely. That is deliberate, but it means PEG and
  polysaccharide ethers show as "possible".
