-- Runs against a plain Postgres 16 with the schema and model already applied.
-- Exits non-zero on the first failed assertion.
do $$
declare
  r jsonb;
  v_id uuid;
begin
  r := public.lp_submit_application(15000000, 12, 8000000, 1000000, 'permanent', 'vehicle', 28, 36);
  if r ->> 'application_id' is null then
    raise exception 'submit returned no application id: %', r;
  end if;
  if r ->> 'outcome' not in ('auto_approved', 'manual_review') then
    raise exception 'prime applicant got %', r ->> 'outcome';
  end if;

  r := public.lp_submit_application(120000000, 12, 5000000, 3000000, 'permanent', 'personal', 35, 48);
  if r ->> 'outcome' <> 'auto_rejected' then
    raise exception 'over-leveraged applicant got %', r ->> 'outcome';
  end if;

  r := public.lp_submit_application(5000000, 6, 8000000, 0, 'contract', 'education', 24, 2);
  if r ->> 'outcome' <> 'manual_review' then
    raise exception 'thin file got %', r ->> 'outcome';
  end if;
  v_id := (r ->> 'application_id')::uuid;

  r := public.lp_review_application(v_id, 'approve', 'ci-smoke', 'checked income', '246810');
  if r ->> 'outcome' <> 'approved' then
    raise exception 'manual review failed: %', r;
  end if;

  if (select count(*) from public.lp_decisions) <> 3 then
    raise exception 'expected 3 decisions, found %', (select count(*) from public.lp_decisions);
  end if;

  if (select count(*) from public.lp_audit_log) <> 4 then
    raise exception 'expected 4 audit events, found %', (select count(*) from public.lp_audit_log);
  end if;
end $$;

select 'sql smoke passed' as result;
