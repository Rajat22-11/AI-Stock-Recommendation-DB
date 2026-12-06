# Tasks

All prod access is **read-only** (migration history, schema dump, function definitions, config reads). Nothing is applied to prod, no migration history is repaired, and nothing is committed: the owner reviews and commits. No file under `.github/` is created or edited.

## 1. Pin the starting point

- [x] 1.1 Record prod's migration versions (expect 25, latest `20261027114632`), its public function list and the time, in a scratch note. Verify by re-running the same query at the end of group 3 and seeing no change (otherwise redo group 3).
- [ ] 1.2 Check the local toolchain: Docker is running, `npx supabase --version` works, and `.env` is untracked. Verify `npx supabase migration list --db-url "$SUPABASE_DB_URL"` reaches prod and shows 25 remote versions and 12 local.

## 2. Recover the 14 missing migrations

- [x] 2.1 Export the 14 versions `20261025173342` to `20261027114632` from `supabase_migrations.schema_migrations.statements` (or `supabase migration fetch`) into `supabase/migrations/<version>_<name>.sql`, byte-identical apart from the CLI's trailing `;` + newline. Verify the md5 of each file's SQL equals `md5(array_to_string(statements, E'\n'))` in prod, for all 14.
- [x] 2.2 Scan the 14 files for secrets, credentials and personal data before they can be committed (they will be in a possibly public repo). Verify with a search for keys, tokens, emails and URLs, and record the result. The `orange_market_log` note and signal ids are expected and fine.
- [ ] 2.3 Replay everything from empty (`npm run db:rebuild`). Verify it completes with no error, and that the 12 older plus 14 recovered migrations apply in version order.

## 3. Reconcile what prod has outside migration history

- [ ] 3.1 Save a fresh read-only snapshot: `supabase/snapshots/prod_schema_<date>.sql` (public schema dump) and `prod_functions_<date>.sql` (`pg_get_functiondef` of every public function, plus ACLs). Verify both are non-empty and contain `process_ledger_orange` and `request_orange_trade`. Add `-text` for the new files in `.gitattributes` if any contain CRLF.
- [ ] 3.2 Diff the replayed local public schema against the snapshot, excluding `archive_20261002` and `backup_20261025`. Verify the diff lists at least `orange_gate_log`, `orange_trade_requests`, `request_orange_trade`, `orange_materialize_requests`, `orange_sync_requests` and `orange_ind`, and record every other difference found (views, grants, policies, indexes, config values).
- [ ] 3.3 Write `supabase/migrations/<ts later than 20261027114632>_sync_live_drift.sql` capturing every difference from 3.2 (definitions copied from prod, explicit revoke/grant matching prod ACLs, `if not exists` where applicable). Verify by replaying (`npm run db:rebuild`) and re-diffing: the normalised diff is empty and `prosrc`, `pg_get_functiondef` and ACL checksums match for every public function.
- [ ] 3.4 Verify prod is unchanged: `supabase db diff --db-url "$SUPABASE_DB_URL" --schema public` prints no changes, and `supabase db push --db-url "$SUPABASE_DB_URL" --dry-run` is only inspected, never run without `--dry-run`. Repeat task 1.1's query and confirm nothing moved.

## 4. Tests that describe prod as it is

- [ ] 4.1 Update `supabase/tests/00_schema_contract.test.sql` for the `strategy` columns and constraints, new tables, `v_orange_*` views and `v_strategy_summary`, new functions and triggers. Verify with `npm run db:test` that it passes against the replayed database.
- [ ] 4.2 Update `01_access_control.test.sql` so every new table and view has RLS and public read with no insert, update, delete or truncate, new functions have the expected execute rights and `search_path`, and public roles cannot create orange trade requests directly. Verify it passes.
- [ ] 4.3 Update `02_signal_log.test.sql` and `03_config.test.sql` for the per-strategy verdict, source and run-type vocabularies, the signal/run strategy match, strategy inheritance triggers, and the new `orange_*` config keys. Verify it passes.
- [ ] 4.4 Update `10_ledger_rules.test.sql` and regenerate the expected rows in `fixtures/snapshot_2026-10-09.psql` for the initial stop `fill x 0.92`. Verify the tests pass, and record in a note each expected row that changed and why (per README, the P&L effect is reviewed, not just accepted).
- [ ] 4.5 Add `supabase/tests/12_orange_smoke.test.sql`: one hand-built orange signal with bars gives a pending position, a gap-above-band skip, a fill at `max(open, pivot)` and a stop wins over target case, and an orange rebuild leaves breakout rows unchanged. Verify it passes and that it fails if the Orange stop cap is changed.
- [ ] 4.6 Update `scripts/config-drift.sh` to ignore `orange_processed_through` and `orange_book_started_on`. Verify by running it against a local DB whose values differ from prod's: exit 0 and "none" in the output.

## 5. Documentation and final checks

- [ ] 5.1 Edit `README.md`: describe the prod-first model and how to re-sync, drop the stop-rule quirk, update the migration count and the layout table. Do not describe any workflow as gating. Verify every command quoted in the README still runs as written, and that the file does not claim the repo is the only way schema changes.
- [ ] 5.2 Run the full local suite: `npm run db:rebuild`, `npm run db:test`, `npm run db:lint`, `npm run specs:validate`. Verify all pass (or list any failing test with its output), and that `git status` shows no changes under `.github/` and no `.env`.
- [ ] 5.3 Present a summary for the owner: files added and changed, the list of drift objects captured by the reconcile migration, the changed golden rows, and anything that did not match.

## Workflow follow-up

- Archive `establish-baseline` (`/opsx:archive`) so main specs exist, then fold this change's stop-rule requirement into `paper-ledger` and reframe `delivery-pipeline` as a prod-first mirror (a MODIFIED delta in a follow-up change).
- After the owner reviews and commits, archive this change.
- Decide separately whether to remove the unused workflow files, and whether to add fuller Orange ledger tests.
