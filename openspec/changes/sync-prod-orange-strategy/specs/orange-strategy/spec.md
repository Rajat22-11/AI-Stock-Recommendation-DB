## Purpose

Run the Orange Trading System (daily-bar swing trades) as its own paper book beside the breakout book: its signal detail, market gate, trade requests, policy, deterministic ledger and read views, all read-only to the public website.

## ADDED Requirements

### Requirement: Orange signal detail is one append-only row per orange signal
The system SHALL store the Orange-only measurements of a signal (market state and its source, entry band, target, reward/risk, base shape, zone, trend and EMA checks, liquidity, relative-strength tags and cutoffs, comparative and fundamentals scores, risk sources and proxy list) in one row per signal. A detail row SHALL be accepted only for a signal whose strategy is `orange`, and SHALL NOT be updated or deleted unless the session setting `tracker.allow_signal_edit` is `on`.

#### Scenario: Detail for a breakout signal
- **WHEN** a client inserts an `orange_signal_detail` row for a signal with `strategy = 'breakout'`
- **THEN** the insert fails

#### Scenario: Detail is append-only
- **WHEN** a client updates an existing detail row without the edit flag
- **THEN** the statement fails with an error saying the table is append-only

### Requirement: Market gate history
The system SHALL keep one `orange_market_log` row per date with the market state (`confirmed_uptrend`, `uptrend_under_pressure`, `rally_attempt`, `downtrend`, `unknown`), whether the state is read from MarketSmith or is a proxy, the Nifty moving-average stack, filter and universe counts, relative-strength cutoffs, the maximum position size for that state, and an optional MarketSmith label. A second row for the same date SHALL be rejected.

#### Scenario: One row per date
- **WHEN** a client inserts two market-log rows with the same `as_of`
- **THEN** the second insert fails

### Requirement: Daily gate snapshot
The system SHALL keep a daily `orange_gate_log` snapshot of market breadth (percent above 10/20/50/200-day averages, advances, declines, new highs and lows, index trend, sector data), the market state it maps to, and the size cap that follows from it.

#### Scenario: Snapshot is readable by the website
- **WHEN** the anon role selects from `orange_gate_log`
- **THEN** rows are returned

### Requirement: Trade requests
The system SHALL keep Orange trade requests (`orange_trade_requests`) tied to an orange signal, recording the requested action, status, planned capital, size, quantity, entry band, stop, target, risk, any user modification and note, the actual fill price, quantity and date, and how and when the request was handled. A request SHALL be created through the request function, not by direct insert from public roles.

#### Scenario: Public roles cannot write requests
- **WHEN** the anon or authenticated role inserts, updates or deletes in `orange_trade_requests`
- **THEN** the statement is denied

### Requirement: Orange policy lives in config
Orange policy SHALL be stored in `config` rows with `strategy = 'orange'` and an `orange_` key prefix: capital, book start date, position cap and minimum, size by market state, reduced-size multiple, maximum open positions, stop cap, default target, target and partial sell fractions, breakout-day sell fractions, volume average length, minimum bars, last processed date and the plain-text fill rules. Orange policy SHALL be independent of the breakout book's capital and limits.

#### Scenario: Separate capital
- **WHEN** `orange_paper_capital` is changed
- **THEN** breakout cash and sizing do not change

#### Scenario: Runtime keys are not policy
- **WHEN** configuration drift is checked
- **THEN** `orange_processed_through` and `orange_book_started_on` are ignored, like their breakout counterparts

### Requirement: Deterministic Orange ledger
The system SHALL rebuild the Orange book from signals and price bars on every call, with no manual state. `BUY_ZONE` and `BUY_ZONE_REDUCED` signals that are not provisional SHALL become pending positions for their window. A session fills when its high reaches the pivot, it did not open above the entry band (a gap above the band is a skip, never a chase), and its volume is at least the volume average. The fill price SHALL be `max(open, pivot)`.

#### Scenario: Gap above the band is skipped
- **WHEN** a pending Orange position's session opens above `entry_high`
- **THEN** the position is skipped and no fill is recorded

#### Scenario: Fill price
- **WHEN** a session opens below the pivot and trades up through it on enough volume
- **THEN** the fill price is the pivot

#### Scenario: Rebuild is repeatable
- **WHEN** the Orange ledger is rebuilt twice from the same inputs
- **THEN** both runs produce identical positions and events

### Requirement: Orange stops and targets
The Orange initial stop SHALL be the higher of the signal's stop and the fill price times `(1 - orange_stop_cap_pct / 100)`, and stops SHALL only be raised. The target SHALL be the signal's target or the fill price times `(1 + orange_default_target_pct / 100)`. If stop and target are both touched in one session, the stop wins.

#### Scenario: Stop wins over target
- **WHEN** one session's low reaches the stop and its high reaches the target
- **THEN** the position exits at the stop

### Requirement: Orange EMA exits
A high-volume close below the 21 EMA SHALL exit the whole position. A high-volume close below the 8 EMA SHALL sell the partial-exit fraction once, or the whole position when the latest market state is not `confirmed_uptrend`.

#### Scenario: High-volume close below the 21 EMA
- **WHEN** a session closes below the 21 EMA on volume above the average
- **THEN** the whole position is sold

#### Scenario: Weak market turns the 8 EMA rule into a full exit
- **WHEN** a high-volume close is below the 8 EMA and the latest market state is `rally_attempt`
- **THEN** the whole remaining position is sold

### Requirement: Orange book is separate from the breakout book
Orange positions, events, marks, cash and P&L SHALL be reported separately from breakout, and the ledger functions of each strategy SHALL NOT change the other's rows.

#### Scenario: Orange rebuild leaves breakout untouched
- **WHEN** the Orange ledger is rebuilt
- **THEN** no breakout position, event or mark row changes

### Requirement: Read-only public surface for Orange
Every Orange table and view SHALL have row-level security on and be readable by `anon` and `authenticated`, and SHALL NOT allow public roles to insert, update, delete or truncate.

#### Scenario: Public read
- **WHEN** the anon role selects from `v_orange_positions`
- **THEN** the select succeeds

### Requirement: Orange and cross-strategy views
The system SHALL expose read views for Orange signals, picks, watchlist, skipped items, trade cards, positions, open positions, activity, equity curve, book risk, P&L by month and year, trade stats, rule effectiveness, learning, run log, market gate, latest gate and signal checklist. A per-strategy summary view SHALL report both strategies.

#### Scenario: Summary covers both strategies
- **WHEN** the anon role selects from `v_strategy_summary`
- **THEN** the result has one row for `breakout` and one for `orange`

#### Scenario: Public write is denied
- **WHEN** the anon role inserts into `orange_market_log`
- **THEN** the statement is denied
