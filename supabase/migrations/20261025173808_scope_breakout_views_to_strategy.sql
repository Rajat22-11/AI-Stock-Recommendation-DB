create schema if not exists tracker_private;
revoke all on schema tracker_private from public, anon, authenticated;

-- rewrites a view definition so every strategy-owned base table is read through a strategy filter
create or replace function tracker_private.scope_def(def text, strat text) returns text
language plpgsql immutable as $$
declare q text := quote_literal(strat);
begin
  def := replace(def, E'FROM signals s\n',   'FROM (SELECT * FROM signals WHERE signals.strategy = ' || q || E') s\n');
  def := replace(def, 'FROM events e',       'FROM (SELECT * FROM events WHERE events.strategy = ' || q || ') e');
  def := replace(def, E'FROM positions po\n', 'FROM (SELECT * FROM positions WHERE positions.strategy = ' || q || E') po\n');
  def := replace(def, E'FROM positions p\n',  'FROM (SELECT * FROM positions WHERE positions.strategy = ' || q || E') p\n');
  def := replace(def, E'FROM positions\n',    'FROM (SELECT * FROM positions WHERE positions.strategy = ' || q || E') positions\n');
  def := replace(def, E'FROM marks mk\n',     'FROM (SELECT * FROM marks WHERE marks.strategy = ' || q || E') mk\n');
  def := replace(def, E'FROM runs r\n',       'FROM (SELECT * FROM runs WHERE runs.strategy = ' || q || E') r\n');
  return def;
end $$;

do $$
declare r record; v_def text;
begin
  for r in select name, def from backup_20261025.object_defs where kind = 'view' loop
    v_def := tracker_private.scope_def(r.def, 'breakout');
    execute format('create or replace view public.%I with (security_invoker = true) as %s', r.name, rtrim(v_def, E'; \n'));
  end loop;
end $$;;
