create table backup_20261025.object_defs as
select 'view'::text kind, c.relname::text name, pg_get_viewdef(c.oid, true) def
  from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='v'
union all
select 'function', p.proname::text, pg_get_functiondef(p.oid)
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public';;
