## Why

Between 25 and 27 Oct 2026 the database was changed directly from the Supabase SQL Editor: a second strategy (Rohit Musale's "Orange" swing system) was added next to the Deodhar breakout strategy, and the breakout ledger stop rule was changed. Production now has 14 migrations (`20261025173342` to `20261027114632`) that the repo has never seen, so the repo no longer describes the database. The owner no longer wants a PR/CI/deploy-integration workflow for schema changes. They change prod directly, and the repo should follow. This change brings the repo back in line with production.

## What Changes

- **Mirror prod into the repo, prod to repo only.** Nothing in this change is applied to production, and no new automation is added.
- Recover the 14 missing prod migrations verbatim from `supabase_migrations.schema_migrations.statements`, keeping their version numbers and names, so repo history matches prod history 1:1 from `20261025173342` onward.
- Two of them, `backup_before_orange_20261025` and `backup_object_defs_20261025`, only create a throwaway `backup_20261025` schema of data copies. They are recovered like the rest (history stays honest), but the backup schema is excluded from schema diffs, as `archive_20261002` already is.
- Take a new read-only prod snapshot (`supabase/snapshots/prod_schema_<date>.sql`, `prod_functions_<date>.sql`) and compare it with a replay of the repo migrations. Anything in prod that exists outside migration history goes into one new reconcile migration with a version later than `20261027114632`. **This is already known to be substantial:** prod has the tables `orange_gate_log` and `orange_trade_requests` and the functions `request_orange_trade`, `orange_materialize_requests`, `orange_sync_requests` and `orange_ind`, and none of the 14 migrations creates them (they were made without recording a migration). The diff may find more.
- Update the repo's own checks so they describe prod as it is now: the schema-contract test (new columns, tables, views), access-control test (new tables, views, functions), the golden ledger snapshot, and `scripts/config-drift.sh` (the Orange runtime config keys `orange_processed_through` and `orange_book_started_on` are written by runs, like their breakout twins).
- Update the README so it no longer claims the repo is the only way schema changes reach prod, and no longer lists the fixed stop-rule quirk.
- **BREAKING** (for the repo's tests only): the breakout ledger stop is now `fill x 0.92` (migration `20261027114632`), not `max(pivot x 0.99, fill x 0.92)`. The golden expected rows must be regenerated and reviewed.
- Existing GitHub workflows (`pr.yml`, `drift.yml`, `backup.yml`) are left untouched. This change creates no new workflow files. (Assumption: the owner's "no workflows" means *don't set up anything new*. If they want the existing ones removed, that is a separate, small follow-up.)

## Capabilities

### New Capabilities
- `strategy-scoping`: the `strategy` dimension (`breakout` | `orange` | `shared` for config) on every strategy-owned table, per-strategy vocabularies for verdicts, sources, run types, setups and stop bases, propagation of `strategy` from parent rows by trigger, the signal/run strategy match check, and breakout ledger and views scoped to `strategy = 'breakout'`, including the current breakout stop rule (initial stop = fill x 0.92).
- `orange-strategy`: the Orange book as a separate paper book: `orange_signal_detail` (1:1 append-only detail per orange signal), `orange_market_log` (market gate per date), `orange_gate_log` (daily breadth/market gate snapshot), `orange_trade_requests` (queue of user trade requests tied to orange signals, with their handling and actual fills), the `orange_*` policy config keys and fill rules text, `process_ledger_orange`, and the `v_orange_*` read views plus `v_strategy_summary`.

### Modified Capabilities
- None yet. The stop-rule change belongs in `paper-ledger` and the "prod first, repo mirrors it" model belongs in `delivery-pipeline`, but both capabilities exist only inside the unarchived `establish-baseline` change (`openspec/specs/` is empty), so a MODIFIED delta has nothing to modify. See design.md and the last task group for how this is handled.

## Impact

- **Repo only:** new files under `supabase/migrations/` (14 recovered, plus at most one reconcile), `supabase/snapshots/`, `supabase/tests/`, README, `scripts/config-drift.sh`, and this change's specs. Nothing under `.github/` changes.
- **Production:** read-only access (migration history, schema dump, function definitions, config). No migration is applied, no history is repaired, no data is touched.
- **Replay caveat:** some recovered migrations include data statements (config inserts including runtime keys, `UPDATE`s of `orange_market_log` and signal ids 250 to 253, a `signals.size_pct` fix). On an empty replay they insert config rows and update nothing. That is expected and recorded in the design.
- **History order:** the repo's `20261010123000_baseline_reconcile_live_drift` is not in prod's migration history. It stays as it is. Nothing here would apply it to prod, and repairing prod's history is out of scope.
- **Out of scope:** removing or reworking the existing GitHub workflows, archiving `establish-baseline`, any behaviour change to either strategy, cleanup of the `backup_20261025` and `archive_20261002` schemas, and the follow-ups already listed in the README.
