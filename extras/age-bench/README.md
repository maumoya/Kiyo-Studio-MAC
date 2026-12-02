# age-bench

Fits and measures Kiyo Studio's LOOK AGE (`driver/Camera/AgeModel.swift`). It builds the app's own
`AgeModel.swift` and `AgeWeights.swift`, so the bench and the app run the same code.

```
sh run.sh extract labels_train.csv FAIRFACE_DIR train.tsv   # face crop + Vision feature print per picture
sh run.sh extract labels_val.csv   FAIRFACE_DIR val.tsv
sh run.sh fit train.tsv ../../driver/Camera/AgeWeights.swift  # ridge read-out, lambda picked on 10% of train
sh run.sh eval val.tsv                                        # MAE in years, old formula vs AgeModel
```

Data: FairFace (padding 0.25 images and labels from the official repo, joojs/fairface @ fb823086).
Ages come in 9 bins; MAE is measured against the bin midpoint, in-bin MAE counts 0 inside the bin.

## Result (held-out FairFace validation split, 10,801 faces)

| | MAE | in-bin MAE | right bin |
|---|---|---|---|
| Before: wrinkle formula, all ages | 13.74 y | 9.51 y | 28.1% |
| After: AgeModel, all ages | 7.45 y | 3.75 y | 42.1% |
| Before: wrinkle formula, adults 20+ (8,088) | 13.10 y | 8.96 y | 37.6% |
| After: AgeModel, adults 20+ | 7.20 y | 3.44 y | 44.8% |

Trained on 85,510 FairFace training faces (1,234 had no face found). The validation split was never used to fit.

## Licence

FairFace is CC BY 4.0 (commercial use allowed with attribution): Kärkkäinen, K. and Joo, J., "FairFace: Face
Attribute Dataset for Balanced Race, Gender, and Age for Bias Measurement and Mitigation", WACV 2021. Only the
768 fitted numbers in `AgeWeights.swift` ship; no FairFace picture is in this repo or the app. The pictures come
from YFCC-100M Flickr photos, which carry their own licences; download them yourself to rerun the bench.

Not used: UTKFace (non-commercial only), IMDB-WIKI and AgeDB (academic research only), APPA-REAL and FG-NET (no
licence found), and pretrained age models built on those sets.
