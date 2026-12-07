"""Render ml/models/model.json into db/seed_model.sql."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
model = json.loads((ROOT / "ml" / "models" / "model.json").read_text(encoding="utf-8"))
version = model["version"]
metrics = json.dumps(model["metrics"]).replace("'", "''")

lines = [
    "begin;",
    "update public.lp_model set active = false where version <> '%s';" % version,
    "insert into public.lp_model (version, trained_at, intercept, metrics, active) values "
    "('%s', '%s', %s, '%s'::jsonb, true) "
    "on conflict (version) do update set intercept = excluded.intercept, "
    "metrics = excluded.metrics, active = true;" % (
        version, model["trained_at"], model["intercept"], metrics,
    ),
    "delete from public.lp_model_weights where version = '%s';" % version,
]
values = []
for feature in model["features"]:
    values.append("('%s', '%s', %s, %s, %s)" % (
        version, feature["name"], feature["weight"], feature["mean"], feature["std"],
    ))
lines.append(
    "insert into public.lp_model_weights (version, feature, weight, mean, std) values\n  "
    + ",\n  ".join(values) + ";"
)
lines.append("commit;")

out = ROOT / "db" / "seed_model.sql"
out.write_text("\n".join(lines) + "\n", encoding="utf-8")
print("wrote", out, "version", version)
