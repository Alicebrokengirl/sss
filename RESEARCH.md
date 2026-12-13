# The Last Bus · experimental methods

## Terrain sensitivity

`server.py` injects the terrain provider into the interactive assessments. `terrain.py` reads [Terrain Tiles on AWS](https://registry.opendata.aws/terrain-tiles/) in Terrarium format (Mapzen terrain, zoom 12). With Pillow installed, RGB pixels decode to `256 R + G + B / 256 − 32768` metres. The server samples each cell centre by bilinear interpolation across tile boundaries. It caches up to 48 tiles in memory. Missing or invalid elevations give an explicitly labelled flat run. The elevation chart is a west-to-east transect through the central grid row, with the whole grid’s min/max as its scale.

For a transition between neighbouring cells, grade is elevation gain divided by horizontal distance. The illustrative speed multiplier is `2 ** clamp(grade / 0.30, -1, 1)`. It ranges from 0.5 to 2. This is a sensitivity assumption, not a calibrated law. The comparison run keeps the same wind, land cover, ignition, firebreaks and horizon and removes only the slope factor. Area is the sum of reached grid cells, clipped to the domain. It is not a measured burn scar.

At Maiaky the 90-minute example produced 65.25 ha versus 66 ha on flat ground. The model reached the boundary. The [Chornobyl benchmark](ARCHIVE_VALIDATION.md) predates the slope factor and does not validate it. The model cannot establish that a road is safe.

## Smoke drift

Select the cloud icon during playback. The illustrative source is the average centre of cells reached in the preceding ten minutes. Tracers are emitted at 5–30 second intervals, depending on the wind speed. Each follows the constant horizontal wind for up to 15 minutes. The map fades tracers and draws a visual radius of `100 + 9 sqrt(age in seconds)` metres. Rewinding reconstructs the same trail. This is a visual convention: it does not predict emissions, PM2.5, visibility, health effects or plume height. It never changes evacuation constraints.

## Next-day label experiment

Source: Faroudja Abid, [Algerian Forest Fires](https://doi.org/10.24432/C5KW4N), UCI Machine Learning Repository, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The published CSV contains 244 region-days in two regions in 2012. The project derives consecutive-day pairs and publishes model parameters, held-out weather inputs, labels, scores and metrics in `risk_experiment_result.json`. A malformed field in a derived index on 14 July is unused: we take the first seven fields and the final label.

Run `python -X utf8 risk_experiment.py` from the repository root to download the pinned CSV, verify its SHA-256 and regenerate the report. Viewing the report uses the local result, without training on demand. `GET /api/research/validation` returns it under `experiment` alongside the separate spread study.

The logistic regression uses temperature (°C), relative humidity (%), wind (km/h) and precipitation (mm) on day D to classify the regional fire label on D+1. Pairing never crosses regions or skips dates. Standardization uses training inputs only. Each fit starts with zero weights, uses 600 full-batch gradient steps of 0.25, and applies an L2 gradient of 0.01 times each non-intercept weight. No next-day weather or derived indices are inputs. The baseline repeats the previous label.

Target dates in June–August are used for training; September is held out. The second, exploratory experiment fits a separate model using only pairs where the previous label was negative. A transition is not a confirmed new ignition.

| Experiment | Train | Test | Positive labels | Correct at 0.50 | Missed | False alarms | Baseline correct |
|---|---:|---:|---:|---:|---:|---:|---:|
| All days | 182 | 60 | 23 | 42 | 11 | 7 | 43 |
| After a negative day | 68 | 36 | 8 | 26 | 8 | 2 | 28 |

Balanced accuracy averages the true-positive and true-negative rates. The threshold slider illustrates trade-offs on these same cases; changing it is exploratory, not a new independent evaluation. At 0.25 the second model detects 7 of 8 transitions but generates 12 false alarms. These results cannot support operational warnings in Ukraine. No ML score is applied to Ukrainian map observations or the separate fire weather index.

### Follow-up: time-based threshold selection

After reviewing the September results, we tried fitting on June–July and selecting a threshold on August alone (highest balanced accuracy in increments of 0.05, ties closest to 0.50). We then refit on June–August and evaluated September at that fixed threshold. Because the study design was revised after inspecting September, this is exploratory and needs replication on new dates.

For transitions, August selected 0.35. September recall rose from 0/8 to 6/8 and balanced accuracy from 46.4% to 71.4%, but false alarms increased from 2 to 9 and correct classifications fell from 26 to 25 of 36. For all days the selected 0.85 threshold missed 22 of 23 events. The original 0.50 remains the default. The report stores both comparisons.

### Follow-up: limiting spread using prior perimeters

For each interval with two earlier observations we projected net growth per hour onto the next interval. We added reachable cells in order of simulated arrival within the previously observed domain. Each next perimeter was used for scoring only. This requires two historical perimeters and is not applicable to a single FIRMS detection.

On 17–18 April overall IoU improved from 0.335 to 0.954, below the unchanged perimeter's 0.978. The area estimate was 10,988 ha against 10,920 ha observed. **Newly reached cells alone had IoU 0.030**: the total area was close but the location of growth was poorly predicted.

Six Copernicus observations now cover five intervals. For the four intervals with sufficient history, mean new-cell IoU at 200 m was 0.0406 for the growth budget, 0.0351 for seeding only recent growth, 0.0337 for weighting by growth within 1 km and 0.0367 for prioritising cells with more affected neighbours. At 100 m the neighbour variant scored 0.0445 versus 0.0404. These are exploratory comparisons on one fire. No consistent gain justified replacing the baseline.

Interactive scenarios use available hourly Open-Meteo winds, holding the last value if the series ends. The directional coefficient is zero through 0.5 m/s, then 0.42 × sqrt((speed − 0.5)/2.5), capped at 0.75. This is an uncalibrated sensitivity assumption. Edge travel integrates each intervening period. Smoke tracers follow successive wind vectors. The fixed-weather Maiaky demo and historical fixed-wind benchmarks are separate.
