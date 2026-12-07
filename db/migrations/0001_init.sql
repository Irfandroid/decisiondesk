-- DecisionDesk schema, guardrails, and RPC API.
-- Applied to the Supabase project; every object is prefixed with lp_ so it
-- can share the public schema with other apps safely.

create extension if not exists pgcrypto;

create table if not exists public.lp_model (
  version text primary key,
  trained_at timestamptz not null default now(),
  intercept double precision not null,
  metrics jsonb not null default '{}'::jsonb,
  active boolean not null default false
);

create unique index if not exists lp_model_single_active
  on public.lp_model (active) where active;

create table if not exists public.lp_model_weights (
  version text not null references public.lp_model (version) on delete cascade,
  feature text not null,
  weight double precision not null,
  mean double precision not null default 0,
  std double precision not null default 1,
  primary key (version, feature)
);

create table if not exists public.lp_applications (
  id uuid primary key default gen_random_uuid(),
  amount numeric(14, 2) not null check (amount > 0 and amount <= 500000000),
  tenor_months integer not null check (tenor_months between 3 and 60),
  monthly_income numeric(14, 2) not null check (monthly_income between 500000 and 1000000000),
  existing_debt numeric(14, 2) not null default 0 check (existing_debt >= 0),
  employment_type text not null check (employment_type in ('permanent', 'contract', 'self_employed', 'unemployed')),
  purpose text not null check (purpose in ('personal', 'education', 'medical', 'business', 'home', 'vehicle')),
  age integer not null check (age between 18 and 80),
  credit_history_months integer not null default 0 check (credit_history_months between 0 and 600),
  model_version text not null,
  created_at timestamptz not null default now()
);

create index if not exists lp_applications_created_idx
  on public.lp_applications (created_at desc);

create table if not exists public.lp_decisions (
  application_id uuid primary key references public.lp_applications (id) on delete cascade,
  risk_probability numeric(7, 6) not null check (risk_probability >= 0 and risk_probability <= 1),
  risk_band text not null check (risk_band in ('low', 'medium', 'high')),
  dti numeric(8, 5) not null,
  policy_flags jsonb not null default '[]'::jsonb,
  outcome text not null check (outcome in ('auto_approved', 'manual_review', 'auto_rejected', 'approved', 'rejected')),
  decided_at timestamptz not null default now(),
  reviewer text,
  review_note text,
  reviewed_at timestamptz
);

create table if not exists public.lp_audit_log (
  id bigserial primary key,
  application_id uuid not null,
  event text not null,
  actor text not null,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists lp_audit_application_idx
  on public.lp_audit_log (application_id, created_at);

create table if not exists public.lp_rate_limits (
  bucket text not null,
  window_start timestamptz not null,
  hits integer not null default 0,
  primary key (bucket, window_start)
);

create table if not exists public.lp_settings (
  key text primary key,
  value text not null
);

alter table public.lp_model enable row level security;
alter table public.lp_model_weights enable row level security;
alter table public.lp_applications enable row level security;
alter table public.lp_decisions enable row level security;
alter table public.lp_audit_log enable row level security;
alter table public.lp_rate_limits enable row level security;
alter table public.lp_settings enable row level security;

insert into public.lp_settings (key, value)
values
  ('ip_salt', encode(gen_random_bytes(16), 'hex')),
  ('reviewer_pin_hash', crypt('246810', gen_salt('bf')))
on conflict (key) do nothing;

create or replace function public.lp_take_rate_limit(p_bucket text, p_limit integer)
returns void
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_window timestamptz := date_trunc('minute', now());
  v_hits integer;
begin
  insert into public.lp_rate_limits (bucket, window_start, hits)
  values (p_bucket, v_window, 1)
  on conflict (bucket, window_start)
  do update set hits = public.lp_rate_limits.hits + 1
  returning hits into v_hits;

  if v_hits > p_limit then
    raise exception 'rate_limited' using errcode = 'P0001';
  end if;

  delete from public.lp_rate_limits where window_start < now() - interval '1 hour';
end;
$$;

create or replace function public.lp_submit_application(
  p_amount numeric,
  p_tenor_months integer,
  p_monthly_income numeric,
  p_existing_debt numeric,
  p_employment_type text,
  p_purpose text,
  p_age integer,
  p_credit_history_months integer
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_headers jsonb;
  v_ip text;
  v_salt text;
  v_bucket text;
  v_model public.lp_model%rowtype;
  v_features jsonb;
  v_z double precision;
  v_p double precision;
  v_installment numeric;
  v_dti numeric;
  v_lti numeric;
  v_flags jsonb := '[]'::jsonb;
  v_block boolean := false;
  v_review boolean := false;
  v_outcome text;
  v_band text;
  v_id uuid;
begin
  if p_amount is null or p_tenor_months is null or p_monthly_income is null
     or p_employment_type is null or p_purpose is null or p_age is null then
    raise exception 'missing_required_field' using errcode = 'P0001';
  end if;

  if p_amount <= 0 or p_amount > 500000000 then
    raise exception 'amount_out_of_range' using errcode = 'P0001';
  end if;
  if p_tenor_months < 3 or p_tenor_months > 60 then
    raise exception 'tenor_out_of_range' using errcode = 'P0001';
  end if;
  if p_monthly_income < 500000 or p_monthly_income > 1000000000 then
    raise exception 'income_out_of_range' using errcode = 'P0001';
  end if;
  if coalesce(p_existing_debt, 0) < 0 then
    raise exception 'debt_out_of_range' using errcode = 'P0001';
  end if;
  if p_age < 18 or p_age > 80 then
    raise exception 'age_out_of_range' using errcode = 'P0001';
  end if;
  if coalesce(p_credit_history_months, 0) < 0 or coalesce(p_credit_history_months, 0) > 600 then
    raise exception 'credit_history_out_of_range' using errcode = 'P0001';
  end if;
  if p_employment_type not in ('permanent', 'contract', 'self_employed', 'unemployed') then
    raise exception 'invalid_employment_type' using errcode = 'P0001';
  end if;
  if p_purpose not in ('personal', 'education', 'medical', 'business', 'home', 'vehicle') then
    raise exception 'invalid_purpose' using errcode = 'P0001';
  end if;

  v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_ip := split_part(coalesce(v_headers ->> 'x-forwarded-for', 'unknown'), ',', 1);
  select value into v_salt from public.lp_settings where key = 'ip_salt';
  v_bucket := 'submit:' || encode(digest(v_ip || coalesce(v_salt, ''), 'sha256'), 'hex');
  perform public.lp_take_rate_limit(v_bucket, 20);

  select * into v_model from public.lp_model where active limit 1;
  if not found then
    raise exception 'no_active_model' using errcode = 'P0001';
  end if;

  v_installment := round(p_amount / p_tenor_months, 2);
  v_dti := round((coalesce(p_existing_debt, 0) + v_installment) / p_monthly_income, 5);
  v_lti := round(p_amount / (p_monthly_income * 12), 4);

  v_features := jsonb_build_object(
    'duration_months', p_tenor_months,
    'age', p_age,
    'employment_ordinal', case p_employment_type
      when 'permanent' then 4 when 'self_employed' then 3
      when 'contract' then 2 else 0 end,
    'credit_history_ordinal', case
      when coalesce(p_credit_history_months, 0) >= 60 then 4
      when coalesce(p_credit_history_months, 0) >= 24 then 3
      when coalesce(p_credit_history_months, 0) >= 12 then 2
      when coalesce(p_credit_history_months, 0) > 0 then 1
      else 0 end,
    'purpose_vehicle', case when p_purpose = 'vehicle' then 1 else 0 end,
    'purpose_education', case when p_purpose = 'education' then 1 else 0 end,
    'purpose_business', case when p_purpose = 'business' then 1 else 0 end,
    'purpose_home', case when p_purpose = 'home' then 1 else 0 end,
    'purpose_personal', case when p_purpose = 'personal' then 1 else 0 end
  );

  select v_model.intercept + coalesce(sum(
           w.weight * (((v_features ->> w.feature)::double precision - w.mean) / w.std)
         ), 0)
  into v_z
  from public.lp_model_weights w
  where w.version = v_model.version;

  v_p := 1 / (1 + exp(-least(greatest(v_z, -30), 30)));

  if v_dti > 0.60 then
    v_block := true;
    v_flags := v_flags || jsonb_build_object('code', 'dti_above_60', 'severity', 'block',
      'message', 'Debt service ratio above 60% of monthly income');
  end if;
  if v_lti > 4.0 then
    v_block := true;
    v_flags := v_flags || jsonb_build_object('code', 'loan_to_income_above_4x', 'severity', 'block',
      'message', 'Requested amount above 4x annual income');
  end if;
  if p_employment_type = 'unemployed' then
    v_block := true;
    v_flags := v_flags || jsonb_build_object('code', 'unemployed', 'severity', 'block',
      'message', 'No active employment income');
  end if;
  if p_age < 21 then
    v_block := true;
    v_flags := v_flags || jsonb_build_object('code', 'underage', 'severity', 'block',
      'message', 'Applicant below minimum age policy');
  end if;
  if v_p >= 0.60 then
    v_block := true;
    v_flags := v_flags || jsonb_build_object('code', 'model_high_risk', 'severity', 'block',
      'message', 'Model probability of default at or above 60%');
  end if;

  if v_dti > 0.40 then
    v_review := true;
    v_flags := v_flags || jsonb_build_object('code', 'dti_above_40', 'severity', 'review',
      'message', 'Debt service ratio above 40% needs a human check');
  end if;
  if v_lti > 2.5 then
    v_review := true;
    v_flags := v_flags || jsonb_build_object('code', 'loan_to_income_above_2_5x', 'severity', 'review',
      'message', 'Requested amount above 2.5x annual income');
  end if;
  if coalesce(p_credit_history_months, 0) < 12 then
    v_review := true;
    v_flags := v_flags || jsonb_build_object('code', 'thin_file', 'severity', 'review',
      'message', 'Less than 12 months of credit history');
  end if;
  if v_p >= 0.30 then
    v_review := true;
    v_flags := v_flags || jsonb_build_object('code', 'model_medium_risk', 'severity', 'review',
      'message', 'Model probability of default at or above 30%');
  end if;
  if p_amount > 50000000 then
    v_review := true;
    v_flags := v_flags || jsonb_build_object('code', 'large_ticket', 'severity', 'review',
      'message', 'Ticket above IDR 50,000,000 requires a human check');
  end if;

  if v_block then
    v_outcome := 'auto_rejected';
  elsif v_review or v_p >= 0.20 then
    v_outcome := 'manual_review';
  else
    v_outcome := 'auto_approved';
  end if;

  v_band := case when v_p < 0.20 then 'low' when v_p < 0.45 then 'medium' else 'high' end;

  insert into public.lp_applications (
    amount, tenor_months, monthly_income, existing_debt, employment_type,
    purpose, age, credit_history_months, model_version
  ) values (
    p_amount, p_tenor_months, p_monthly_income, coalesce(p_existing_debt, 0),
    p_employment_type, p_purpose, p_age, coalesce(p_credit_history_months, 0),
    v_model.version
  ) returning id into v_id;

  insert into public.lp_decisions (
    application_id, risk_probability, risk_band, dti, policy_flags, outcome
  ) values (
    v_id, round(v_p::numeric, 6), v_band, v_dti, v_flags, v_outcome
  );

  insert into public.lp_audit_log (application_id, event, actor, detail)
  values (v_id, 'application_submitted', 'system', jsonb_build_object(
    'outcome', v_outcome,
    'risk_probability', round(v_p::numeric, 4),
    'dti', v_dti,
    'loan_to_income', v_lti,
    'model_version', v_model.version,
    'flags', v_flags
  ));

  return jsonb_build_object(
    'application_id', v_id,
    'outcome', v_outcome,
    'risk_probability', round(v_p::numeric, 4),
    'risk_band', v_band,
    'dti', v_dti,
    'loan_to_income', v_lti,
    'policy_flags', v_flags,
    'model_version', v_model.version,
    'decided_at', now()
  );
end;
$$;

create or replace function public.lp_list_applications(p_limit integer default 20)
returns table (
  id uuid,
  amount numeric,
  tenor_months integer,
  purpose text,
  outcome text,
  risk_probability numeric,
  risk_band text,
  dti numeric,
  created_at timestamptz,
  reviewer text
)
language sql
security definer
set search_path = public, extensions, pg_temp
as $$
  select a.id, a.amount, a.tenor_months, a.purpose, d.outcome,
         d.risk_probability, d.risk_band, d.dti, a.created_at, d.reviewer
  from public.lp_applications a
  join public.lp_decisions d on d.application_id = a.id
  order by a.created_at desc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$$;

create or replace function public.lp_get_application(p_id uuid)
returns jsonb
language sql
security definer
set search_path = public, extensions, pg_temp
as $$
  select jsonb_build_object(
    'application_id', a.id,
    'amount', a.amount,
    'tenor_months', a.tenor_months,
    'purpose', a.purpose,
    'employment_type', a.employment_type,
    'risk_probability', d.risk_probability,
    'risk_band', d.risk_band,
    'dti', d.dti,
    'outcome', d.outcome,
    'policy_flags', d.policy_flags,
    'model_version', a.model_version,
    'created_at', a.created_at,
    'reviewer', d.reviewer,
    'review_note', d.review_note,
    'reviewed_at', d.reviewed_at
  )
  from public.lp_applications a
  join public.lp_decisions d on d.application_id = a.id
  where a.id = p_id;
$$;

create or replace function public.lp_review_application(
  p_id uuid,
  p_action text,
  p_reviewer text,
  p_note text,
  p_pin text
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_headers jsonb;
  v_ip text;
  v_salt text;
  v_bucket text;
  v_hash text;
  v_outcome text;
  v_new_outcome text;
begin
  if p_action not in ('approve', 'reject') then
    raise exception 'invalid_action' using errcode = 'P0001';
  end if;
  if p_reviewer is null or length(trim(p_reviewer)) < 3 then
    raise exception 'reviewer_required' using errcode = 'P0001';
  end if;

  v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_ip := split_part(coalesce(v_headers ->> 'x-forwarded-for', 'unknown'), ',', 1);
  select value into v_salt from public.lp_settings where key = 'ip_salt';
  v_bucket := 'review:' || encode(digest(v_ip || coalesce(v_salt, ''), 'sha256'), 'hex');
  perform public.lp_take_rate_limit(v_bucket, 8);

  select value into v_hash from public.lp_settings where key = 'reviewer_pin_hash';
  if v_hash is null or crypt(coalesce(p_pin, ''), v_hash) <> v_hash then
    raise exception 'invalid_pin' using errcode = 'P0001';
  end if;

  select outcome into v_outcome
  from public.lp_decisions
  where application_id = p_id
  for update;

  if v_outcome is null then
    raise exception 'application_not_found' using errcode = 'P0001';
  end if;
  if v_outcome <> 'manual_review' then
    raise exception 'application_already_decided' using errcode = 'P0001';
  end if;

  v_new_outcome := case p_action when 'approve' then 'approved' else 'rejected' end;

  update public.lp_decisions
  set outcome = v_new_outcome,
      reviewer = trim(p_reviewer),
      review_note = nullif(trim(coalesce(p_note, '')), ''),
      reviewed_at = now()
  where application_id = p_id;

  insert into public.lp_audit_log (application_id, event, actor, detail)
  values (p_id, 'manual_review_' || p_action, trim(p_reviewer), jsonb_build_object(
    'previous_outcome', v_outcome,
    'new_outcome', v_new_outcome,
    'note', nullif(trim(coalesce(p_note, '')), '')
  ));

  return jsonb_build_object(
    'application_id', p_id,
    'outcome', v_new_outcome,
    'reviewer', trim(p_reviewer),
    'reviewed_at', now()
  );
end;
$$;

create or replace function public.lp_dashboard_stats()
returns jsonb
language sql
security definer
set search_path = public, extensions, pg_temp
as $$
  select jsonb_build_object(
    'total', count(*),
    'auto_approved', count(*) filter (where outcome = 'auto_approved'),
    'manual_review', count(*) filter (where outcome = 'manual_review'),
    'auto_rejected', count(*) filter (where outcome = 'auto_rejected'),
    'approved', count(*) filter (where outcome = 'approved'),
    'rejected', count(*) filter (where outcome = 'rejected'),
    'avg_risk', round(avg(risk_probability)::numeric, 4)
  )
  from public.lp_decisions;
$$;

revoke all on function public.lp_submit_application(numeric, integer, numeric, numeric, text, text, integer, integer) from public;
revoke all on function public.lp_list_applications(integer) from public;
revoke all on function public.lp_get_application(uuid) from public;
revoke all on function public.lp_review_application(uuid, text, text, text, text) from public;
revoke all on function public.lp_dashboard_stats() from public;

grant execute on function public.lp_submit_application(numeric, integer, numeric, numeric, text, text, integer, integer) to anon, authenticated;
grant execute on function public.lp_list_applications(integer) to anon, authenticated;
grant execute on function public.lp_get_application(uuid) to anon, authenticated;
grant execute on function public.lp_review_application(uuid, text, text, text, text) to anon, authenticated;
grant execute on function public.lp_dashboard_stats() to anon, authenticated;
