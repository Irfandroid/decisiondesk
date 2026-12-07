/* DecisionDesk frontend: calls Supabase RPC functions only (no direct table reads). */
const CONFIG = {
  supabaseUrl: "https://mpsqvayzrxwrgmllhxik.supabase.co",
  anonKey: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im1wc3F2YXl6cnh3cmdtbGxoeGlrIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODIzMDg3MDcsImV4cCI6MjA5Nzg4NDcwN30.PCdf3Hx4dm7tGhY6PqfSRFPiY35tyxQTIfnXpzf50GY",
};

const $ = (id) => document.getElementById(id);

const money = new Intl.NumberFormat("id-ID", {
  style: "currency",
  currency: "IDR",
  maximumFractionDigits: 0,
});

const OUTCOME_LABEL = {
  auto_approved: "Auto approved",
  approved: "Approved",
  manual_review: "Manual review",
  auto_rejected: "Auto rejected",
  rejected: "Rejected",
};

const OUTCOME_CLASS = {
  auto_approved: "good",
  approved: "good",
  manual_review: "warn",
  auto_rejected: "bad",
  rejected: "bad",
};

async function rpc(name, body) {
  const res = await fetch(`${CONFIG.supabaseUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: CONFIG.anonKey,
      Authorization: `Bearer ${CONFIG.anonKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  const data = text ? JSON.parse(text) : null;
  if (!res.ok) {
    const message = data && (data.message || data.hint || data.details) ? data.message || data.hint : `request failed (${res.status})`;
    throw new Error(message);
  }
  return data;
}

function toast(message) {
  const el = $("toast");
  el.textContent = message;
  el.classList.add("show");
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => el.classList.remove("show"), 2600);
}

function renderFlags(flags) {
  const host = $("flags");
  host.replaceChildren();
  if (!flags || flags.length === 0) {
    const note = document.createElement("p");
    note.className = "hint";
    note.textContent = "No guardrail flags raised.";
    host.appendChild(note);
    return;
  }
  for (const flag of flags) {
    const row = document.createElement("div");
    row.className = `flag ${flag.severity}`;
    const dot = document.createElement("span");
    dot.className = "flag-dot";
    const body = document.createElement("div");
    const text = document.createElement("span");
    text.textContent = flag.message;
    const code = document.createElement("code");
    code.textContent = flag.code;
    body.append(text, code);
    row.append(dot, body);
    host.appendChild(row);
  }
}

function renderResult(result) {
  $("result-empty").hidden = true;
  const body = $("result-body");
  body.hidden = false;

  const pill = $("outcome-pill");
  pill.textContent = OUTCOME_LABEL[result.outcome] || result.outcome;
  pill.className = `outcome-pill ${OUTCOME_CLASS[result.outcome] || ""}`;

  $("risk-band").textContent = `${result.risk_band} risk`;
  const risk = Number(result.risk_probability);
  $("risk-value").textContent = `${(risk * 100).toFixed(1)}%`;
  $("meter-fill").style.width = `${Math.min(100, Math.max(2, risk * 100))}%`;
  $("fact-dti").textContent = `${(Number(result.dti) * 100).toFixed(1)}%`;
  $("fact-lti").textContent = `${Number(result.loan_to_income).toFixed(2)}x`;
  $("fact-model").textContent = result.model_version;
  $("result-model").textContent = result.model_version;
  $("app-id").textContent = result.application_id;
  renderFlags(result.policy_flags || []);
}

async function submitApplication(event) {
  event.preventDefault();
  const btn = $("submit-btn");
  const amount = Number($("amount").value);
  const tenor = Number($("tenor").value);
  const income = Number($("income").value);
  const debt = Number($("debt").value || 0);
  const age = Number($("age").value);
  const credit = Number($("credit").value);

  if (!amount || !income || !age || Number.isNaN(credit)) {
    toast("Fill amount, income, age, and credit history first.");
    return;
  }

  btn.disabled = true;
  btn.querySelector("span").textContent = "Scoring...";
  try {
    const result = await rpc("lp_submit_application", {
      p_amount: amount,
      p_tenor_months: tenor,
      p_monthly_income: income,
      p_existing_debt: debt,
      p_employment_type: $("employment").value,
      p_purpose: $("purpose").value,
      p_age: age,
      p_credit_history_months: credit,
    });
    renderResult(result);
    toast(`Decision: ${OUTCOME_LABEL[result.outcome] || result.outcome}`);
    await Promise.all([loadStats(), loadApplications()]);
  } catch (error) {
    toast(error.message.includes("rate_limited") ? "Too many submissions. Wait a minute." : `Could not score: ${error.message}`);
  } finally {
    btn.disabled = false;
    btn.querySelector("span").textContent = "Run decision";
  }
}

function outcomePill(outcome) {
  const span = document.createElement("span");
  span.className = `pill ${OUTCOME_CLASS[outcome] || ""}`;
  span.textContent = OUTCOME_LABEL[outcome] || outcome;
  return span;
}

async function loadApplications() {
  const tbody = $("apps-body");
  tbody.replaceChildren();
  try {
    const rows = await rpc("lp_list_applications", { p_limit: 25 });
    if (!rows.length) {
      const tr = document.createElement("tr");
      const td = document.createElement("td");
      td.colSpan = 8;
      td.className = "table-empty";
      td.textContent = "No applications yet.";
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }
    for (const row of rows) {
      const tr = document.createElement("tr");
      const id = document.createElement("td");
      const code = document.createElement("code");
      code.textContent = row.id.slice(0, 8);
      id.appendChild(code);

      const amount = document.createElement("td");
      amount.textContent = money.format(row.amount);
      const tenor = document.createElement("td");
      tenor.textContent = `${row.tenor_months} mo`;
      const outcome = document.createElement("td");
      outcome.appendChild(outcomePill(row.outcome));
      const risk = document.createElement("td");
      risk.textContent = `${(Number(row.risk_probability) * 100).toFixed(1)}%`;
      const dti = document.createElement("td");
      dti.textContent = `${(Number(row.dti) * 100).toFixed(1)}%`;
      const created = document.createElement("td");
      created.className = "mono";
      created.textContent = new Date(row.created_at).toLocaleString("id-ID", { dateStyle: "short", timeStyle: "short" });
      const action = document.createElement("td");
      if (row.outcome === "manual_review") {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "secondary";
        btn.textContent = "Review";
        btn.addEventListener("click", () => openReview(row.id));
        action.appendChild(btn);
      } else if (row.reviewer) {
        action.className = "mono";
        action.textContent = row.reviewer;
      }
      tr.append(id, amount, tenor, outcome, risk, dti, created, action);
      tbody.appendChild(tr);
    }
  } catch (error) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.colSpan = 8;
    td.className = "table-empty";
    td.textContent = "Could not load the queue.";
    tr.appendChild(td);
    tbody.appendChild(tr);
  }
}

async function loadStats() {
  try {
    const stats = await rpc("lp_dashboard_stats", {});
    $("stat-total").textContent = stats.total ?? 0;
    const decided = (stats.auto_approved || 0) + (stats.approved || 0) + (stats.auto_rejected || 0) + (stats.rejected || 0);
    const straight = (stats.auto_approved || 0) + (stats.auto_rejected || 0);
    $("stat-auto").textContent = decided ? `${Math.round((straight / decided) * 100)}%` : "-";
    $("stat-review").textContent = stats.manual_review ?? 0;
    $("stat-risk").textContent = stats.avg_risk == null ? "-" : `${(Number(stats.avg_risk) * 100).toFixed(1)}%`;
  } catch (error) {
    /* stats are decorative; the queue surfaces real errors */
  }
}

let reviewTarget = null;

function openReview(id) {
  reviewTarget = id;
  $("dialog-app-id").textContent = id;
  $("reviewer").value = "";
  $("review-note").value = "";
  $("review-pin").value = "";
  $("dialog-error").textContent = "";
  $("review-dialog").showModal();
}

async function decide(action) {
  if (!reviewTarget) return;
  const reviewer = $("reviewer").value.trim();
  const pin = $("review-pin").value.trim();
  if (reviewer.length < 3) {
    $("dialog-error").textContent = "Reviewer name needs at least 3 characters.";
    return;
  }
  const buttons = [$("approve-btn"), $("reject-btn")];
  buttons.forEach((b) => (b.disabled = true));
  try {
    await rpc("lp_review_application", {
      p_id: reviewTarget,
      p_action: action,
      p_reviewer: reviewer,
      p_note: $("review-note").value.trim(),
      p_pin: pin,
    });
    $("review-dialog").close();
    toast(`Application ${action === "approve" ? "approved" : "rejected"}.`);
    await Promise.all([loadStats(), loadApplications()]);
  } catch (error) {
    const message = error.message.includes("invalid_pin")
      ? "Wrong reviewer PIN."
      : error.message.includes("rate_limited")
        ? "Too many attempts. Wait a minute."
        : error.message;
    $("dialog-error").textContent = message;
  } finally {
    buttons.forEach((b) => (b.disabled = false));
  }
}

function init() {
  $("loan-form").addEventListener("submit", submitApplication);
  $("refresh-btn").addEventListener("click", () => Promise.all([loadStats(), loadApplications()]));
  $("approve-btn").addEventListener("click", () => decide("approve"));
  $("reject-btn").addEventListener("click", () => decide("reject"));
  $("cancel-review").addEventListener("click", () => $("review-dialog").close());
  $("model-badge").textContent = "model: german-logreg-v1";
  loadStats();
  loadApplications();
}

document.addEventListener("DOMContentLoaded", init);
