grant execute on function public.orange_ind(text, date) to anon, authenticated;

create view public.v_orange_signals with (security_invoker = true) as
select s.id as signal_id, s.run_id, s.created_at, s.symbol, s.exchange, s.signal_date, s.source, s.verdict, s.provisional, s.setup,
       s.why_text, s.signal_close, s.pivot, s.entry_low, s.entry_high, s.stop, s.stop_basis, s.trim_price as target,
       s.size_pct, s.risk_pct, s.liquidity_tier, s.priority_rank, s.window_start, s.window_end, s.skill_version,
       s.supersedes, s.notes,
       exists (select 1 from signals y where y.supersedes = s.id) as superseded,
       exists (select 1 from signal_exclusions ex where ex.signal_id = s.id) as excluded,
       d.market_state, d.market_state_source, d.band_low, d.band_high, d.target_price, d.target_pct, d.reward_risk, d.stop_pct,
       d.base_points, d.base_candles, d.base_depth_pct, d.base_grade, d.base_count, d.zone, d.dist_to_pivot_pct,
       d.prev_day_change_pct, d.stage2_ok, d.ema_stack_ok, d.pct_below_52w_high, d.pct_above_52w_low, d.avg_vol_50,
       d.avg_traded_value_cr, d.red_flag, d.rs_tag, d.perf_3m, d.perf_6m, d.perf_12m, d.rs_cutoff_3m, d.rs_cutoff_6m,
       d.rs_cutoff_12m, d.demand_grade, d.group_rank, d.group_rank_source, d.is_leader, d.comparative_passes,
       d.comparative_needed, d.fundamentals_score, d.sma50, d.sma150, d.sma200, d.ema8, d.ema21,
       d.risk_sources, d.risk_source_count, d.proxies
  from signals s
  left join orange_signal_detail d on d.signal_id = s.id
 where s.strategy = 'orange';

create view public.v_orange_market with (security_invoker = true) as
select m.*, m.as_of = (select max(as_of) from orange_market_log) as is_latest
  from orange_market_log m
 order by m.as_of desc;

create view public.v_orange_positions with (security_invoker = true) as
select po.id as position_id, po.signal_id, sg.symbol, sg.verdict, sg.source, sg.skill_version, sg.signal_date, sg.signal_close,
       sg.pivot, po.entry_low, po.entry_high,
       d.market_state, d.zone, d.base_points, d.base_grade, d.rs_tag, d.risk_source_count,
       po.status, po.planned_size_pct, po.fill_date, po.fill_price, po.qty_initial, po.qty_open, po.avg_cost, po.gross_bought,
       po.stop_at_fill, po.stop_current, po.trim_price as target_price, po.trimmed as partial_exit_done,
       po.exit_date, po.exit_price, po.exit_reason, po.realized_pnl, po.costs,
       case when po.gross_bought > 0 then round(po.realized_pnl / po.gross_bought * 100, 2) end as realized_return_pct,
       case when po.fill_price > po.stop_at_fill and po.qty_initial > 0
            then round(po.realized_pnl / (po.qty_initial * (po.fill_price - po.stop_at_fill)), 2) end as r_multiple,
       case when po.fill_date is not null then coalesce(po.exit_date, current_date) - po.fill_date end as days_held
  from positions po
  join signals sg on sg.id = po.signal_id
  left join orange_signal_detail d on d.signal_id = po.signal_id
 where po.strategy = 'orange';

create view public.v_orange_open_positions with (security_invoker = true) as
select vp.*, m.mark_date, m.close as last_close, m.market_value, m.unrealized_pnl, m.unrealized_pct, m.dist_to_stop_pct,
       round((vp.target_price / nullif(m.close, 0) - 1) * 100, 2) as dist_to_target_pct,
       round((vp.target_price / nullif(m.close, 0) - 1) * 100, 2) as dist_to_trim_pct,
       ind.ema8, ind.ema21,
       m.close < ind.ema8 as below_ema8, m.close < ind.ema21 as below_ema21
  from v_orange_positions vp
  left join lateral (select mk.* from marks mk where mk.position_id = vp.position_id order by mk.mark_date desc limit 1) m on true
  left join lateral (select * from orange_ind(vp.symbol, m.mark_date)) ind on m.mark_date is not null
 where vp.status = 'open';

create view public.v_orange_watchlist with (security_invoker = true) as
with thru as (
  select coalesce((select (value #>> '{}')::date from config where key = 'orange_processed_through'), current_date) as d
), latest as (
  select distinct on (s.symbol) s.*
    from v_orange_signals s
   where not s.superseded and not s.excluded
     and s.signal_date >= (select d from thru) - 21
   order by s.symbol, s.signal_date desc, s.signal_id desc
), cap as (select cfg_num('orange_paper_capital') as c)
select l.signal_id, l.symbol, l.signal_date, l.verdict, l.source, l.priority_rank,
       l.pivot, l.entry_low as band_low, l.entry_high as band_high, l.stop, l.stop_pct, l.target, l.target_pct, l.reward_risk,
       l.size_pct, round(cap.c * l.size_pct / 100, 0) as position_value,
       round(cap.c * l.size_pct / 100 * (1 - l.stop / nullif(l.entry_low, 0)), 0) as rupee_risk,
       round(l.size_pct * (1 - l.stop / nullif(l.entry_low, 0)), 2) as portfolio_risk_pct,
       l.window_start, l.window_end,
       l.market_state, l.zone, l.base_points, l.base_candles, l.base_depth_pct, l.base_grade, l.base_count,
       l.rs_tag, l.perf_3m, l.perf_6m, l.perf_12m, l.group_rank, l.is_leader, l.demand_grade,
       l.comparative_passes, l.comparative_needed, l.fundamentals_score,
       l.risk_sources, l.risk_source_count, l.proxies, l.why_text, l.notes,
       pb.bar_date as last_bar_date, pb.close as last_close,
       round((pb.close / nullif(l.entry_low, 0) - 1) * 100, 2) as last_dist_to_pivot_pct,
       (pb.close >= l.entry_low and pb.close <= l.entry_high) as last_close_in_band,
       po.status as book_status, po.exit_reason as book_reason, po.fill_date, po.fill_price
  from latest l
  cross join cap
  left join lateral (select b.bar_date, b.close from price_bars b where b.symbol = l.symbol order by b.bar_date desc limit 1) pb on true
  left join positions po on po.signal_id = l.signal_id
 where l.verdict in ('BUY_ZONE','BUY_ZONE_REDUCED','WATCH')
 order by case when l.verdict in ('BUY_ZONE','BUY_ZONE_REDUCED') then 0 else 1 end, l.priority_rank nulls last, l.symbol;

create view public.v_orange_signal_checklist with (security_invoker = true) as
select s.signal_id, s.symbol, s.verdict, s.signal_date, s.excluded, c.ord, c.rule, c.measured, c.target, c.status
  from v_orange_signals s
  cross join lateral (values
    (1, 'Market gate', s.market_state, 'confirmed_uptrend (others: reduced size or no trade)',
       case when s.market_state is null or s.market_state = 'unknown' then 'n/a'
            when s.market_state = 'confirmed_uptrend' then 'pass'
            when s.market_state = 'downtrend' then 'fail' else 'weak' end),
    (2, 'Liquidity', concat(s.avg_vol_50, ' sh / Rs ', s.avg_traded_value_cr, ' cr', case when s.red_flag then ' / red flag' end),
       '>= 2,00,000 shares, >= Rs 1 cr traded, no red flag',
       case when s.avg_vol_50 is null then 'n/a'
            when s.avg_vol_50 >= 200000 and coalesce(s.avg_traded_value_cr, 0) >= 1 and not coalesce(s.red_flag, false) then 'pass'
            else 'fail' end),
    (3, 'Relative strength', s.rs_tag, 'rs80_plus (never below 70)',
       case when s.rs_tag is null then 'n/a' when s.rs_tag = 'rs80_plus' then 'pass'
            when s.rs_tag = 'below70' then 'fail' else 'weak' end),
    (4, 'Comparative pillars', concat(s.comparative_passes, ' of 4 (need ', s.comparative_needed, ')'), '3 of 4 strong market, 4 of 4 weak',
       case when s.comparative_passes is null then 'n/a'
            when s.comparative_passes >= coalesce(s.comparative_needed, 3) then 'pass' else 'fail' end),
    (5, 'Stage 2 trend', case when s.stage2_ok then 'close > 50 > 150 > 200' when not s.stage2_ok then 'broken' end, 'close > 50 > 150 > 200 SMA',
       case when s.stage2_ok is null then 'n/a' when s.stage2_ok then 'pass' else 'fail' end),
    (6, 'Near 52-week high', concat(s.pct_below_52w_high, '% below high, ', s.pct_above_52w_low, '% above low'), '<= 25% below high, >= 25% above low',
       case when s.pct_below_52w_high is null then 'n/a'
            when s.pct_below_52w_high <= 25 and coalesce(s.pct_above_52w_low, 0) >= 25 then 'pass' else 'fail' end),
    (7, 'Base and zone', concat(s.base_points, ' points, ', s.base_candles, ' candles, ', s.zone, ' zone'), '>= 10 candles; green >= 4 points, blue >= 6, red = skip',
       case when s.base_points is null or s.zone is null then 'n/a'
            when coalesce(s.base_candles, 0) < 10 then 'fail'
            when s.zone = 'red' then 'fail'
            when s.zone = 'green' and s.base_points >= 4 then 'pass'
            when s.zone = 'blue' and s.base_points >= 6 then 'pass'
            else 'fail' end),
    (8, 'Base depth', concat(s.base_depth_pct, '% (grade ', s.base_grade, ')'), 'A <= 10%, B <= 20%, C <= 30%, D <= 40%, > 40% reject',
       case when s.base_depth_pct is null then 'n/a' when s.base_depth_pct > 40 then 'fail'
            when s.base_grade in ('A','B') then 'pass' else 'weak' end),
    (9, 'Distance to pivot', concat(s.dist_to_pivot_pct, '% (prev day ', s.prev_day_change_pct, '%)'), 'close within 5% of pivot; previous day not down 5%+',
       case when s.dist_to_pivot_pct is null then 'n/a'
            when abs(s.dist_to_pivot_pct) <= 5 and coalesce(s.prev_day_change_pct, 0) > -5 then 'pass' else 'fail' end),
    (10, 'Stop distance', concat(s.stop_pct, '%'), '<= 7% (typical 5-7%)',
       case when s.stop_pct is null then 'n/a' when s.stop_pct <= 7 then 'pass' else 'fail' end),
    (11, 'Reward to risk', s.reward_risk::text, '>= 2',
       case when s.reward_risk is null then 'n/a' when s.reward_risk >= 2 then 'pass' else 'fail' end),
    (12, 'Risk sources', s.risk_source_count::text, '0 best; 1-2 caution; 3+ skip',
       case when s.risk_source_count is null then 'n/a' when s.risk_source_count = 0 then 'pass'
            when s.risk_source_count <= 2 then 'weak' else 'fail' end)
  ) c(ord, rule, measured, target, status)
 where not s.superseded;

create view public.v_orange_trade_stats with (security_invoker = true) as
select grouping(verdict, zone, rs_tag, market_state, skill_version) as grp,
       verdict, zone, rs_tag, market_state, skill_version,
       count(*) filter (where status = 'closed') as closed,
       count(*) filter (where status = 'open') as open,
       count(*) filter (where status in ('expired','skipped')) as not_filled,
       round(avg((realized_pnl > 0)::int) filter (where status = 'closed') * 100, 1) as win_rate_pct,
       round(avg(realized_return_pct) filter (where status = 'closed'), 2) as avg_return_pct,
       round(avg(r_multiple) filter (where status = 'closed'), 2) as avg_r,
       round(avg(days_held) filter (where status = 'closed'), 1) as avg_days_held,
       round(sum(realized_pnl), 2) as realized_pnl,
       case grouping(verdict, zone, rs_tag, market_state, skill_version)
         when 31 then 'overall' when 15 then 'verdict' when 23 then 'zone' when 27 then 'rs_tag'
         when 29 then 'market_state' when 30 then 'skill_version' end as dimension
  from v_orange_positions
 group by grouping sets ((), (verdict), (zone), (rs_tag), (market_state), (skill_version));

create view public.v_orange_rule_effectiveness with (security_invoker = true) as
select ck.ord, ck.rule, ck.status, count(*) as trades,
       count(*) filter (where vp.realized_pnl > 0) as winners,
       round(avg(vp.r_multiple), 2) as avg_r, round(avg(vp.realized_return_pct), 2) as avg_return_pct
  from v_orange_positions vp
  join v_orange_signal_checklist ck on ck.signal_id = vp.signal_id
 where vp.status = 'closed'
 group by ck.ord, ck.rule, ck.status;

-- paper-book views derived from the breakout originals: same columns, orange rows, orange config keys
do $$
declare v text; o text;
begin
  foreach v in array array['v_equity_daily','v_pnl_monthly','v_pnl_yearly','v_book_risk','v_activity','v_run_log'] loop
    select def into o from backup_20261025.object_defs where kind = 'view' and name = v;
    o := tracker_private.scope_def(o, 'orange');
    o := replace(o, 'v_equity_daily', 'v_orange_equity_daily');
    o := replace(o, 'v_open_positions', 'v_orange_open_positions');
    o := replace(o, '''paper_capital''', '''orange_paper_capital''');
    o := replace(o, '''processed_through''', '''orange_processed_through''');
    o := replace(o, '''max_open_positions''', '''orange_max_open_positions''');
    execute format('create view public.%I with (security_invoker = true) as %s',
                   replace(v, 'v_', 'v_orange_'), rtrim(o, E'; \n'));
  end loop;
end $$;

-- one row per strategy for the UI switcher header
create view public.v_strategy_summary with (security_invoker = true) as
with b as (select * from v_equity_daily order by as_of desc limit 1),
     o as (select * from v_orange_equity_daily order by as_of desc limit 1)
select 'breakout'::text as strategy, 'Breakout with volume (weekly)'::text as label,
       b.as_of, b.capital, b.equity, b.cash, b.return_pct, b.open_positions,
       (select count(*) from positions where strategy = 'breakout' and status = 'closed') as closed_trades,
       (select count(*) from positions where strategy = 'breakout' and status = 'closed' and realized_pnl > 0) as winners,
       (select count(*) from positions where strategy = 'breakout' and status = 'pending') as pending_entries,
       (select coalesce(sum(pnl), 0) from events where strategy = 'breakout') as realized_pnl,
       (select (value #>> '{}')::date from config where key = 'processed_through') as processed_through,
       (select (value #>> '{}')::date from config where key = 'book_started_on') as book_started_on,
       (select max(started_at) from runs where strategy = 'breakout') as last_run_at,
       null::text as market_state
  from b
union all
select 'orange', 'Orange Trading System (daily swing)',
       o.as_of, o.capital, o.equity, o.cash, o.return_pct, o.open_positions,
       (select count(*) from positions where strategy = 'orange' and status = 'closed'),
       (select count(*) from positions where strategy = 'orange' and status = 'closed' and realized_pnl > 0),
       (select count(*) from positions where strategy = 'orange' and status = 'pending'),
       (select coalesce(sum(pnl), 0) from events where strategy = 'orange'),
       (select (value #>> '{}')::date from config where key = 'orange_processed_through'),
       (select (value #>> '{}')::date from config where key = 'orange_book_started_on'),
       (select max(started_at) from runs where strategy = 'orange'),
       (select market_state from orange_market_log order by as_of desc limit 1)
  from o;

-- read-only for the UI
do $$
declare v text;
begin
  for v in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'v' and (c.relname like 'v_orange_%' or c.relname = 'v_strategy_summary') loop
    execute format('revoke all on public.%I from anon, authenticated', v);
    execute format('grant select on public.%I to anon, authenticated', v);
  end loop;
end $$;;
