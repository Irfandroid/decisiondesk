"""Train the credit-risk logistic regression used by DecisionDesk.

Dataset: UCI Statlog (German Credit Data), 1000 applications, 1994.
Source: https://archive.ics.uci.edu/dataset/144/statlog+german+credit+data

The model is intentionally small: 11 standardized features, trained with
batch gradient descent in numpy so the repository has no heavy ML dependency.
Output: ml/models/model.json (weights, scaler, metrics, model version).
"""
from __future__ import annotations

import argparse
import json
import math
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent
DATA = ROOT / "data" / "german.data"
OUT = ROOT / "models" / "model.json"

FEATURES = [
    "duration_months",
    "age",
    "employment_ordinal",
    "credit_history_ordinal",
    "purpose_vehicle",
    "purpose_education",
    "purpose_business",
    "purpose_home",
    "purpose_personal",
]

EMPLOYMENT = {"A71": 0.0, "A72": 1.0, "A73": 2.0, "A74": 3.0, "A75": 4.0}
CREDIT_HISTORY = {"A30": 4.0, "A31": 4.0, "A32": 3.0, "A33": 1.0, "A34": 0.0}
PURPOSE = {
    "A40": "purpose_vehicle",
    "A41": "purpose_vehicle",
    "A42": "purpose_personal",
    "A43": "purpose_personal",
    "A44": "purpose_personal",
    "A45": "purpose_home",
    "A46": "purpose_education",
    "A47": "purpose_personal",
    "A48": "purpose_education",
    "A49": "purpose_business",
    "A410": "purpose_personal",
}


def row_to_features(cols: list[str]) -> list[float]:
    """Map one raw German Credit row to the 11 model features."""
    values = {
        "duration_months": float(cols[1]),
        "age": float(cols[12]),
        "employment_ordinal": EMPLOYMENT[cols[6]],
        "credit_history_ordinal": CREDIT_HISTORY[cols[2]],
        "purpose_vehicle": 0.0,
        "purpose_education": 0.0,
        "purpose_business": 0.0,
        "purpose_home": 0.0,
        "purpose_personal": 0.0,
    }
    purpose = PURPOSE[cols[3]]
    values[purpose] = 1.0
    return [values[name] for name in FEATURES]


def load_dataset(path: Path) -> tuple[np.ndarray, np.ndarray]:
    rows: list[list[float]] = []
    labels: list[int] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        cols = line.split()
        if len(cols) != 21:
            raise ValueError(f"unexpected row width {len(cols)}")
        rows.append(row_to_features(cols))
        # target 1 = good payer, 2 = bad payer. Model predicts P(bad).
        labels.append(1 if cols[20] == "2" else 0)
    return np.asarray(rows, dtype=np.float64), np.asarray(labels, dtype=np.float64)


def sigmoid(z: np.ndarray) -> np.ndarray:
    return 1.0 / (1.0 + np.exp(-np.clip(z, -30, 30)))


def auc_score(y: np.ndarray, scores: np.ndarray) -> float:
    positive = scores[y == 1]
    negative = scores[y == 0]
    if len(positive) == 0 or len(negative) == 0:
        return 0.5
    wins = 0.0
    for score in positive:
        wins += float((negative < score).sum()) + 0.5 * float((negative == score).sum())
    return float(wins / (len(positive) * len(negative)))


def train(x: np.ndarray, y: np.ndarray, iterations: int = 3000, lr: float = 0.15, l2: float = 1e-3):
    mean = x.mean(axis=0)
    std = x.std(axis=0)
    std[std == 0] = 1.0
    xs = (x - mean) / std
    weights = np.zeros(xs.shape[1], dtype=np.float64)
    intercept = 0.0
    n = float(len(y))
    for _ in range(iterations):
        p = sigmoid(xs @ weights + intercept)
        error = p - y
        weights -= lr * (xs.T @ error / n + l2 * weights)
        intercept -= lr * float(error.mean())
    return weights, intercept, mean, std


def evaluate(y: np.ndarray, p: np.ndarray) -> dict:
    pred = (p >= 0.5).astype(np.float64)
    tp = float(((pred == 1) & (y == 1)).sum())
    fp = float(((pred == 1) & (y == 0)).sum())
    fn = float(((pred == 0) & (y == 1)).sum())
    precision = tp / (tp + fp) if tp + fp else 0.0
    recall = tp / (tp + fn) if tp + fn else 0.0
    return {
        "auc": round(auc_score(y, p), 4),
        "accuracy": round(float((pred == y).mean()), 4),
        "precision_bad": round(precision, 4),
        "recall_bad": round(recall, 4),
        "bad_rate": round(float(y.mean()), 4),
        "n": int(len(y)),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data", type=Path, default=DATA)
    parser.add_argument("--out", type=Path, default=OUT)
    args = parser.parse_args()

    x, y = load_dataset(args.data)
    rng = np.random.default_rng(42)
    idx = rng.permutation(len(y))
    split = int(len(y) * 0.8)
    train_idx, test_idx = idx[:split], idx[split:]

    weights, intercept, mean, std = train(x[train_idx], y[train_idx])
    test_p = sigmoid(((x[test_idx] - mean) / std) @ weights + intercept)
    metrics = evaluate(y[test_idx], test_p)
    train_p = sigmoid(((x[train_idx] - mean) / std) @ weights + intercept)
    metrics["train_auc"] = evaluate(y[train_idx], train_p)["auc"]

    version = "german-logreg-v1"
    payload = {
        "version": version,
        "trained_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "dataset": "UCI Statlog German Credit Data (1000 rows, 1994)",
        "target": "P(bad payer)",
        "intercept": round(float(intercept), 6),
        "features": [
            {
                "name": name,
                "weight": round(float(w), 6),
                "mean": round(float(m), 6),
                "std": round(float(s), 6),
            }
            for name, w, m, s in zip(FEATURES, weights, mean, std)
        ],
        "metrics": metrics,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    print(json.dumps({"version": version, "metrics": metrics, "out": str(args.out)}, indent=2))
    if not math.isfinite(float(intercept)):
        raise SystemExit("non-finite intercept")


if __name__ == "__main__":
    main()
