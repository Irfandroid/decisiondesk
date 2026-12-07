# Model card - german-logreg-v1

## Overview

| Field | Value |
| --- | --- |
| Version | `german-logreg-v1` |
| Type | Logistic regression (batch gradient descent, L2 = 0.001) |
| Target | Probability that an applicant is a bad payer (`P(bad)`) |
| Owner | Muhamad Irfan Afriyansyah |
| Artifact | `ml/models/model.json` (weights, scaler, metrics) |
| Serving | Postgres function `lp_submit_application`, weights in `lp_model_weights` |

## Dataset

- **Source:** UCI Statlog (German Credit Data), 1,000 applications, 1994.
- **URL:** https://archive.ics.uci.edu/dataset/144/statlog+german+credit+data
- **Label:** 700 good payers, 300 bad payers (target encoded as `1 = bad`).
- **Split:** 80/20 random split with seed 42 (800 train / 200 test).

The dataset is old, small, and German. It is useful for demonstrating the pipeline and for keeping the model explainable. It is not representative of Indonesian borrowers.

## Features

Nine features, all available at application time:

| Feature | Type | Mapping |
| --- | --- | --- |
| `duration_months` | numeric | requested tenor |
| `age` | numeric | applicant age |
| `employment_ordinal` | ordinal 0-4 | unemployed 0, contract 2, self-employed 3, permanent 4 |
| `credit_history_ordinal` | ordinal 0-4 | derived from months of credit history: 0, 1, 2, 3, 4 at 12/24/60 months |
| `purpose_vehicle` | binary | vehicle purpose |
| `purpose_education` | binary | education purpose |
| `purpose_business` | binary | business purpose |
| `purpose_home` | binary | home improvement purpose |
| `purpose_personal` | binary | personal purpose (medical has no training examples and maps to all-zero dummies) |

Numeric features are standardized with the training mean and standard deviation. The scaler is stored in the artifact and in `lp_model_weights`.

**Deliberately excluded:** raw loan amount and income. The dataset is denominated in 1994 Deutsche Mark; Indonesian rupiah amounts differ by orders of magnitude, and a linear model would extrapolate badly. Affordability is instead enforced by deterministic rules (DTI, loan-to-income) outside the model.

## Metrics (holdout, n = 200)

| Metric | Value |
| --- | --- |
| AUC | 0.6817 |
| Accuracy | 0.655 |
| Precision (bad) | 0.50 |
| Recall (bad) | 0.20 |
| Train AUC | 0.7125 |
| Base rate (bad) | 0.345 |

Recall is low by design at the 0.5 threshold: the model is conservative about calling someone bad, and the guardrail layer catches affordability problems the model cannot see. In production the threshold would be chosen with a cost matrix (expected loss vs. lost good business), not accuracy.

## Intended use

- Portfolio demonstration of an end-to-end decisioning system: training, versioned artifact, SQL serving, guardrails, human review, audit.
- Teaching and evaluation of model governance patterns.

## Out of scope

- Real credit approval, pricing, or collections.
- KYC, fraud detection, or bureau data integration.
- Any decision affecting a real person. The public demo is not a lending product.

## Limitations and risks

- **Distribution shift:** 1994 German applicants vs. modern Indonesian applicants.
- **Small sample:** 1,000 rows; holdout metrics have wide confidence intervals.
- **Proxy labels:** "bad payer" in the dataset, not default in a modern portfolio.
- **No protected attributes:** the dataset includes personal status and foreign-worker flags that we do not use. We also do not use gender or nationality, but fairness was not formally audited.
- **No calibration test:** probabilities are used for bands and thresholds, not for expected-loss calculations.
- **No drift monitoring yet:** a production system needs population stability and score-distribution checks.

## Ethical notes

Credit decisions are high-impact. This project keeps a human in the loop for anything ambiguous, records who decided and why, and avoids automating irreversible rejection without policy. A real deployment would need fair-lending testing, explainability for adverse action notices, and independent model validation.

## Reproduce

```bash
python ml/train.py        # deterministic with seed 42
python ml/export_sql.py
```
