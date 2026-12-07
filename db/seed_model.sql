begin;
update public.lp_model set active = false where version <> 'german-logreg-v1';
insert into public.lp_model (version, trained_at, intercept, metrics, active) values ('german-logreg-v1', '2026-12-07T17:28:36+00:00', -1.009057, '{"auc": 0.6817, "accuracy": 0.655, "precision_bad": 0.5, "recall_bad": 0.2029, "bad_rate": 0.345, "n": 200, "train_auc": 0.7125}'::jsonb, true) on conflict (version) do update set intercept = excluded.intercept, metrics = excluded.metrics, active = true;
delete from public.lp_model_weights where version = 'german-logreg-v1';
insert into public.lp_model_weights (version, feature, weight, mean, std) values
  ('german-logreg-v1', 'duration_months', 0.518402, 20.665, 11.920267),
  ('german-logreg-v1', 'age', -0.113633, 35.97125, 11.66878),
  ('german-logreg-v1', 'employment_ordinal', -0.233113, 2.41375, 1.209364),
  ('german-logreg-v1', 'credit_history_ordinal', 0.409779, 1.9775, 1.470372),
  ('german-logreg-v1', 'purpose_vehicle', 0.052053, 0.33875, 0.473285),
  ('german-logreg-v1', 'purpose_education', 0.049102, 0.05625, 0.230404),
  ('german-logreg-v1', 'purpose_business', -0.061029, 0.09375, 0.291481),
  ('german-logreg-v1', 'purpose_home', 0.11649, 0.02, 0.14),
  ('german-logreg-v1', 'purpose_personal', -0.068948, 0.49125, 0.499923);
commit;
