-- Cafe cashier - server setup (Supabase)
--
-- How to use: paste this whole file in Supabase > SQL Editor and press Run, once.
-- It is safe to run more than once: nothing is deleted and no data is touched.
--
-- What it does
--   * Creates the 25 tables the app syncs.
--   * Turns on row level security on every one of them, and forces it.
--   * Removes any older open policy ("app_all" and any other leftover name).
--   * The publishable key inside the app can no longer read or write anything
--     by itself. Only a signed-in account sees its own rows (owner_id = auth.uid()).
--   * Cashier logins and password hashes stay on the phone. There is no users
--     table here on purpose.
--
-- At the end it prints a check table. Every row must show: rls true, forced true,
-- policies 1, anon_policies 0, anon_can_select false, anon_can_insert false,
-- open_policies 0.

create table if not exists public."items" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "name" text,
  "price" double precision,
  "raw_materials" text,
  "is_fast" bigint,
  "can_always_delete" bigint,
  "sort_order" bigint,
  "fast_button_order" bigint
);
alter table public."items" enable row level security;
alter table public."items" add column if not exists owner_id uuid default auth.uid();
alter table public."items" force row level security;
revoke all on public."items" from anon;
grant select, insert, update, delete on public."items" to authenticated;
drop policy if exists "app_all" on public."items";
drop policy if exists "own_rows" on public."items";
create policy "own_rows" on public."items" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."inventory" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "name" text,
  "stock" double precision,
  "unit" text,
  "min_stock" double precision,
  "avg_cost" double precision,
  "supplier_id" text
);
alter table public."inventory" enable row level security;
alter table public."inventory" add column if not exists owner_id uuid default auth.uid();
alter table public."inventory" force row level security;
revoke all on public."inventory" from anon;
grant select, insert, update, delete on public."inventory" to authenticated;
drop policy if exists "app_all" on public."inventory";
drop policy if exists "own_rows" on public."inventory";
create policy "own_rows" on public."inventory" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."salary_employees" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "employee_name" text,
  "daily_salary" double precision,
  "notes" text,
  "created_at" text
);
alter table public."salary_employees" enable row level security;
alter table public."salary_employees" add column if not exists owner_id uuid default auth.uid();
alter table public."salary_employees" force row level security;
revoke all on public."salary_employees" from anon;
grant select, insert, update, delete on public."salary_employees" to authenticated;
drop policy if exists "app_all" on public."salary_employees";
drop policy if exists "own_rows" on public."salary_employees";
create policy "own_rows" on public."salary_employees" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."sales" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "table_id" text,
  "item_name" text,
  "price" double precision,
  "quantity" bigint,
  "order_time" text,
  "close_time" text,
  "shift_id" text,
  "customer_name" text,
  "month" text,
  "year" text,
  "business_date" text,
  "payment_method" text,
  "cashier_name" text,
  "counted_in_shift" bigint,
  "is_carried_forward" bigint
);
alter table public."sales" enable row level security;
alter table public."sales" add column if not exists owner_id uuid default auth.uid();
alter table public."sales" force row level security;
revoke all on public."sales" from anon;
grant select, insert, update, delete on public."sales" to authenticated;
drop policy if exists "app_all" on public."sales";
drop policy if exists "own_rows" on public."sales";
create policy "own_rows" on public."sales" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."expenses" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "shift_id" text,
  "description" text,
  "amount" double precision,
  "time" text,
  "business_date" text,
  "cashier" text,
  "month" text,
  "year" text
);
alter table public."expenses" enable row level security;
alter table public."expenses" add column if not exists owner_id uuid default auth.uid();
alter table public."expenses" force row level security;
revoke all on public."expenses" from anon;
grant select, insert, update, delete on public."expenses" to authenticated;
drop policy if exists "app_all" on public."expenses";
drop policy if exists "own_rows" on public."expenses";
create policy "own_rows" on public."expenses" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."rental_tables" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "table_id" text,
  "rental_type" text,
  "start_time" text,
  "status" text,
  "price" double precision,
  "shift_id" text,
  "end_time" text,
  "month" text,
  "year" text
);
alter table public."rental_tables" enable row level security;
alter table public."rental_tables" add column if not exists owner_id uuid default auth.uid();
alter table public."rental_tables" force row level security;
revoke all on public."rental_tables" from anon;
grant select, insert, update, delete on public."rental_tables" to authenticated;
drop policy if exists "app_all" on public."rental_tables";
drop policy if exists "own_rows" on public."rental_tables";
create policy "own_rows" on public."rental_tables" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."employee_consumption" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "employee_name" text,
  "item_name" text,
  "quantity" bigint,
  "date" text,
  "time" text,
  "consumed_by" text,
  "shift_id" text,
  "month" text,
  "year" text,
  "business_date" text
);
alter table public."employee_consumption" enable row level security;
alter table public."employee_consumption" add column if not exists owner_id uuid default auth.uid();
alter table public."employee_consumption" force row level security;
revoke all on public."employee_consumption" from anon;
grant select, insert, update, delete on public."employee_consumption" to authenticated;
drop policy if exists "app_all" on public."employee_consumption";
drop policy if exists "own_rows" on public."employee_consumption";
create policy "own_rows" on public."employee_consumption" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."raw_material_transactions" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "material" text,
  "quantity" double precision,
  "date" text,
  "notes" text,
  "shift_id" text,
  "month" text,
  "year" text,
  "supplier_id" text,
  "invoice_id" text,
  "supplier_name" text,
  "unit_price" double precision,
  "transaction_type" text
);
alter table public."raw_material_transactions" enable row level security;
alter table public."raw_material_transactions" add column if not exists owner_id uuid default auth.uid();
alter table public."raw_material_transactions" force row level security;
revoke all on public."raw_material_transactions" from anon;
grant select, insert, update, delete on public."raw_material_transactions" to authenticated;
drop policy if exists "app_all" on public."raw_material_transactions";
drop policy if exists "own_rows" on public."raw_material_transactions";
create policy "own_rows" on public."raw_material_transactions" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."customers" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "customer_name" text,
  "phone" text,
  "created_at" text
);
alter table public."customers" enable row level security;
alter table public."customers" add column if not exists owner_id uuid default auth.uid();
alter table public."customers" force row level security;
revoke all on public."customers" from anon;
grant select, insert, update, delete on public."customers" to authenticated;
drop policy if exists "app_all" on public."customers";
drop policy if exists "own_rows" on public."customers";
create policy "own_rows" on public."customers" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."categories" (
  "owner_id" uuid not null default auth.uid(),
  "id" bigint primary key,
  "name" text,
  "sort_order" bigint,
  "created_at" text,
  "updated_at" text
);
alter table public."categories" enable row level security;
alter table public."categories" add column if not exists owner_id uuid default auth.uid();
alter table public."categories" force row level security;
revoke all on public."categories" from anon;
grant select, insert, update, delete on public."categories" to authenticated;
drop policy if exists "app_all" on public."categories";
drop policy if exists "own_rows" on public."categories";
create policy "own_rows" on public."categories" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."tables_config" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "name" text,
  "type" text,
  "status" text,
  "customer_name" text,
  "sort_order" text,
  "section" text,
  "capacity" bigint,
  "is_active" bigint
);
alter table public."tables_config" enable row level security;
alter table public."tables_config" add column if not exists owner_id uuid default auth.uid();
alter table public."tables_config" force row level security;
revoke all on public."tables_config" from anon;
grant select, insert, update, delete on public."tables_config" to authenticated;
drop policy if exists "app_all" on public."tables_config";
drop policy if exists "own_rows" on public."tables_config";
create policy "own_rows" on public."tables_config" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."suppliers" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "name" text,
  "phone" text,
  "address" text,
  "notes" text,
  "created_at" text
);
alter table public."suppliers" enable row level security;
alter table public."suppliers" add column if not exists owner_id uuid default auth.uid();
alter table public."suppliers" force row level security;
revoke all on public."suppliers" from anon;
grant select, insert, update, delete on public."suppliers" to authenticated;
drop policy if exists "app_all" on public."suppliers";
drop policy if exists "own_rows" on public."suppliers";
create policy "own_rows" on public."suppliers" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."supplier_invoices" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "supplier_id" text,
  "invoice_date" text,
  "total_amount" double precision,
  "paid_amount" double precision,
  "items_json" text,
  "image_path" text,
  "notes" text,
  "created_at" text
);
alter table public."supplier_invoices" enable row level security;
alter table public."supplier_invoices" add column if not exists owner_id uuid default auth.uid();
alter table public."supplier_invoices" force row level security;
revoke all on public."supplier_invoices" from anon;
grant select, insert, update, delete on public."supplier_invoices" to authenticated;
drop policy if exists "app_all" on public."supplier_invoices";
drop policy if exists "own_rows" on public."supplier_invoices";
create policy "own_rows" on public."supplier_invoices" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."supplier_payments" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "invoice_id" text,
  "supplier_id" text,
  "amount" text,
  "paid_by" text,
  "paid_at" text,
  "notes" text
);
alter table public."supplier_payments" enable row level security;
alter table public."supplier_payments" add column if not exists owner_id uuid default auth.uid();
alter table public."supplier_payments" force row level security;
revoke all on public."supplier_payments" from anon;
grant select, insert, update, delete on public."supplier_payments" to authenticated;
drop policy if exists "app_all" on public."supplier_payments";
drop policy if exists "own_rows" on public."supplier_payments";
create policy "own_rows" on public."supplier_payments" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."shifts" (
  "owner_id" uuid not null default auth.uid(),
  "shift_id" text primary key,
  "cashier_name" text,
  "start_time" text,
  "end_time" text,
  "end_cash_expected" double precision,
  "status" text,
  "start_cash" double precision,
  "shift_type" text,
  "business_date" text,
  "cashier_id" bigint
);
alter table public."shifts" enable row level security;
alter table public."shifts" add column if not exists owner_id uuid default auth.uid();
alter table public."shifts" force row level security;
revoke all on public."shifts" from anon;
grant select, insert, update, delete on public."shifts" to authenticated;
drop policy if exists "app_all" on public."shifts";
drop policy if exists "own_rows" on public."shifts";
create policy "own_rows" on public."shifts" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."salaries" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "employee_id" text,
  "employee_name" text,
  "amount" double precision,
  "paid_amount" double precision,
  "date" text,
  "paid_by" text,
  "notes" text,
  "status" text,
  "shift_id" text,
  "month" text,
  "year" text,
  "business_date" text,
  "time" text
);
alter table public."salaries" enable row level security;
alter table public."salaries" add column if not exists owner_id uuid default auth.uid();
alter table public."salaries" force row level security;
revoke all on public."salaries" from anon;
grant select, insert, update, delete on public."salaries" to authenticated;
drop policy if exists "app_all" on public."salaries";
drop policy if exists "own_rows" on public."salaries";
create policy "own_rows" on public."salaries" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."daily_consumption" (
  "owner_id" uuid not null default auth.uid(),
  "id" bigint primary key,
  "date" text,
  "material" text,
  "total" double precision,
  "month" bigint,
  "year" bigint
);
alter table public."daily_consumption" enable row level security;
alter table public."daily_consumption" add column if not exists owner_id uuid default auth.uid();
alter table public."daily_consumption" force row level security;
revoke all on public."daily_consumption" from anon;
grant select, insert, update, delete on public."daily_consumption" to authenticated;
drop policy if exists "app_all" on public."daily_consumption";
drop policy if exists "own_rows" on public."daily_consumption";
create policy "own_rows" on public."daily_consumption" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."orders" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "table_id" text,
  "item_name" text,
  "price" double precision,
  "quantity" bigint,
  "order_time" text,
  "shift_id" text,
  "customer_name" text,
  "month" bigint,
  "year" bigint,
  "business_date" text,
  "status" text,
  "payment_status" text,
  "total_amount" double precision,
  "created_at" text
);
alter table public."orders" enable row level security;
alter table public."orders" add column if not exists owner_id uuid default auth.uid();
alter table public."orders" force row level security;
revoke all on public."orders" from anon;
grant select, insert, update, delete on public."orders" to authenticated;
drop policy if exists "app_all" on public."orders";
drop policy if exists "own_rows" on public."orders";
create policy "own_rows" on public."orders" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."sales_returns" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "sale_id" text,
  "table_id" text,
  "table_name" text,
  "item_name" text,
  "customer_name" text,
  "cashier_name" text,
  "returned_by" text,
  "payment_method" text,
  "unit_price" double precision,
  "returned_quantity" bigint,
  "returned_total" double precision,
  "reason" text,
  "shift_id" text,
  "business_date" text,
  "returned_at" text,
  "created_at" text
);
alter table public."sales_returns" enable row level security;
alter table public."sales_returns" add column if not exists owner_id uuid default auth.uid();
alter table public."sales_returns" force row level security;
revoke all on public."sales_returns" from anon;
grant select, insert, update, delete on public."sales_returns" to authenticated;
drop policy if exists "app_all" on public."sales_returns";
drop policy if exists "own_rows" on public."sales_returns";
create policy "own_rows" on public."sales_returns" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."units" (
  "owner_id" uuid not null default auth.uid(),
  "id" bigint primary key,
  "name" text,
  "symbol" text
);
alter table public."units" enable row level security;
alter table public."units" add column if not exists owner_id uuid default auth.uid();
alter table public."units" force row level security;
revoke all on public."units" from anon;
grant select, insert, update, delete on public."units" to authenticated;
drop policy if exists "app_all" on public."units";
drop policy if exists "own_rows" on public."units";
create policy "own_rows" on public."units" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."admin_expenses" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "amount" double precision,
  "description" text,
  "date" text,
  "shift_id" text,
  "month" text,
  "year" text,
  "business_date" text,
  "source_type" text,
  "source_ref_id" text
);
alter table public."admin_expenses" enable row level security;
alter table public."admin_expenses" add column if not exists owner_id uuid default auth.uid();
alter table public."admin_expenses" force row level security;
revoke all on public."admin_expenses" from anon;
grant select, insert, update, delete on public."admin_expenses" to authenticated;
drop policy if exists "app_all" on public."admin_expenses";
drop policy if exists "own_rows" on public."admin_expenses";
create policy "own_rows" on public."admin_expenses" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."inventory_logs" (
  "owner_id" uuid not null default auth.uid(),
  "id" bigint primary key,
  "item_name" text,
  "old_stock" double precision,
  "new_stock" double precision,
  "difference" double precision,
  "action" text,
  "user_id" bigint,
  "created_at" text
);
alter table public."inventory_logs" enable row level security;
alter table public."inventory_logs" add column if not exists owner_id uuid default auth.uid();
alter table public."inventory_logs" force row level security;
revoke all on public."inventory_logs" from anon;
grant select, insert, update, delete on public."inventory_logs" to authenticated;
drop policy if exists "app_all" on public."inventory_logs";
drop policy if exists "own_rows" on public."inventory_logs";
create policy "own_rows" on public."inventory_logs" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."admin_received_days" (
  "owner_id" uuid not null default auth.uid(),
  "business_date" text primary key,
  "received" bigint,
  "received_at" text,
  "received_by" text
);
alter table public."admin_received_days" enable row level security;
alter table public."admin_received_days" add column if not exists owner_id uuid default auth.uid();
alter table public."admin_received_days" force row level security;
revoke all on public."admin_received_days" from anon;
grant select, insert, update, delete on public."admin_received_days" to authenticated;
drop policy if exists "app_all" on public."admin_received_days";
drop policy if exists "own_rows" on public."admin_received_days";
create policy "own_rows" on public."admin_received_days" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."purchase_returns" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "invoice_id" text,
  "supplier_id" text,
  "return_date" text,
  "return_type" text,
  "total_amount" double precision,
  "notes" text,
  "created_by" text,
  "created_at" text,
  "items_json" text
);
alter table public."purchase_returns" enable row level security;
alter table public."purchase_returns" add column if not exists owner_id uuid default auth.uid();
alter table public."purchase_returns" force row level security;
revoke all on public."purchase_returns" from anon;
grant select, insert, update, delete on public."purchase_returns" to authenticated;
drop policy if exists "app_all" on public."purchase_returns";
drop policy if exists "own_rows" on public."purchase_returns";
alter table public."purchase_returns" add column if not exists "items_json" text;
create policy "own_rows" on public."purchase_returns" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create table if not exists public."purchase_orders" (
  "owner_id" uuid not null default auth.uid(),
  "id" text primary key,
  "supplier_id" text,
  "order_date" text,
  "status" text,
  "notes" text,
  "business_date" text,
  "created_by" text,
  "converted_invoice_id" text,
  "converted_at" text,
  "created_at" text,
  "items_json" text
);
alter table public."purchase_orders" enable row level security;
alter table public."purchase_orders" add column if not exists owner_id uuid default auth.uid();
alter table public."purchase_orders" force row level security;
revoke all on public."purchase_orders" from anon;
grant select, insert, update, delete on public."purchase_orders" to authenticated;
drop policy if exists "app_all" on public."purchase_orders";
drop policy if exists "own_rows" on public."purchase_orders";
alter table public."purchase_orders" add column if not exists "items_json" text;
create policy "own_rows" on public."purchase_orders" for all to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());

-- =====================================================================
-- FINAL CHECKS
-- =====================================================================

-- 1. Drop any policy left over from an older version, whatever it was called.
do $$
declare r record;
begin
  for r in
    select tablename, policyname from pg_policies
    where schemaname = 'public' and tablename = any (array['items', 'inventory', 'salary_employees', 'sales', 'expenses', 'rental_tables', 'employee_consumption', 'raw_material_transactions', 'customers', 'categories', 'tables_config', 'suppliers', 'supplier_invoices', 'supplier_payments', 'shifts', 'salaries', 'daily_consumption', 'orders', 'sales_returns', 'units', 'admin_expenses', 'inventory_logs', 'admin_received_days', 'purchase_returns', 'purchase_orders']) and policyname <> 'own_rows'
  loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

-- 2. Make owner_id NOT NULL wherever the table has no ownerless rows.
do $$
declare t text; has_null boolean;
begin
  foreach t in array array['items', 'inventory', 'salary_employees', 'sales', 'expenses', 'rental_tables', 'employee_consumption', 'raw_material_transactions', 'customers', 'categories', 'tables_config', 'suppliers', 'supplier_invoices', 'supplier_payments', 'shifts', 'salaries', 'daily_consumption', 'orders', 'sales_returns', 'units', 'admin_expenses', 'inventory_logs', 'admin_received_days', 'purchase_returns', 'purchase_orders'] loop
    execute format('select exists (select 1 from public.%I where owner_id is null)', t) into has_null;
    if not has_null then
      execute format('alter table public.%I alter column owner_id set not null', t);
    end if;
  end loop;
end $$;

-- 3. Report. Every one of the 25 rows must read true / true / 1 / 0 / false / false / 0.
select c.relname as table_name,
       c.relrowsecurity  as rls,
       c.relforcerowsecurity as forced,
       (select count(*) from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname) as policies,
       (select count(*) from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and 'anon' = any (p.roles)) as anon_policies,
       has_table_privilege('anon', format('public.%I', c.relname), 'select') as anon_can_select,
       has_table_privilege('anon', format('public.%I', c.relname), 'insert') as anon_can_insert,
       (select count(*) from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.qual = 'true') as open_policies
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relname = any (array['items', 'inventory', 'salary_employees', 'sales', 'expenses', 'rental_tables', 'employee_consumption', 'raw_material_transactions', 'customers', 'categories', 'tables_config', 'suppliers', 'supplier_invoices', 'supplier_payments', 'shifts', 'salaries', 'daily_consumption', 'orders', 'sales_returns', 'units', 'admin_expenses', 'inventory_logs', 'admin_received_days', 'purchase_returns', 'purchase_orders'])
order by c.relname;
