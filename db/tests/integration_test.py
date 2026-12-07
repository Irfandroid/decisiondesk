"""Live integration test against the deployed Supabase RPC API.

Skips when SUPABASE_URL / SUPABASE_ANON_KEY are not set.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

if not os.environ.get("SUPABASE_URL"):
    env_path = os.path.join(ROOT, ".env.local")
    if os.path.exists(env_path):
        for line in open(env_path, encoding="utf-8"):
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                os.environ.setdefault(key, value)

URL = os.environ.get("SUPABASE_URL", "").rstrip("/")
KEY = os.environ.get("SUPABASE_ANON_KEY", "")
PIN = os.environ.get("REVIEWER_PIN", "246810")

if not URL or not KEY:
    print("SKIP: set SUPABASE_URL and SUPABASE_ANON_KEY to run the live integration test")
    sys.exit(0)


def rpc(name: str, body: dict) -> dict:
    request = urllib.request.Request(
        f"{URL}/rest/v1/rpc/{name}",
        data=json.dumps(body).encode(),
        headers={
            "apikey": KEY,
            "Authorization": f"Bearer {KEY}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode())
    except urllib.error.HTTPError as error:
        raise SystemExit(f"{name} failed: {error.code} {error.read().decode()}")


def submit(**overrides) -> dict:
    payload = {
        "p_amount": 10000000,
        "p_tenor_months": 12,
        "p_monthly_income": 12000000,
        "p_existing_debt": 0,
        "p_employment_type": "permanent",
        "p_purpose": "personal",
        "p_age": 35,
        "p_credit_history_months": 60,
    }
    payload.update(overrides)
    return rpc("lp_submit_application", payload)


def main() -> None:
    prime = submit()
    assert prime["outcome"] in {"auto_approved", "manual_review"}, prime
    assert prime["application_id"], prime
    print(f"prime applicant       -> {prime['outcome']} (p={prime['risk_probability']}, dti={prime['dti']})")

    over = submit(p_amount=120000000, p_monthly_income=5000000, p_existing_debt=3000000)
    assert over["outcome"] == "auto_rejected", over
    assert any(flag["code"] == "dti_above_60" for flag in over["policy_flags"]), over
    print(f"over-leveraged        -> {over['outcome']} (dti={over['dti']})")

    thin = submit(p_amount=5000000, p_tenor_months=6, p_monthly_income=8000000,
                  p_employment_type="contract", p_age=24, p_credit_history_months=2)
    assert thin["outcome"] == "manual_review", thin
    assert any(flag["code"] == "thin_file" for flag in thin["policy_flags"]), thin
    print(f"thin file             -> {thin['outcome']} (flags={[f['code'] for f in thin['policy_flags']]})")

    reviewed = rpc("lp_review_application", {
        "p_id": thin["application_id"],
        "p_action": "approve",
        "p_reviewer": "integration-test",
        "p_note": "verified income document",
        "p_pin": PIN,
    })
    assert reviewed["outcome"] == "approved", reviewed
    print(f"manual review         -> {reviewed['outcome']} by {reviewed['reviewer']}")

    listed = rpc("lp_list_applications", {"p_limit": 50})
    ids = {row["id"] for row in listed}
    for application in (prime, over, thin):
        assert application["application_id"] in ids, f"{application['application_id']} missing from list"
    print(f"queue listing         -> {len(listed)} applications, all submitted rows present")

    stats = rpc("lp_dashboard_stats", {})
    assert stats["total"] >= 3, stats
    print(f"dashboard stats       -> total={stats['total']} manual_review={stats['manual_review']}")

    print("integration test passed")


if __name__ == "__main__":
    main()
