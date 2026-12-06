## Purpose

Let several trading strategies share one tracker database without mixing their signals, positions, P&L or policy, while the existing breakout strategy keeps behaving as before apart from its stop rule.

## ADDED Requirements

### Requirement: Strategy dimension on strategy-owned tables
Every strategy-owned table (runs, signals, positions, events, marks, reviews, trade_reviews, skill_versions, config) SHALL carry a `strategy` value. It SHALL be `breakout` or `orange`, and `config` SHALL also allow `shared`. Rows that predate the dimension SHALL read as `breakout`, and the two cost keys `cost_roundtrip_pct_liquid` and `cost_roundtrip_pct_thin` SHALL be `shared`.

#### Scenario: Existing rows keep their meaning
- **WHEN** the strategy dimension is introduced on a database holding breakout history
- **THEN** every existing row in those tables has `strategy = 'breakout'`

#### Scenario: Unknown strategy is rejected
- **WHEN** a client inserts a signal with `strategy = 'swing'`
- **THEN** the insert fails

### Requirement: Per-strategy vocabularies
A signal SHALL only use verdicts and sources that belong to its strategy, and a run SHALL only use run types that belong to its strategy. Breakout verdicts, sources and run types SHALL stay exactly as before. Orange SHALL add `BUY_ZONE`, `BUY_ZONE_REDUCED`, `WATCH`, `SKIP`, `CASH` (plus the shared `HOLD`, `REDUCE`, `EXIT`), sources `orange_weekly`, `orange_daily`, `orange_intraday`, and run types with the same three names.

#### Scenario: Orange verdict on a breakout signal
- **WHEN** a client inserts a signal with `strategy = 'breakout'` and verdict `BUY_ZONE`
- **THEN** the insert fails

#### Scenario: Breakout verdict on an orange signal
- **WHEN** a client inserts a signal with `strategy = 'orange'` and verdict `ENTRY`
- **THEN** the insert fails

### Requirement: Signal and run strategies must match
A signal that references a run SHALL have the same `strategy` as that run.

#### Scenario: Mismatched signal and run
- **WHEN** a signal with `strategy = 'orange'` references a run with `strategy = 'breakout'`
- **THEN** the insert fails with an error naming both strategies

### Requirement: Strategy follows the parent row
A new position SHALL take its strategy from its signal. A new event or mark SHALL take it from its position (an event without a position takes it from its signal). A new trade review SHALL take it from its signal, and a new review from its run. When no parent gives a value, the strategy SHALL be `breakout`.

#### Scenario: Position inherits from signal
- **WHEN** a position is inserted for an orange signal without stating a strategy
- **THEN** the position has `strategy = 'orange'`

### Requirement: Breakout ledger and views see only breakout rows
The breakout paper ledger and every breakout read view SHALL consider only rows with `strategy = 'breakout'`. Orange rows SHALL NOT change breakout cash, open-position counts, P&L or any breakout view.

#### Scenario: Orange activity does not move the breakout book
- **WHEN** orange positions are open and the breakout ledger is rebuilt
- **THEN** breakout cash, open-position count and P&L are the same as without the orange rows

### Requirement: Breakout initial stop is 8% below the fill
When a breakout position is filled, its initial stop SHALL be the fill price times `(1 - stop_cap_pct / 100)`, rounded to 2 decimals. The signal's pivot SHALL NOT be part of the initial stop. This replaces the earlier rule `max(pivot x 0.99, fill x 0.92)`.

#### Scenario: Stop ignores the pivot
- **WHEN** a breakout position fills at 100 with a pivot of 99.5 and `stop_cap_pct` is 8
- **THEN** its initial stop is 92.00

#### Scenario: Gap open below the stop before any fill
- **WHEN** a pending breakout position's session opens at or below its planned initial stop
- **THEN** the position is skipped with reason `opened at/below stop` and no fill is recorded

### Requirement: Strategy lookups are indexed
The database SHALL have indexes for the common per-strategy lookups: signals by (strategy, symbol, signal_date), positions by (strategy, status), events by (strategy, event_date) and marks by (strategy, mark_date).

#### Scenario: Indexes exist
- **WHEN** the schema is inspected
- **THEN** all four indexes are present
