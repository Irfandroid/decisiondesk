import json
import math
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import train  # noqa: E402


class FeatureMappingTest(unittest.TestCase):
    def test_row_maps_to_nine_features(self):
        cols = train.DATA.read_text(encoding="utf-8").splitlines()[0].split()
        values = train.row_to_features(cols)
        self.assertEqual(len(values), len(train.FEATURES))
        self.assertEqual(len(values), 9)
        # First row is A11, 6 months, A34, A43 (radio/TV -> personal), 1169 DM
        self.assertEqual(values[0], 6.0)   # duration
        self.assertEqual(values[1], 67.0)  # age
        self.assertEqual(values[8], 1.0)   # purpose_personal

    def test_vehicle_and_home_purposes(self):
        cols = ["A11", "12", "A34", "A40", "3000", "A61", "A73", "2", "A93", "A101", "4", "A121", "32", "A143", "A152", "1", "A173", "1", "A192", "A201", "1"]
        values = train.row_to_features(cols)
        self.assertEqual(values[4], 1.0)  # purpose_vehicle
        self.assertEqual(values[8], 0.0)
        cols[3] = "A45"
        values = train.row_to_features(cols)
        self.assertEqual(values[7], 1.0)  # purpose_home

    def test_employment_and_credit_history_mapping(self):
        self.assertEqual(train.EMPLOYMENT["A71"], 0.0)
        self.assertEqual(train.EMPLOYMENT["A75"], 4.0)
        self.assertEqual(train.CREDIT_HISTORY["A34"], 0.0)
        self.assertEqual(train.CREDIT_HISTORY["A31"], 4.0)


class MathTest(unittest.TestCase):
    def test_sigmoid_stays_in_range(self):
        values = train.sigmoid(train.np.array([-1000.0, -1.0, 0.0, 1.0, 1000.0]))
        self.assertAlmostEqual(float(values[2]), 0.5)
        self.assertGreater(float(values[3]), 0.5)
        self.assertLess(float(values[1]), 0.5)
        self.assertGreaterEqual(float(values[0]), 0.0)
        self.assertLessEqual(float(values[4]), 1.0)

    def test_auc_perfect_separation(self):
        y = train.np.array([0.0, 0.0, 1.0, 1.0])
        scores = train.np.array([0.1, 0.2, 0.8, 0.9])
        self.assertEqual(train.auc_score(y, scores), 1.0)

    def test_auc_random_scores(self):
        y = train.np.array([0.0, 1.0, 0.0, 1.0])
        scores = train.np.array([0.5, 0.5, 0.5, 0.5])
        self.assertEqual(train.auc_score(y, scores), 0.5)


class ModelArtifactTest(unittest.TestCase):
    def setUp(self):
        path = ROOT / "models" / "model.json"
        self.assertTrue(path.exists(), "run ml/train.py first")
        self.model = json.loads(path.read_text(encoding="utf-8"))

    def test_artifact_shape(self):
        self.assertEqual(self.model["version"], "german-logreg-v1")
        self.assertEqual(len(self.model["features"]), 9)
        names = {feature["name"] for feature in self.model["features"]}
        self.assertEqual(names, set(train.FEATURES))

    def test_weights_are_finite(self):
        self.assertTrue(math.isfinite(self.model["intercept"]))
        for feature in self.model["features"]:
            self.assertTrue(math.isfinite(feature["weight"]))
            self.assertGreater(feature["std"], 0)

    def test_metrics_are_reasonable(self):
        auc = self.model["metrics"]["auc"]
        self.assertGreaterEqual(auc, 0.6)
        self.assertLessEqual(auc, 1.0)
        self.assertEqual(self.model["metrics"]["n"], 200)


if __name__ == "__main__":
    unittest.main()
