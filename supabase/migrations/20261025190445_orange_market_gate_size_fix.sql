do $$
begin
  perform set_config('tracker.allow_signal_edit','on',true);
  update orange_market_log set size_guidance_pct = 5,
    notes = replace(notes, 'Size 10% and 4 of 4', 'Test size only (5% max, skill table row 2) and 4 of 4')
   where as_of = '2026-10-23';
  update orange_signal_detail set market_state_source = 'proxy' where signal_id in (250,251,252,253);
  update signals set size_pct = 5 where id = 250 and strategy = 'orange';
end $$;;
