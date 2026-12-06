alter table orange_market_log add column if not exists marketsmith_label text;

create or replace view v_orange_market as
 SELECT as_of, run_id, market_state, state_source, state_since, nifty_close, nifty_sma50, nifty_sma150, nifty_sma200,
    nifty_stack_ok, filter_count, universe_count, rs_cutoff_3m, rs_cutoff_6m, rs_cutoff_12m, breadth, size_guidance_pct,
    notes, created_at,
    (as_of = ( SELECT max(orange_market_log.as_of) FROM orange_market_log)) AS is_latest,
    marketsmith_label
   FROM orange_market_log m
  ORDER BY as_of DESC;

do $$
begin
  perform set_config('tracker.allow_signal_edit','on',true);
  update orange_market_log
     set marketsmith_label = 'confirmed_uptrend',
         market_state = 'uptrend_under_pressure',
         state_source = 'proxy',
         notes = 'MarketSmith label (read 25 Oct 2026): Confirmed Uptrend since 16 Oct. Downgraded one level by the gate rule: Nifty 22,600 closed below its 50-day SMA (23,404) and is down 2.4% since the 16 Oct confirmation close (23,146); only 67 stocks pass Stage 2 + liquidity (healthy is 80-100); Nifty is -12.4% over one year. Size 10% and 4 of 4 comparative pillars. Nifty 150/200-day SMA not computed (Tapetide index gap 12 Mar-21 Apr 2026); if below the 150-day, drop to rally_attempt (5%).'
   where as_of = '2026-10-23';
  update orange_signal_detail set market_state = 'uptrend_under_pressure'
   where signal_id in (250,251,252,253) and market_state = 'confirmed_uptrend';
end $$;;
