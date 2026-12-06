-- daily indicators from price_bars: EMA8/EMA21 on closes up to p_date, volume average of the N sessions BEFORE p_date
create or replace function public.orange_ind(p_symbol text, p_date date)
returns table(ema8 numeric, ema21 numeric, vol_avg numeric, bars integer, vol_bars integer, close numeric)
language plpgsql stable set search_path to 'public' as $$
declare
  n_vol int := coalesce(cfg_num('orange_vol_avg_days'), 50)::int;
  a8 numeric := 2.0 / 9; a21 numeric := 2.0 / 22;
  e8 numeric; e21 numeric; k int := 0; last_close numeric; r record;
begin
  for r in select pb.close from price_bars pb where pb.symbol = p_symbol and pb.bar_date <= p_date order by pb.bar_date loop
    k := k + 1;
    if k = 1 then e8 := r.close; e21 := r.close;
    else e8 := r.close * a8 + e8 * (1 - a8); e21 := r.close * a21 + e21 * (1 - a21); end if;
    last_close := r.close;
  end loop;
  select avg(t.volume), count(t.volume) into vol_avg, vol_bars
    from (select pb.volume from price_bars pb
           where pb.symbol = p_symbol and pb.bar_date < p_date and pb.volume is not null
           order by pb.bar_date desc limit n_vol) t;
  ema8 := round(e8, 4); ema21 := round(e21, 4); bars := k; close := last_close;
  return next;
end $$;

create or replace function public._orange_pending(v_pid bigint, d date)
returns void language plpgsql set search_path to 'public' as $$
declare
  v_capital numeric := cfg_num('orange_paper_capital');
  v_max_open int := cfg_num('orange_max_open_positions')::int;
  v_stop_cap numeric := cfg_num('orange_stop_cap_pct');
  v_def_tgt numeric := cfg_num('orange_default_target_pct');
  v_one numeric := cfg_num('orange_breakout_day_one_confirm_sell');
  v_none numeric := cfg_num('orange_breakout_day_no_confirm_sell');
  v_nvol int := cfg_num('orange_vol_avg_days')::int;
  b price_bars%rowtype; po positions%rowtype; sg signals%rowtype; ind record;
  v_fill numeric; v_qty int; v_stop numeric; v_tgt numeric; v_cash numeric; v_c numeric; v_budget numeric;
  v_vol_known boolean; v_vol_ok boolean; v_price_ok boolean; v_conf int; v_q int;
begin
  select * into po from positions where id = v_pid;
  if po.status <> 'pending' then return; end if;
  if d > po.window_end then
    update positions set status = 'expired', exit_reason = 'no fill in window' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'expire', 'window ended without a breakout through the pivot on volume');
    return;
  end if;
  if d < po.window_start then return; end if;
  select * into b from price_bars where symbol = po.symbol and bar_date = d;
  if not found then return; end if;
  select * into sg from signals where id = po.signal_id;

  if po.planned_size_pct <= 0 then
    update positions set status = 'skipped', exit_reason = 'market state allows 0% size' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', 'planned size is 0% for this market state');
    return;
  end if;
  if po.stop_initial is not null and b.open <= po.stop_initial then
    update positions set status = 'skipped', exit_reason = 'opened at/below stop' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, price, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', b.open, 'session opened at or below the stop before any fill');
    return;
  end if;
  if b.open > po.entry_high then
    update positions set status = 'skipped', exit_reason = 'gapped above buy band' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, price, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', b.open, 'opened above the 1% buy band: never chase, never buy the pullback');
    return;
  end if;
  if b.high < po.entry_low then return; end if;            -- pivot not reached today

  select * into ind from orange_ind(po.symbol, d);
  v_vol_known := b.volume is not null and ind.vol_bars >= v_nvol;
  if v_vol_known and b.volume < ind.vol_avg then return; end if;   -- touched the band without volume: no trigger

  if exists (select 1 from positions where strategy = 'orange' and status = 'open' and symbol = po.symbol) then
    update positions set status = 'skipped', exit_reason = 'already holding' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', 'already holding this symbol');
    return;
  end if;
  if (select count(*) from positions where strategy = 'orange' and status = 'open') >= v_max_open then
    update positions set status = 'skipped', exit_reason = 'max open positions' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', 'max open positions reached');
    return;
  end if;

  v_fill := greatest(b.open, po.entry_low);
  v_budget := v_capital * po.planned_size_pct / 100;
  if floor(v_budget / v_fill) < 1 then
    update positions set status = 'skipped', exit_reason = 'size_below_1_share' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, price, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', v_fill, concat('planned size Rs ', round(v_budget, 2), ' is below one share at Rs ', v_fill));
    return;
  end if;
  v_cash := v_capital + coalesce((select sum(pnl) from events where strategy = 'orange'), 0)
            - coalesce((select sum(qty_open * avg_cost) from positions where strategy = 'orange' and status = 'open'), 0);
  v_qty := floor(least(v_budget, v_cash) / v_fill);
  if v_qty < 1 then
    update positions set status = 'skipped', exit_reason = 'insufficient cash' where id = v_pid;
    insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
    values (v_pid, po.signal_id, po.symbol, d, 'skip', 'insufficient paper cash');
    return;
  end if;

  if sg.stop is null or sg.stop <= 0 or sg.stop >= v_fill then
    v_stop := round(v_fill * (1 - v_stop_cap / 100), 2);
  else
    v_stop := greatest(round(sg.stop, 2), round(v_fill * (1 - v_stop_cap / 100), 2));
  end if;
  v_tgt := case when sg.trim_price > v_fill then round(sg.trim_price, 2) else round(v_fill * (1 + v_def_tgt / 100), 2) end;
  v_c := round(v_qty * v_fill * po.cost_pct / 200, 2);
  update positions set status = 'open', fill_date = d, fill_price = v_fill, qty_initial = v_qty, qty_open = v_qty,
         avg_cost = v_fill, gross_bought = v_qty * v_fill, stop_at_fill = v_stop, stop_current = v_stop,
         trim_price = v_tgt, costs = v_c, realized_pnl = -v_c
   where id = v_pid;
  insert into events(position_id, signal_id, symbol, event_date, event_type, price, qty, pnl, cost, rule)
  values (v_pid, po.signal_id, po.symbol, d, 'fill', v_fill, v_qty, -v_c, v_c,
          concat('price reached the pivot inside the 1% band; fill = max(open, pivot); stop = max(signal stop, fill x 0.93); target ', v_tgt,
                 case when v_vol_known then '' else '; volume unverified (fewer than 50 prior bars)' end));

  -- breakout-day table at the close
  if b.close <= v_stop then
    perform _ledger_sell(v_pid, d, b.close, v_qty, 'stop_hit', 'fill day closed at/below the stop', null);
    return;
  end if;
  v_price_ok := b.close >= po.entry_low;
  v_vol_ok := case when v_vol_known then b.volume >= ind.vol_avg else true end;
  v_conf := v_price_ok::int + v_vol_ok::int;
  if v_conf < 2 then
    v_q := greatest(1, floor(v_qty * case when v_conf = 1 then v_one else v_none end)::int);
    perform _ledger_sell(v_pid, d, b.close, v_q, 'reduce',
      concat('breakout-day table: ', case when v_conf = 1 then 'one confirmation' else 'no confirmation' end,
             ' (close ', case when v_price_ok then '>=' else '<' end, ' pivot; volume ',
             case when v_vol_ok then '>=' else '<' end, ' 50-day avg) -> sell ',
             case when v_conf = 1 then v_one else v_none end * 100, '% at close'), null);
  end if;
end $$;

create or replace function public._orange_manage(v_pid bigint, d date)
returns void language plpgsql set search_path to 'public' as $$
declare
  v_part numeric := cfg_num('orange_partial_exit_fraction');
  v_tfrac numeric := cfg_num('orange_target_sell_fraction');
  v_nvol int := cfg_num('orange_vol_avg_days')::int;
  v_min_bars int := cfg_num('orange_min_bars')::int;
  b price_bars%rowtype; po positions%rowtype; s signals%rowtype; ind record; v_weak boolean;
begin
  select * into po from positions where id = v_pid;
  if po.status <> 'open' or d <= po.fill_date then return; end if;
  select * into b from price_bars where symbol = po.symbol and bar_date = d;
  if not found then return; end if;

  -- management verdicts from earlier sessions act at this open
  for s in select * from signals z
            where z.strategy = 'orange' and z.symbol = po.symbol and not z.provisional
              and z.verdict in ('EXIT','REDUCE','HOLD')
              and z.signal_date >= po.fill_date and z.signal_date < d
              and not exists (select 1 from signals y where y.supersedes = z.id)
              and not exists (select 1 from events e where e.trigger_signal_id = z.id and e.position_id = v_pid)
            order by z.signal_date, z.id loop
    select * into po from positions where id = v_pid;
    exit when po.status <> 'open';
    if s.verdict = 'EXIT' then
      perform _ledger_sell(v_pid, d, b.open, po.qty_open, 'exit', 'EXIT verdict: sell all at next session open', s.id);
    elsif s.verdict = 'REDUCE' then
      perform _ledger_sell(v_pid, d, b.open, greatest(1, floor(po.qty_open / 2.0)::int), 'reduce', 'REDUCE verdict: sell half at next open', s.id);
    end if;
    select * into po from positions where id = v_pid;
    if po.status = 'open' and s.stop is not null and s.stop > po.stop_current then
      update positions set stop_current = s.stop where id = v_pid;
      insert into events(position_id, signal_id, trigger_signal_id, symbol, event_date, event_type, price, rule)
      values (v_pid, po.signal_id, s.id, po.symbol, d, 'stop_raise', s.stop, concat(s.verdict, ' signal raised the stop; stops are never lowered'));
    end if;
  end loop;

  -- intraday: stop first, then target
  select * into po from positions where id = v_pid;
  if po.status = 'open' and b.low <= po.stop_current then
    perform _ledger_sell(v_pid, d, least(b.open, po.stop_current), po.qty_open, 'stop_hit',
      case when b.open < po.stop_current then 'gapped through stop: filled at open' else 'daily low touched stop (stop assumed before target)' end, null);
    return;
  elsif po.status = 'open' and b.high >= po.trim_price then
    perform _ledger_sell(v_pid, d, greatest(b.open, po.trim_price), greatest(1, ceil(po.qty_open * v_tfrac)::int),
      'target_hit', 'daily high reached the pre-set target', null);
  end if;

  -- on the close: high-volume closes below the 21 / 8 EMA
  select * into po from positions where id = v_pid;
  if po.status <> 'open' then return; end if;
  select * into ind from orange_ind(po.symbol, d);
  if ind.bars < v_min_bars or ind.vol_bars < v_nvol or b.volume is null or b.volume <= ind.vol_avg then return; end if;
  if b.close < ind.ema21 then
    perform _ledger_sell(v_pid, d, b.close, po.qty_open, 'exit', concat('high-volume close below the 21 EMA (', round(ind.ema21, 2), '): exit all'), null);
  elsif b.close < ind.ema8 then
    select ml.market_state <> 'confirmed_uptrend' into v_weak
      from orange_market_log ml where ml.as_of <= d order by ml.as_of desc limit 1;
    if coalesce(v_weak, false) then
      perform _ledger_sell(v_pid, d, b.close, po.qty_open, 'exit', concat('high-volume close below the 8 EMA (', round(ind.ema8, 2), ') in a weak market: exit all'), null);
    elsif not po.trimmed then
      perform _ledger_sell(v_pid, d, b.close, greatest(1, floor(po.qty_open * v_part)::int), 'reduce',
        concat('high-volume close below the 8 EMA (', round(ind.ema8, 2), '): sell ', v_part * 100, '%'), null);
      update positions set trimmed = true where id = v_pid;
    end if;
  end if;
end $$;

create or replace function public.process_ledger_orange(p_through date default current_date)
returns jsonb language plpgsql set search_path to 'public' as $$
declare
  v_cap_pct numeric := cfg_num('orange_position_cap_pct');
  v_red numeric := cfg_num('orange_reduced_size_multiple');
  v_map jsonb := (select value from config where key = 'orange_size_by_market');
  v_cl numeric := cfg_num('cost_roundtrip_pct_liquid');
  v_ct numeric := cfg_num('cost_roundtrip_pct_thin');
  d date; p record;
begin
  delete from marks where strategy = 'orange';
  delete from events where strategy = 'orange';
  delete from positions where strategy = 'orange';

  insert into positions(signal_id, symbol, planned_size_pct, cost_pct, entry_low, entry_high, window_start, window_end, stop_initial)
  select x.id, x.symbol,
         least(v_cap_pct, coalesce(x.size_pct,
               coalesce((v_map ->> coalesce(dd.market_state, 'unknown'))::numeric, 5)
               * case when x.verdict = 'BUY_ZONE_REDUCED' then v_red else 1 end)),
         case x.liquidity_tier when 'thin' then v_ct else v_cl end,
         coalesce(x.entry_low, dd.band_low, x.pivot),
         coalesce(x.entry_high, dd.band_high, round(x.pivot * 1.01, 2)),
         x.window_start, x.window_end, x.stop
    from signals x
    left join orange_signal_detail dd on dd.signal_id = x.id
   where x.strategy = 'orange'
     and x.verdict in ('BUY_ZONE','BUY_ZONE_REDUCED') and not x.provisional
     and not exists (select 1 from signals y where y.supersedes = x.id)
     and not exists (select 1 from signal_exclusions ex where ex.signal_id = x.id)
     and coalesce(x.entry_low, dd.band_low, x.pivot) is not null
     and x.window_start is not null and x.window_end is not null
   order by x.signal_date, x.id;

  for d in select distinct pb.bar_date from price_bars pb
            where pb.bar_date <= p_through
              and pb.bar_date >= coalesce((select min(window_start) from positions where strategy = 'orange'), p_through)
            order by 1 loop
    for p in select q.id, q.status from positions q join signals g on g.id = q.signal_id
              where q.strategy = 'orange' and q.status in ('pending','open')
              order by g.priority_rank nulls last, q.id loop
      if p.status = 'pending' then perform _orange_pending(p.id, d); end if;
      perform _orange_manage(p.id, d);
      insert into marks(position_id, mark_date, symbol, close, qty_open, cost_basis, market_value, unrealized_pnl, unrealized_pct,
                        realized_to_date, stop_current, dist_to_stop_pct)
      select q.id, d, q.symbol, b.close, q.qty_open, round(q.qty_open * q.avg_cost, 2), round(q.qty_open * b.close, 2),
             round(q.qty_open * (b.close - q.avg_cost), 2),
             case when q.qty_open > 0 then round((b.close / q.avg_cost - 1) * 100, 2) end,
             q.realized_pnl, q.stop_current,
             case when q.qty_open > 0 then round((b.close / q.stop_current - 1) * 100, 2) end
        from positions q join price_bars b on b.symbol = q.symbol and b.bar_date = d
       where q.id = p.id and (q.status = 'open' or (q.status = 'closed' and q.exit_date = d));
    end loop;
  end loop;

  insert into events(position_id, signal_id, symbol, event_date, event_type, rule)
  select id, signal_id, symbol, window_end, 'expire', 'window ended without a fill (no price data in window)'
    from positions where strategy = 'orange' and status = 'pending' and window_end < p_through;
  update positions set status = 'expired', exit_reason = 'no fill in window (no price data)'
   where strategy = 'orange' and status = 'pending' and window_end < p_through;

  insert into config(key, value, description, strategy) values ('orange_processed_through', to_jsonb(p_through::text), 'Orange: last date process_ledger_orange replayed to', 'orange')
  on conflict (key) do update set value = excluded.value, updated_at = now();

  return jsonb_build_object(
    'strategy', 'orange',
    'through', p_through,
    'positions', (select coalesce(jsonb_object_agg(status, n), '{}'::jsonb) from (select status, count(*) n from positions where strategy = 'orange' group by status) t),
    'events', (select count(*) from events where strategy = 'orange'),
    'realized_pnl', (select coalesce(sum(pnl), 0) from events where strategy = 'orange'),
    'open_without_recent_bars', (select coalesce(jsonb_agg(distinct q.symbol), '[]'::jsonb) from positions q
        where q.strategy = 'orange' and q.status = 'open'
          and not exists (select 1 from price_bars pb where pb.symbol = q.symbol and pb.bar_date >= p_through - 4)),
    'symbols_short_of_bars', (select coalesce(jsonb_agg(distinct q.symbol), '[]'::jsonb) from positions q
        where q.strategy = 'orange' and q.status in ('pending','open')
          and (select count(*) from price_bars pb where pb.symbol = q.symbol) < cfg_num('orange_min_bars')));
end $$;

revoke execute on function public.orange_ind(text, date) from public, anon;
revoke execute on function public._orange_pending(bigint, date) from public, anon, authenticated;
revoke execute on function public._orange_manage(bigint, date) from public, anon, authenticated;
revoke execute on function public.process_ledger_orange(date) from public, anon, authenticated;
grant execute on function public.orange_ind(text, date) to authenticated;;
