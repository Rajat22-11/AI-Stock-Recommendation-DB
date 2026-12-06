-- 1. strategy column on every strategy-owned table (existing rows -> 'breakout')
alter table public.runs           add column strategy text not null default 'breakout';
alter table public.signals        add column strategy text not null default 'breakout';
alter table public.positions      add column strategy text not null default 'breakout';
alter table public.events         add column strategy text not null default 'breakout';
alter table public.marks          add column strategy text not null default 'breakout';
alter table public.reviews        add column strategy text not null default 'breakout';
alter table public.trade_reviews  add column strategy text not null default 'breakout';
alter table public.skill_versions add column strategy text not null default 'breakout';
alter table public.config         add column strategy text not null default 'breakout';

alter table public.runs           add constraint runs_strategy_check           check (strategy in ('breakout','orange'));
alter table public.signals        add constraint signals_strategy_check        check (strategy in ('breakout','orange'));
alter table public.positions      add constraint positions_strategy_check      check (strategy in ('breakout','orange'));
alter table public.events         add constraint events_strategy_check         check (strategy in ('breakout','orange'));
alter table public.marks          add constraint marks_strategy_check          check (strategy in ('breakout','orange'));
alter table public.reviews        add constraint reviews_strategy_check        check (strategy in ('breakout','orange'));
alter table public.trade_reviews  add constraint trade_reviews_strategy_check  check (strategy in ('breakout','orange'));
alter table public.skill_versions add constraint skill_versions_strategy_check check (strategy in ('breakout','orange'));
alter table public.config         add constraint config_strategy_check         check (strategy in ('breakout','orange','shared'));

update public.config set strategy = 'shared' where key in ('cost_roundtrip_pct_liquid','cost_roundtrip_pct_thin');

comment on column public.signals.strategy is 'breakout = Deodhar breakout-with-volume (weekly); orange = Rohit Musale Orange Trading System (daily swing)';

-- 2. extend vocabularies (breakout values unchanged)
alter table public.runs drop constraint runs_run_type_check;
alter table public.runs add constraint runs_run_type_check check (run_type in
  ('weekly_scan','midweek_checkin','adhoc','backfill','processing',
   'orange_weekly','orange_daily','orange_intraday'));

alter table public.signals drop constraint signals_source_check;
alter table public.signals add constraint signals_source_check check (source in
  ('weekly_scan','midweek_checkin','adhoc','backfill','orange_weekly','orange_daily','orange_intraday'));

alter table public.signals drop constraint signals_verdict_check;
alter table public.signals add constraint signals_verdict_check check (verdict in
  ('ENTRY','ENTRY_REDUCED','WAIT','WAIT_ALERT','NO_GO','TRIM','ADD','HOLD','REDUCE','EXIT',
   'BUY_ZONE','BUY_ZONE_REDUCED','WATCH','SKIP','CASH'));

-- each strategy keeps its own vocabulary
alter table public.signals add constraint signals_strategy_vocab_check check (
  (strategy = 'breakout' and verdict in ('ENTRY','ENTRY_REDUCED','WAIT','WAIT_ALERT','NO_GO','TRIM','ADD','HOLD','REDUCE','EXIT')
     and source in ('weekly_scan','midweek_checkin','adhoc','backfill'))
  or
  (strategy = 'orange' and verdict in ('BUY_ZONE','BUY_ZONE_REDUCED','WATCH','SKIP','CASH','HOLD','REDUCE','EXIT')
     and source in ('orange_weekly','orange_daily','orange_intraday','adhoc','backfill')));

alter table public.runs add constraint runs_strategy_vocab_check check (
  (strategy = 'breakout' and run_type in ('weekly_scan','midweek_checkin','adhoc','backfill','processing'))
  or (strategy = 'orange' and run_type in ('orange_weekly','orange_daily','orange_intraday','adhoc','backfill','processing')));

alter table public.signals drop constraint signals_setup_check;
alter table public.signals add constraint signals_setup_check check (setup in
  ('A_base','B_flag','holding','other','orange_base','orange_shakeout'));

alter table public.signals drop constraint signals_stop_basis_check;
alter table public.signals add constraint signals_stop_basis_check check (stop_basis in
  ('structural','cap8','higher_low','sma','other','pct_cap7','technical','breakout_candle_low','ema8','ema21'));

alter table public.events drop constraint events_event_type_check;
alter table public.events add constraint events_event_type_check check (event_type in
  ('fill','add','trim','reduce','stop_raise','stop_hit','exit','expire','skip','target_hit'));

-- 3. strategy propagates from the parent row, so ledger code never has to pass it
create or replace function public._strategy_from_parent() returns trigger
language plpgsql set search_path to 'public' as $$
begin
  if tg_table_name = 'positions' then
    select s.strategy into new.strategy from signals s where s.id = new.signal_id;
  elsif tg_table_name in ('events','marks') then
    if new.position_id is not null then
      select p.strategy into new.strategy from positions p where p.id = new.position_id;
    elsif tg_table_name = 'events' and new.signal_id is not null then
      select s.strategy into new.strategy from signals s where s.id = new.signal_id;
    end if;
  elsif tg_table_name = 'trade_reviews' then
    select s.strategy into new.strategy from signals s where s.id = new.signal_id;
  elsif tg_table_name = 'reviews' and new.run_id is not null then
    select r.strategy into new.strategy from runs r where r.id = new.run_id;
  end if;
  new.strategy := coalesce(new.strategy, 'breakout');
  return new;
end $$;

create trigger positions_strategy     before insert on public.positions     for each row execute function public._strategy_from_parent();
create trigger events_strategy        before insert on public.events        for each row execute function public._strategy_from_parent();
create trigger marks_strategy         before insert on public.marks         for each row execute function public._strategy_from_parent();
create trigger trade_reviews_strategy before insert on public.trade_reviews for each row execute function public._strategy_from_parent();
create trigger reviews_strategy       before insert on public.reviews       for each row execute function public._strategy_from_parent();

-- a signal's strategy must match its run's
create or replace function public._signal_run_strategy_check() returns trigger
language plpgsql set search_path to 'public' as $$
declare r text;
begin
  if new.run_id is not null then
    select strategy into r from runs where id = new.run_id;
    if r is not null and r <> new.strategy then
      raise exception 'signal strategy % does not match run % strategy %', new.strategy, new.run_id, r;
    end if;
  end if;
  return new;
end $$;
create trigger signals_run_strategy before insert on public.signals for each row execute function public._signal_run_strategy_check();

create index if not exists signals_strategy_symbol_date_idx on public.signals (strategy, symbol, signal_date);
create index if not exists positions_strategy_status_idx on public.positions (strategy, status);
create index if not exists events_strategy_date_idx on public.events (strategy, event_date);
create index if not exists marks_strategy_date_idx on public.marks (strategy, mark_date);

revoke execute on function public._strategy_from_parent() from public, anon, authenticated;
revoke execute on function public._signal_run_strategy_check() from public, anon, authenticated;;
