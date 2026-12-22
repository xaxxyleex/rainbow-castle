-- Existing Rainbow Castle database: run this migration once after supabase.sql.
-- New projects already include the same definitions in supabase.sql.
begin;
create table if not exists public.rc_layouts (
 branch integer not null check(branch in (1,2)),
 machine text not null check(machine in ('yellow','red')),
 config jsonb not null check(jsonb_typeof(config)='object' and octet_length(config::text)<=12000),
 primary key(branch,machine)
);
alter table public.rc_layouts enable row level security;
drop policy if exists rc_layouts_select on public.rc_layouts;
drop policy if exists rc_layouts_insert on public.rc_layouts;
drop policy if exists rc_layouts_update on public.rc_layouts;
create policy rc_layouts_select on public.rc_layouts for select to authenticated using(public.rc_role() in ('staff','manager'));
create policy rc_layouts_insert on public.rc_layouts for insert to authenticated with check(public.rc_role()='manager');
create policy rc_layouts_update on public.rc_layouts for update to authenticated using(public.rc_role()='manager') with check(public.rc_role()='manager');
revoke all on public.rc_layouts from anon,authenticated;
grant select,insert,update on public.rc_layouts to authenticated;
commit;
