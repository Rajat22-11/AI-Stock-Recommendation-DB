-- Orange-only fields, one row per orange signal (append-only like signals)
create table public.orange_signal_detail (
  signal_id bigint primary key references public.signals(id),
  market_state text check (market_state in ('confirmed_uptrend','uptrend_under_pressure','rally_attempt','downtrend','unknown')),
  market_state_source text check (market_state_source in ('marketsmith','proxy')),
  band_low numeric,                -- pivot
  band_high numeric,               -- pivot x 1.01
  target_price numeric,
  target_pct numeric,
  reward_risk numeric,
  stop_pct numeric,
  base_points smallint,
  base_candles smallint,
  base_depth_pct numeric,
  base_grade text check (base_grade in ('A','B','C','D')),
  base_count smallint,
  zone text check (zone in ('green','blue','red')),
  dist_to_pivot_pct numeric,
  prev_day_change_pct numeric,
  stage2_ok boolean,               -- close > 50 > 150 > 200 SMA
  ema_stack_ok boolean,            -- close > 8 EMA > 21 EMA
  pct_below_52w_high numeric,
  pct_above_52w_low numeric,
  avg_vol_50 bigint,
  avg_traded_value_cr numeric,
  red_flag boolean,
  rs_tag text check (rs_tag in ('rs80_plus','fading','starting','below70')),
  perf_3m numeric, perf_6m numeric, perf_12m numeric,
  rs_cutoff_3m numeric, rs_cutoff_6m numeric, rs_cutoff_12m numeric,
  demand_grade text,
  group_rank integer,
  group_rank_source text,
  is_leader boolean,
  comparative_passes smallint,
  comparative_needed smallint,
  fundamentals_score smallint check (fundamentals_score between 0 and 12),
  sma50 numeric, sma150 numeric, sma200 numeric, ema8 numeric, ema21 numeric,
  risk_sources jsonb,              -- array of strings
  risk_source_count smallint,
  proxies jsonb,                   -- which inputs were proxies, e.g. ["rs_proxy","group_rank_sector_proxy"]
  created_at timestamptz not null default now()
);
comment on table public.orange_signal_detail is 'Orange Trading System fields for each orange signal (1:1 with signals). Append-only.';

-- market gate history (one row per run/date)
create table public.orange_market_log (
  as_of date primary key,
  run_id bigint references public.runs(id),
  market_state text not null check (market_state in ('confirmed_uptrend','uptrend_under_pressure','rally_attempt','downtrend','unknown')),
  state_source text not null check (state_source in ('marketsmith','proxy')),
  state_since date,
  nifty_close numeric, nifty_sma50 numeric, nifty_sma150 numeric, nifty_sma200 numeric,
  nifty_stack_ok boolean,
  filter_count integer,            -- stocks passing Stage 2 + liquidity (Orange 1)
  universe_count integer,          -- liquid universe used for RS cutoffs
  rs_cutoff_3m numeric, rs_cutoff_6m numeric, rs_cutoff_12m numeric,
  breadth jsonb,
  size_guidance_pct numeric,       -- max position size for this state
  notes text,
  created_at timestamptz not null default now()
);
comment on table public.orange_market_log is 'Orange market gate per date: MarketSmith state (or proxy), Nifty MA stack, filter count, RS cutoffs.';

-- guards
create or replace function public._orange_detail_guard() returns trigger
language plpgsql set search_path to 'public' as $$
begin
  if tg_op <> 'INSERT' then
    if coalesce(current_setting('tracker.allow_signal_edit', true), '') = 'on' then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
    raise exception 'orange_signal_detail is append-only (supersede the signal instead), signal %', old.signal_id;
  end if;
  if (select strategy from signals where id = new.signal_id) is distinct from 'orange' then
    raise exception 'orange_signal_detail requires an orange signal (signal %)', new.signal_id;
  end if;
  return new;
end $$;
create trigger orange_detail_guard before insert or update or delete on public.orange_signal_detail
  for each row execute function public._orange_detail_guard();
revoke execute on function public._orange_detail_guard() from public, anon, authenticated;

-- RLS + read-only for the UI, like the rest of the tracker
alter table public.orange_signal_detail enable row level security;
alter table public.orange_market_log enable row level security;
create policy orange_signal_detail_read on public.orange_signal_detail for select to anon, authenticated using (true);
create policy orange_market_log_read on public.orange_market_log for select to anon, authenticated using (true);
revoke insert, update, delete, truncate on public.orange_signal_detail, public.orange_market_log from anon, authenticated;

-- Orange config (separate paper book)
insert into public.config(key, value, description, strategy) values
 ('orange_paper_capital', '1000000', 'Orange: notional paper capital in INR (separate book from breakout)', 'orange'),
 ('orange_book_started_on', '"2026-10-26"', 'Orange: paper book start date', 'orange'),
 ('orange_position_cap_pct', '25', 'Orange: max position size % of capital (skill range 6.25-25)', 'orange'),
 ('orange_min_position_pct', '6.25', 'Orange: minimum normal position size % (5% allowed only as a test)', 'orange'),
 ('orange_size_by_market', '{"confirmed_uptrend":20,"uptrend_under_pressure":10,"rally_attempt":5,"downtrend":0,"unknown":5}', 'Orange: max size % by market state (skill: ~5 rally attempt, 10 under pressure, 15-20 confirmed, 0 downtrend)', 'orange'),
 ('orange_reduced_size_multiple', '0.5', 'Orange: BUY_ZONE_REDUCED size multiplier', 'orange'),
 ('orange_max_open_positions', '8', 'Orange: max simultaneous open paper positions (my default, not from the author)', 'orange'),
 ('orange_stop_cap_pct', '7', 'Orange: stop never wider than fill x (1 - this/100)', 'orange'),
 ('orange_default_target_pct', '12', 'Orange: target if the signal gives none (skill 10-15%)', 'orange'),
 ('orange_target_sell_fraction', '1', 'Orange: fraction sold when target is hit (pre-set target, full exit)', 'orange'),
 ('orange_partial_exit_fraction', '0.5', 'Orange: fraction sold on a high-volume close below the 8 EMA (strong market)', 'orange'),
 ('orange_breakout_day_one_confirm_sell', '0.5', 'Orange: breakout-day table, only price or only volume confirmed -> sell this fraction at close', 'orange'),
 ('orange_breakout_day_no_confirm_sell', '0.75', 'Orange: breakout-day table, neither confirmed -> sell this fraction at close', 'orange'),
 ('orange_vol_avg_days', '50', 'Orange: volume average length for confirmation and high-volume closes', 'orange'),
 ('orange_min_bars', '60', 'Orange: price_bars needed per symbol for EMA/volume checks', 'orange'),
 ('orange_processed_through', '"2026-10-23"', 'Orange: last date process_ledger_orange replayed to', 'orange'),
 ('orange_fill_rules', '"Paper fills (process_ledger_orange, replayed from scratch each call). BUY_ZONE / BUY_ZONE_REDUCED non-provisional orange signals become pending positions valid window_start..window_end. A session fills when its high reaches the pivot (entry_low), it did not open above the band (entry_high; a gap above the band = skip, never chase) and its volume >= the 50-day average (the daily-bar stand-in for the 15-minute volume trigger; unverified if fewer than 50 bars). Fill = max(open, pivot). One fill at the planned size (the 50/30/20 tranches are not replayable from daily bars). Stop = max(signal stop, fill x 0.93); target = signal trim_price or fill x 1.12. Fill day: breakout-day table at the close (close >= pivot and volume >= average: hold; one: sell 50%; none: sell 75%); exit all if the close is at/below the stop. Later sessions: EXIT/REDUCE/HOLD signals dated before the session apply at its open (stops only raise); stop on the daily low (gap below = open; stop wins if stop and target both touched); target on the daily high (sell all); then on the close: high-volume close below the 21 EMA = exit all; high-volume close below the 8 EMA = sell 50% once (exit all when the latest orange_market_log state is not confirmed_uptrend). Costs: shared round-trip haircut, half each side."', 'Orange: deterministic paper fill/exit rules', 'orange');;
