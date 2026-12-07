# CRM audit 12-07 (middleman): these files are the LIVE state
Applied to the live DB on 2026-12-07. They REPLACE older definitions in this folder:
- crm_audit_policies_initplan_1207.sql: 113 RLS policies rewritten to call is_admin() once per query ((select ...) initplan). Same rules, 5-20x faster.
- crm_audit_applied_grants_1207.sql / crm_audit_applied_view_grants_1207.sql: 72 unused write grants removed.
- crm_audit_v_perf_client_list_1207.sql: Ben Kump MRR ($900 per 2 months = $450/mo).
Do NOT re-apply an older policy/grant/view file after these: it undoes the speed and MRR fixes. Rollbacks: crm_audit_rollback_*.sql.
Full change log: Beju Dashboard/scripts/data/work/crm_audit_1207/FIXES.md

- 12-07 later (harden pass): crm_harden_*.sql = 19 more anon write grants revoked (live). Rollback: crm_harden_rollback_anon_write_grants_1207.sql. Do not re-apply older grant files.
