# Design

## Context

For motivation see proposal.md (Why) and for requirements see the two specs. Facts observed read-only on 2026-12-06:

- **Migration history:** prod has 25 rows in `supabase_migrations.schema_migrations`, the repo has 12 files. The 11 baseline versions match. The 14 newer prod versions (`20261025173342` to `20261027114632`, all created by the owner from the SQL Editor/MCP) each store their SQL as one statement, 93 B to 17.5 KB, so they can be recovered verbatim.
- **Repo-only migration:** `20261010123000_baseline_reconcile_live_drift` is in the repo but not in prod's history. It was meant to be applied by the (now unused) deploy integration.
- **Live objects outside migration history:** prod has tables `orange_gate_log` and `orange_trade_requests` and functions `request_orange_trade`, `orange_materialize_requests`, `orange_sync_requests`, `orange_ind`. No recovered migration creates them. There may be more, including changes to views and grants. Only a replay-versus-prod comparison can say.
- **Data statements inside migrations:** `strategy_dimension` backfills via defaults. `orange_tables_and_config` inserts `orange_*` config rows, including the runtime keys `orange_processed_through` and `orange_book_started_on`. `orange_market_gate_downgrade_rule` and `orange_market_gate_size_fix` update `orange_market_log` and `orange_signal_detail` for signal ids 250 to 253 and `signals.size_pct` for id 250, under `tracker.allow_signal_edit`.
- **Throwaway schema:** `backup_20261025` (12 table copies plus `object_defs`) is created by the two `backup_*` migrations. Like `archive_20261002`, it is not part of the public surface.
- **Tests that encode old behaviour:** `10_ledger_rules`, `11_ledger_golden_snapshot` and `00_schema_contract` pin the old stop rule and the pre-strategy column and view lists. `README.md` lists the old stop as a "known quirk".
- **Specs:** `openspec/specs/` is empty. All baseline capabilities (including `paper-ledger` and `delivery-pipeline`) live only inside the complete but unarchived `establish-baseline` change.

## Goals / Non-Goals

**Goals:**
- A database built by replaying the repo's migrations has the same public-schema definition as production today, proven by a diff plus function and ACL checksums, as in the baseline change.
- Repo migration history equals prod history for every version that prod has.
- The repo's tests describe prod's current behaviour and pass on the replayed database.

**Non-Goals:**
- Applying anything to prod, repairing its migration history, or making prod depend on the repo.
- Any new workflow, hook or automation. Existing workflows are not edited.
- Changing strategy behaviour, fixing quirks, or cleaning data or the backup/archive schemas.
- Full pgTAP rule coverage for the Orange ledger (a follow-up). This change adds schema, access and a minimal smoke/golden check only.

## Decisions

**D1. Prod is the source of truth; the repo is a mirror.** Direction is prod to repo. *Alternative:* keep the repo authoritative and push. Rejected: the owner works in the SQL Editor and wants no PR/deploy flow. Consequence: README and the rules in `delivery-pipeline` no longer describe reality; see D7.

**D2. Recover the 14 migrations verbatim, keep their versions and names.** Export `statements` with a read-only query (or `supabase migration fetch --db-url`) and verify md5 against prod, as the baseline did. *Alternative:* one squashed "orange" migration. Rejected: it breaks 1:1 history with prod and loses the order that the data statements and function replacements depend on.

**D3. Recover the two `backup_*` migrations too.** They are in prod's history, and skipping them would leave a gap. Their effect, `backup_20261025`, is excluded from diffs and from the public-schema comparison (same as `archive_20261002`). On an empty replay they create empty copies, which is harmless. *Alternative:* skip them. Rejected for history fidelity. Cheap to reverse if the owner prefers.

**D4. One new reconcile migration for objects outside history.** Version later than `20261027114632`, named like the baseline one (`..._sync_live_drift`). It holds `create or replace` or `create table if not exists` statements captured from prod (`pg_get_functiondef`, schema dump), and explicit revoke/grant to match prod's ACLs. Applying it to prod would change nothing. It is never applied to prod by this change. *Alternative:* edit the recovered migrations to include the missing objects. Rejected: recovered files must stay byte-identical to prod's stored SQL.

**D5. Data statements stay as they are.** They are recovered unchanged and are no-ops or harmless config inserts on an empty replay. The signal-id updates touch zero rows. The extra config rows are real policy and are needed by the Orange ledger. `scripts/config-drift.sh` adds the two Orange runtime keys to its ignore list so the drift comparison stays meaningful. *Alternative:* strip data statements from the repo copy. Rejected: breaks D2 and the md5 check.

**D6. Tests follow prod, minimal first.** Update `00_schema_contract` (new columns, tables, views, constraints, triggers), `01_access_control` (RLS and no public writes on all new tables, execute rights on new functions, `search_path`), `02_signal_log` (new vocabularies), and `03_config` (new keys). Regenerate the breakout golden expected rows with the new stop rule and review the P&L diff before accepting it. Add one small Orange smoke test: a hand-built signal with bars produces the expected pending, fill and stop. *Alternative:* delete the failing tests. Rejected: the tests are the repo's main value once it is only a mirror.

**D7. Spec handling for existing capabilities.** `paper-ledger` (stop rule) and `delivery-pipeline` (mirror model) are only defined inside the unarchived baseline change, so a MODIFIED delta cannot be written yet. `strategy-scoping` carries the new stop-rule requirement as ADDED so nothing is lost. When `establish-baseline` is archived and main specs exist, a follow-up folds the stop rule into `paper-ledger` and reframes `delivery-pipeline`. This change does not archive anything. *Alternative:* archive the baseline first. Reasonable, but archiving is the owner's call, and it would fold into main specs the pipeline text that this change is making obsolete.

**D8. README edit is documentation only.** Replace the "only way schema changes" and merge-and-deploy narrative with the actual model (changes are made in prod, repo mirrors them via this kind of sync), remove the stop-rule quirk, and note how to re-sync. The text about workflows is left describing the files that exist, without implying they gate anything.

## Risks / Trade-offs

- **[Prod changes again during the sync]** → Record the highest migration version and a snapshot timestamp at the start. Re-check history and the function list at the end. If either moved, redo the diff.
- **[The diff finds more drift than expected, e.g. views or grants edited in place]** → Capture all of it in the reconcile migration (D4). Verify by diff plus checksums, not by reading text.
- **[Replay fails]** (a recovered migration depends on state that existed only in prod, such as rows or the outside-history objects) → Stop and decide between a documented replay shim and the squash fallback from the baseline design. Do not edit a recovered file.
- **[Golden snapshot changes a lot of P&L]** → Expected, since the stop moved from the pivot-based rule to fill x 0.92. Review every changed expected row and write down why before accepting.
- **[Function bodies with CRLF]** → Capture with `pg_get_functiondef`, keep `.gitattributes` `-text` markers for new snapshot and reconcile files, and compare checksums.
- **[A mirror can silently lag]** → Accepted: the owner chose prod-first. The existing nightly drift workflow remains and would show the gap. Nothing new is added.
- **[Public repo exposure]** → The recovered migrations contain only schema, policy and a few data fixes (signal ids and a market note). They contain no secrets or credentials. Check each file before commit, and keep `.env` untracked.

## Migration Plan

1. Record prod's history and function list (read-only).
2. Recover and verify the 14 migrations (D2).
3. Replay locally, then diff against a fresh prod snapshot, and write the reconcile migration until the diff is empty (D4).
4. Update tests, golden rows, drift script and README (D5, D6, D8).
5. Run the full local suite. The owner reviews and commits. Nothing is deployed.
- **Rollback:** delete the new files. Prod is never changed.

## Open Questions

- Should the existing workflow files be removed later, once the owner confirms they are unused? (Does not change this change's tasks.)
- Is a fuller Orange ledger test suite wanted, as a follow-up change?
