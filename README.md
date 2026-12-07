# DecisionDesk

**Live demo:** https://irfandroid.github.io/decisiondesk/
**Source:** https://github.com/Irfandroid/decisiondesk

An AI-assisted credit decisioning service: a trained risk model scores an application,
deterministic policy guardrails can override it, ambiguous cases route to a human reviewer,
and every action is written to an append-only audit log.

The app runs on a real Postgres database (Supabase) and a static frontend. There is no mock
data path: every decision goes through the model, the SQL policy engine, and the database.

---

## 1. Problem

Retail lenders lose money in two opposite directions:

1. **Manual underwriting does not scale.** Every application needs a reviewer, so intake
   queues grow and good applicants wait days for an answer.
2. **Fully automated scoring is not auditable.** A model alone cannot explain a rejection,
   cannot enforce hard policy (age, debt service, employment), and leaves no evidence trail
   when a regulator or an auditor asks why a loan was approved.

DecisionDesk is a middle path: automate the clear cases, force the ambiguous ones to a human,
and make the reason for every outcome queryable later.

**Impact metrics this design targets**

| Metric | Baseline (manual queue) | Target with DecisionDesk |
| --- | --- | --- |
| Time to first decision | hours to days | < 1 second for straight-through cases |
| Share of applications needing a human | ~100% | only flagged / mid-risk cases |
| Audit reconstruction | tickets and email threads | one append-only log per application |
| Policy drift | rules live in reviewers' heads | versioned SQL guardrails |

These are design targets, not measured production results. The demo database starts empty
and fills with whatever you submit.

---

## 2. Architecture

```mermaid
flowchart LR
    U[Applicant / ops user] -->|static site| W[GitHub Pages<br/>HTML + JS]
    W -->|RPC over HTTPS<br/>anon key| P[Supabase PostgREST]
    P --> F1[lp_submit_application]
    P --> F2[lp_review_application]
    P --> F3[lp_list_applications]
    P --> F4[lp_dashboard_stats]
    F1 --> M[(lp_model + weights)]
    F1 --> G[Deterministic guardrails]
    F1 --> D[(lp_applications / lp_decisions)]
    F1 --> A[(lp_audit_log)]
    F2 --> D
    F2 --> A
    T[ml/train.py<br/>offline] -->|export_sql.py| M
```

**Request flow**

1. The browser posts the application to `lp_submit_application` (Postgres function).
2. The function validates every field, applies a per-IP rate limit, scores the application
   with the active logistic-regression weights, runs the policy guardrails, and writes the
   application, decision, and audit event in one transaction.
3. Hard guardrail flags reject immediately. No flags and low risk approve automatically.
   Everything else returns `manual_review`.
4. A reviewer approves or rejects with a name, note, and PIN. The function re-checks the PIN,
   refuses to touch an already-decided application, and appends an audit event.

**Why this shape**

| Choice | Trade-off |
| --- | --- |
| Postgres functions instead of a separate API server | one deployable, transactional by default, no cold-start API; harder to unit-test outside Postgres (covered by SQL smoke tests) |
| Static frontend | no build step or server to patch, cheap to host; no server-side session (all auth is in the RPC layer) |
| Logistic regression, not a gradient-boosted model | interpretable coefficients and tiny artifact; lower AUC than a tuned GBM |
| Deterministic guardrails beside the model | policy is explainable and testable; duplicated logic if rules also live in another system |
| Append-only audit table | full traceability; storage grows and needs a retention policy later |

---

## 3. Model

- **Dataset:** UCI Statlog German Credit Data, 1,000 applications (1994), 30% bad payers.
- **Target:** `P(bad payer)`.
- **Features (9):** duration, age, employment ordinal, credit-history ordinal, and five
  purpose flags. Amount and debt service are handled by the guardrails because the source
  dataset's currency scale does not transfer to IDR.
- **Training:** batch gradient descent, standardized features, L2 regularization, fixed seed,
  80/20 holdout.
- **Holdout metrics:** AUC 0.682, accuracy 0.655, bad-class precision 0.50, recall 0.20.
- **Weights and scaler** are exported to `db/seed_model.sql` and loaded into `lp_model_weights`.
  The app reads the active model from the database, so a new model is a data change, not a code deploy.

Full details and limitations: [`ml/model_card.md`](ml/model_card.md).

The model is a portfolio artifact, not a production credit model. See limitations below.

---

## 4. Repository layout

```
ml/                 training script, dataset, exporter, model artifact, unit tests
db/migrations/      schema, guardrails, RPC functions
db/seed_model.sql   generated model weights
db/tests/           SQL smoke tests + live integration test
docs/               static frontend served by GitHub Pages
Dockerfile          nginx image for the static frontend
.github/workflows/  CI: unit tests, SQL smoke test, docker build
```

---

## 5. Run it locally

**Requirements:** Python 3.12+, Postgres 16 (or a Supabase project), Docker (optional).

### 5.1 Train and export the model

```bash
pip install -r requirements.txt
python ml/train.py            # writes ml/models/model.json
python ml/export_sql.py       # writes db/seed_model.sql
python -m unittest discover -s ml/tests -v
```

### 5.2 Apply the database

```bash
psql "$DATABASE_URL" -f db/migrations/0001_init.sql
psql "$DATABASE_URL" -f db/seed_model.sql
psql "$DATABASE_URL" -f db/tests/sql_smoke.sql
```

On Supabase, run the same files in the SQL editor (or through the Management API).
The schema is namespaced with `lp_` so it can share `public` with other apps.

### 5.3 Frontend

```bash
cd docs
python -m http.server 8080
```

Set `CONFIG.supabaseUrl` and `CONFIG.anonKey` in `docs/app.js`. The anon key is public by
design; all writes go through validated RPC functions and row-level security blocks direct
table access.

### 5.4 Environment

Copy `.env.example` to `.env` and fill in the values for the integration test.

---

## 6. API

All endpoints are PostgREST RPC calls:

```
POST {SUPABASE_URL}/rest/v1/rpc/lp_submit_application
POST {SUPABASE_URL}/rest/rpc/lp_review_application
POST {SUPABASE_URL}/rest/v1/rpc/lp_list_applications
POST {SUPABASE_URL}/rest/v1/rpc/lp_dashboard_stats
```

Example:

```bash
curl -s "$SUPABASE_URL/rest/v1/rpc/lp_submit_application" \
  -H "apikey: $SUPABASE_ANON_KEY" \
  -H "Authorization: Bearer $SUPABASE_ANON_KEY" \
  -H "Content-Type: application/json" \
  -d '{"p_amount":15000000,"p_tenor_months":12,"p_monthly_income":8000000,
       "p_existing_debt":1000000,"p_employment_type":"permanent",
       "p_purpose":"vehicle","p_age":28,"p_credit_history_months":36}'
```

Response fields: `application_id`, `outcome`, `risk_probability`, `risk_band`, `dti`,
`loan_to_income`, `policy_flags`, `model_version`, `decided_at`.

---

## 7. Tests and evidence

Unit tests cover the feature mapping, model artifact integrity, AUC floor, and monotonicity
of duration risk:

```
$ python -m unittest discover -s ml/tests -v
test_employment_and_credit_history_mapping ... ok
test_row_maps_to_nine_features ... ok
test_vehicle_and_home_purposes ... ok
test_auc_perfect_separation ... ok
test_auc_random_scores ... ok
test_sigmoid_stays_in_range ... ok
test_artifact_shape ... ok
test_metrics_are_reasonable ... ok
test_weights_are_finite ... ok
----------------------------------------------------------------------
Ran 9 tests in 0.004s
OK
```

SQL smoke test (plain Postgres) exercises submission, auto approval, review with PIN, and
duplicate-review protection. Live integration test (`db/tests/integration_test.py`) submits
three real applications to the deployed database and asserts the routing:

```
$ python db/tests/integration_test.py
prime applicant       -> manual_review (p=0.2253, dti=0.06944)
over-leveraged        -> auto_rejected (dti=2.6)
thin file             -> manual_review (flags=['thin_file'])
manual review         -> approved by integration-test
queue listing         -> 9 applications, all submitted rows present
dashboard stats       -> total=9 manual_review=3
integration test passed
```

Add `-v` to see the exact responses. The integration test skips itself when
`SUPABASE_URL`/`SUPABASE_ANON_KEY` are not set, so CI does not need production secrets.

CI (`.github/workflows/ci.yml`) runs unit tests, applies the schema to a Postgres service,
runs the SQL smoke test, and builds the Docker image.

---

## 8. Security and data handling

- **RLS on every table.** Direct reads and writes are denied; only the RPC functions run as
  `security definer` with a pinned `search_path`.
- **Input validation** in SQL: ranges, enums, required fields; errors are explicit codes.
- **Rate limiting** per IP hash (20 submissions/minute, 8 review attempts/minute), stored in
  Postgres. The IP is salted and hashed; the raw address is never stored.
- **Reviewer PIN** is stored as a bcrypt hash and checked server-side. The demo PIN is
  `246810`; a production deployment must replace it and add per-reviewer accounts.
- **No PII** is collected by this demo: no name, email, or ID number. Only numeric
  application fields and an application UUID.
- **Audit log** is append-only by convention (no update/delete grants to the API role).

---

## 9. Deployment

- Database and RPC: Supabase project (Postgres 17, `pgcrypto` in the `extensions` schema).
- Frontend: GitHub Pages from the `docs/` folder on `main`.
- The live URL above is verified by CI and by the integration test.

To redeploy the frontend, push to `main`; Pages serves the new `docs/` content. To deploy the
schema, run the two SQL files against the target database.

---

## 10. Known limitations

1. **Model quality is modest.** 1,000 rows from 1994 and a linear model; AUC 0.68 is fine for
   a demo, not for real money. A production system needs recent, local data and calibration.
2. **Currency and policy are Indonesian, model is German.** Features are scale-free for that
   reason, but the mapping is an approximation. Documented in the model card.
3. **Single shared reviewer PIN.** Fine for a public demo, not for an audit-grade deployment.
4. **No document verification or KYC.** The real workflow needs ID and income documents.
5. **Rate limiting is Postgres-based**, not edge-based; a determined attacker with many IPs
   can still create load.
6. **No retention or archival policy** for the audit log yet.
7. **The frontend has no authentication.** It is a demo console; the RPC layer is the boundary.

**Roadmap:** calibrated model trained on local data, per-reviewer SSO, document extraction
agent with human confirmation, drift monitoring (PSI on score distribution), and a review SLA
dashboard. The audit table already stores what those features need.

---

## 11. Author

Muhamad Irfan Afriyansyah - AI/ML engineer. Built as a portfolio project for AI engineer roles
focused on applied ML, decision systems, and responsible automation.
