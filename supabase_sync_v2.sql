-- Cafe cashier: incremental sync (v2)
-- Run once in Supabase > SQL Editor. Safe to run again: it only adds, never deletes.
--
-- What it does
--   * Adds updated_at to every synced table, with a trigger that stamps it on every insert/update.
--   * Adds an index on updated_at so "give me rows newer than X" is cheap.
--   * Adds a tombstones table so a delete travels to the other phone.
--   * Backfills updated_at so the first pull after this runs is still correct.
--
-- After this, a phone asks only for rows newer than its last cursor instead of downloading everything.

create table if not exists public.tombstones (
  tbl text not null,
  row_id text not null,
  at timestamptz not null default now(),
  primary key (tbl, row_id)
);
create index if not exists tombstones_at_idx on public.tombstones (at);
grant select, insert, update, delete on public.tombstones to anon, authenticated;

create or replace function public.ghonem_touch() returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

do $$
declare
  t text;
  tables text[] := array[
    'items','inventory','salary_employees','sales','expenses','rental_tables','employee_consumption','raw_material_transactions',
    'customers','categories','tables_config','suppliers','supplier_invoices','supplier_payments','shifts','salaries',
    'daily_consumption','orders','sales_returns','units','admin_expenses','inventory_logs','admin_received_days',
    'purchase_returns','purchase_orders','users','settings'
  ];
begin
  foreach t in array tables loop
    if exists (select 1 from information_schema.tables where table_schema='public' and table_name=t) then
      execute format('alter table public.%I add column if not exists updated_at timestamptz', t);
      execute format('update public.%I set updated_at = now() - (random() * interval ''120 days'') where updated_at is null', t);
      execute format('alter table public.%I alter column updated_at set default now()', t);
      execute format('create index if not exists %I on public.%I (updated_at)', t||'_updated_at_idx', t);
      execute format('drop trigger if exists %I on public.%I', t||'_touch', t);
      execute format('create trigger %I before insert or update on public.%I for each row execute function public.ghonem_touch()', t||'_touch', t);
    end if;
  end loop;
end $$;

-- Check: every synced table should show has_updated_at = true
select c.relname as table_name, (a.attname is not null) as has_updated_at
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
left join pg_attribute a on a.attrelid = c.oid and a.attname = 'updated_at' and a.attnum > 0
where n.nspname = 'public' and c.relkind = 'r'
order by 1;
