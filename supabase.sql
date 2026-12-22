-- Rainbow Castle shared database, run once in a new Supabase project.
-- Create Auth users in dashboard, then insert user_id and role into rc_members.
begin;
create table if not exists public.rc_members(
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check(role in ('manager','staff'))
);
alter table public.rc_members enable row level security;
create or replace function public.rc_role() returns text
language sql stable security definer set search_path = '' as $$
  select role from public.rc_members where user_id=auth.uid()
$$;
revoke all on function public.rc_role() from public;
grant execute on function public.rc_role() to authenticated;
create policy rc_members_own on public.rc_members for select to authenticated using (user_id=auth.uid());

create table public.rc_slots(
 id text primary key,
 branch integer not null check(branch in(1,2)),
 machine text not null check(machine in('yellow','red')),
 number integer not null check(number between 1 and 33),
 grade text not null check(grade in('A','B')),
 display_group text not null check(length(display_group) between 1 and 35),
 note text not null default '' check(length(note)<=150),
 items jsonb not null default '[]'::jsonb check(jsonb_typeof(items)='array' and jsonb_array_length(items)<=3),
 unique(branch,machine,number),
 check(id=branch::text||'-'||machine||'-'||number::text),
 check(grade=case when number<=17 or number between 20 and 23 then 'A' else 'B' end)
);
insert into public.rc_slots(id,branch,machine,number,grade,display_group)
select b::text||'-'||m||'-'||n::text,b,m,n,
 case when n<=17 or n between 20 and 23 then 'A' else 'B' end,
 case when n<=4 then 'A-01' when n<=8 then 'A-02' when n<=11 then 'A-03' when n<=17 then 'A-04' when n<=19 then 'B-01' when n<=23 then 'A-05' when n<=27 then 'B-02' else 'B-03' end
from generate_series(1,2) b cross join (values('yellow'),('red')) machines(m) cross join generate_series(1,33) n;

create table public.rc_progress(
 slot_id text primary key references public.rc_slots(id),
 item_id text,
 status text not null check(status in('filled','empty')),
 checked_on date not null default (now() at time zone 'Asia/Seoul')::date,
 updated_at timestamptz not null default now(),
 updated_by uuid references auth.users(id)
);
create table public.rc_shortages(
 id uuid primary key default gen_random_uuid(),
 slot_id text not null references public.rc_slots(id),
 item_id text not null,
 rank integer not null check(rank between 1 and 3),
 name text not null check(length(name)<=80),
 image text not null default '' check(length(image)<=240000),
 created_at timestamptz not null default now(),
 created_by uuid references auth.users(id),
 resolved_at timestamptz,
 resolved_by uuid references auth.users(id)
);
create unique index rc_open_request_unique on public.rc_shortages(slot_id,item_id) where resolved_at is null;
alter table public.rc_slots enable row level security;
alter table public.rc_progress enable row level security;
alter table public.rc_shortages enable row level security;
create policy rc_slots_select on public.rc_slots for select to authenticated using(public.rc_role() in('staff','manager'));
create policy rc_slots_edit on public.rc_slots for update to authenticated using(public.rc_role()='manager') with check(public.rc_role()='manager');
create policy rc_progress_select on public.rc_progress for select to authenticated using(public.rc_role() in('staff','manager'));
create policy rc_shortages_select on public.rc_shortages for select to authenticated using(public.rc_role() in('staff','manager'));
-- Only permitted columns may be changed by a manager; a staff member cannot alter slot plans.
revoke all on public.rc_members,public.rc_slots,public.rc_progress,public.rc_shortages from anon,authenticated;
grant select on public.rc_members,public.rc_slots,public.rc_progress,public.rc_shortages to authenticated;
grant update(display_group,note,items) on public.rc_slots to authenticated;

create or replace function public.rc_validate_items() returns trigger language plpgsql set search_path='' as $$
declare it jsonb;
begin
  for it in select value from jsonb_array_elements(new.items) loop
    if jsonb_typeof(it)<>'object' or coalesce(it->>'id','')='' or length(it->>'id')>100
      or coalesce(it->>'name','')='' or length(it->>'name')>80
      or length(coalesce(it->>'color',''))>40 or length(coalesce(it->>'location',''))>80
      or length(coalesce(it->>'image',''))>240000
      or (coalesce(it->>'image','')<>'' and it->>'image' !~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$')
    then raise exception 'Invalid product'; end if;
  end loop;
  if (select count(distinct x->>'id') from jsonb_array_elements(new.items) x)<>jsonb_array_length(new.items)
    then raise exception 'Duplicate product IDs'; end if;
  return new;
end $$;
create trigger rc_items_validate before update of items on public.rc_slots for each row execute function public.rc_validate_items();

create or replace function public.rc_report_missing(p_slot text,p_item text) returns void
language plpgsql security definer set search_path='' as $$
declare item jsonb; pos bigint;
begin
 if coalesce(public.rc_role(),'') not in('manager','staff') then raise exception 'Not authorized'; end if;
 select x.value,x.ordinality into item,pos from public.rc_slots s, jsonb_array_elements(s.items) with ordinality x where s.id=p_slot and x.value->>'id'=p_item;
 if item is null then raise exception '상품이 변경되었습니다. 새로고침하세요.'; end if;
 insert into public.rc_shortages(slot_id,item_id,rank,name,image,created_by)
 values(p_slot,p_item,pos::integer,item->>'name',coalesce(item->>'image',''),auth.uid())
 on conflict(slot_id,item_id) where resolved_at is null do nothing;
end $$;
create or replace function public.rc_record_progress(p_slot text,p_item text,p_status text) returns void
language plpgsql security definer set search_path='' as $$
declare plan jsonb;
begin
 if coalesce(public.rc_role(),'') not in('manager','staff') then raise exception 'Not authorized'; end if;
 select items into plan from public.rc_slots where id=p_slot;
 if plan is null or jsonb_array_length(plan)=0 then raise exception '상품 미등록'; end if;
 if p_status='filled' then
   if not exists(select 1 from jsonb_array_elements(plan) x where x->>'id'=p_item) or exists(select 1 from public.rc_shortages a where a.slot_id=p_slot and a.item_id=p_item and a.resolved_at is null) then raise exception '상품/재고 상태를 다시 확인하세요.'; end if;
 elsif p_status='empty' then
   if exists(select 1 from jsonb_array_elements(plan) x where not exists(select 1 from public.rc_shortages a where a.slot_id=p_slot and a.item_id=x->>'id' and a.resolved_at is null)) then raise exception '각 상품의 재고 확인 필요'; end if;
   p_item=null;
 else raise exception 'Invalid status'; end if;
 insert into public.rc_progress(slot_id,item_id,status,checked_on,updated_at,updated_by)
 values(p_slot,p_item,p_status,(now() at time zone 'Asia/Seoul')::date,now(),auth.uid())
 on conflict(slot_id) do update set item_id=excluded.item_id,status=excluded.status,checked_on=excluded.checked_on,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
end $$;
create or replace function public.rc_resolve_missing(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if coalesce(public.rc_role(),'')<>'manager' then raise exception 'Not authorized'; end if;
 update public.rc_shortages set resolved_at=now(),resolved_by=auth.uid() where id=p_id and resolved_at is null;
end $$;
revoke all on function public.rc_report_missing(text,text),public.rc_record_progress(text,text,text),public.rc_resolve_missing(uuid) from public;
grant execute on function public.rc_report_missing(text,text),public.rc_record_progress(text,text,text),public.rc_resolve_missing(uuid) to authenticated;
commit;

-- Dashboard > Authentication > Users: create separate owner/employee accounts.
-- Dashboard > SQL editor: replace the example UUIDs with actual Auth user IDs (no passwords in SQL).
-- insert into public.rc_members(user_id,role) values ('actual-owner-uuid','manager'),('actual-staff-uuid','staff');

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
-- V5: Run once on an existing Rainbow Castle Supabase database.
-- A public signup is a request only. Bootstrap the FIRST manager manually in
-- rc_members using their confirmed Supabase Auth user UUID, as in README.
begin;
alter table public.rc_members add column if not exists branch integer check(branch in (1,2));
create table if not exists public.rc_join_requests (
 user_id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null check(length(display_name) between 1 and 40),
 requested_role text not null check(requested_role in ('staff','manager')),
 branch integer check(branch in (1,2)),
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 created_at timestamptz not null default now(),
 decided_at timestamptz,
 decided_by uuid references auth.users(id)
);
alter table public.rc_join_requests enable row level security;
revoke all on public.rc_join_requests from anon,authenticated;
grant select on public.rc_join_requests to authenticated;
drop policy if exists rc_join_requests_read on public.rc_join_requests;
create policy rc_join_requests_read on public.rc_join_requests for select to authenticated
 using(user_id=auth.uid() or public.rc_role()='manager');
create or replace function public.rc_request_access(p_name text,p_role text,p_branch integer)
returns text language plpgsql security definer set search_path='' as $$
declare result text;
begin
 if auth.uid() is null then raise exception 'Login required'; end if;
 if p_role not in ('staff','manager') or p_name is null or char_length(trim(p_name)) not between 1 and 40 or (p_role='staff' and p_branch is not null and p_branch not in (1,2)) then raise exception 'Invalid request'; end if;
 if exists(select 1 from public.rc_members where user_id=auth.uid()) then return 'approved'; end if;
 insert into public.rc_join_requests(user_id,display_name,requested_role,branch)
 values(auth.uid(),trim(p_name),p_role,case when p_role='staff' then p_branch else null end)
 on conflict(user_id) do nothing;
 select status into result from public.rc_join_requests where user_id=auth.uid();
 return result;
end $$;
create or replace function public.rc_decide_access(p_user uuid,p_allow boolean)
returns void language plpgsql security definer set search_path='' as $$
declare req public.rc_join_requests%rowtype;
begin
 if coalesce(public.rc_role(),'')<>'manager' then raise exception 'Not authorized'; end if;
 select * into req from public.rc_join_requests where user_id=p_user and status='pending' for update;
 if not found then raise exception 'No pending request'; end if;
 if p_allow then
  insert into public.rc_members(user_id,role,branch) values(req.user_id,req.requested_role,req.branch) on conflict(user_id) do nothing;
 end if;
 update public.rc_join_requests set status=case when p_allow then 'approved' else 'rejected' end,decided_at=now(),decided_by=auth.uid() where user_id=req.user_id;
end $$;
revoke all on function public.rc_request_access(text,text,integer),public.rc_decide_access(uuid,boolean) from public;
grant execute on function public.rc_request_access(text,text,integer),public.rc_decide_access(uuid,boolean) to authenticated;

-- Optional cost is validated for all new writes, not just the UI.
create or replace function public.rc_validate_unit_cost() returns trigger language plpgsql set search_path='' as $$
declare item jsonb; price numeric;
begin
 for item in select value from jsonb_array_elements(new.items) loop
  if item->'unit_cost' is null or item->'unit_cost'='null'::jsonb then continue; end if;
  if jsonb_typeof(item->'unit_cost')<>'number' then raise exception 'Invalid unit cost'; end if;
  price=(item->>'unit_cost')::numeric;
  if price<>trunc(price) or price<1 or price>100000000 then raise exception 'Invalid unit cost'; end if;
  if new.machine='red' and new.grade<>(case when price<10000 then 'A' else 'B' end) then raise exception 'Red grade does not match unit cost'; end if;
  if new.machine='yellow' and price not between 9500 and 10500 then raise exception 'Yellow unit cost must be 9500 to 10500'; end if;
 end loop;
 return new;
end $$;
drop trigger if exists rc_unit_cost_validate on public.rc_slots;
create trigger rc_unit_cost_validate before insert or update of items on public.rc_slots for each row execute function public.rc_validate_unit_cost();

commit;

-- V5 production API hardening; new databases only, included here.
begin;
create schema if not exists rc_private;
revoke all on schema rc_private from public,anon;
grant usage on schema rc_private to authenticated;
alter function public.rc_role() set schema rc_private;
revoke all on function rc_private.rc_role() from public,anon,authenticated;
grant execute on function rc_private.rc_role() to authenticated;
create function public.rc_role() returns text language sql stable security invoker set search_path='' as $$ select rc_private.rc_role() $$;
revoke all on function public.rc_role() from public,anon,authenticated;
grant execute on function public.rc_role() to authenticated;
alter function public.rc_report_missing(text,text) set schema rc_private;
revoke all on function rc_private.rc_report_missing(text,text) from public,anon,authenticated;
grant execute on function rc_private.rc_report_missing(text,text) to authenticated;
create function public.rc_report_missing(p_slot text,p_item text) returns void language sql security invoker set search_path='' as $$ select rc_private.rc_report_missing(p_slot,p_item) $$;
revoke all on function public.rc_report_missing(text,text) from public,anon,authenticated;
grant execute on function public.rc_report_missing(text,text) to authenticated;
alter function public.rc_record_progress(text,text,text) set schema rc_private;
revoke all on function rc_private.rc_record_progress(text,text,text) from public,anon,authenticated;
grant execute on function rc_private.rc_record_progress(text,text,text) to authenticated;
create function public.rc_record_progress(p_slot text,p_item text,p_status text) returns void language sql security invoker set search_path='' as $$ select rc_private.rc_record_progress(p_slot,p_item,p_status) $$;
revoke all on function public.rc_record_progress(text,text,text) from public,anon,authenticated;
grant execute on function public.rc_record_progress(text,text,text) to authenticated;
alter function public.rc_resolve_missing(uuid) set schema rc_private;
revoke all on function rc_private.rc_resolve_missing(uuid) from public,anon,authenticated;
grant execute on function rc_private.rc_resolve_missing(uuid) to authenticated;
create function public.rc_resolve_missing(p_id uuid) returns void language sql security invoker set search_path='' as $$ select rc_private.rc_resolve_missing(p_id) $$;
revoke all on function public.rc_resolve_missing(uuid) from public,anon,authenticated;
grant execute on function public.rc_resolve_missing(uuid) to authenticated;
alter function public.rc_request_access(text,text,integer) set schema rc_private;
revoke all on function rc_private.rc_request_access(text,text,integer) from public,anon,authenticated;
grant execute on function rc_private.rc_request_access(text,text,integer) to authenticated;
create function public.rc_request_access(p_name text,p_role text,p_branch integer) returns text language sql security invoker set search_path='' as $$ select rc_private.rc_request_access(p_name,p_role,p_branch) $$;
revoke all on function public.rc_request_access(text,text,integer) from public,anon,authenticated;
grant execute on function public.rc_request_access(text,text,integer) to authenticated;
alter function public.rc_decide_access(uuid,boolean) set schema rc_private;
revoke all on function rc_private.rc_decide_access(uuid,boolean) from public,anon,authenticated;
grant execute on function rc_private.rc_decide_access(uuid,boolean) to authenticated;
create function public.rc_decide_access(p_user uuid,p_allow boolean) returns void language sql security invoker set search_path='' as $$ select rc_private.rc_decide_access(p_user,p_allow) $$;
revoke all on function public.rc_decide_access(uuid,boolean) from public,anon,authenticated;
grant execute on function public.rc_decide_access(uuid,boolean) to authenticated;
revoke execute on function public.rc_validate_items(),public.rc_validate_unit_cost() from public,anon,authenticated;
alter policy rc_members_own on public.rc_members using (user_id=(select auth.uid()));
alter policy rc_join_requests_read on public.rc_join_requests using (user_id=(select auth.uid()) or (select public.rc_role())='manager');
create index if not exists rc_join_requests_decided_by_idx on public.rc_join_requests(decided_by);
create index if not exists rc_progress_updated_by_idx on public.rc_progress(updated_by);
create index if not exists rc_shortages_created_by_idx on public.rc_shortages(created_by);
create index if not exists rc_shortages_resolved_by_idx on public.rc_shortages(resolved_by);

commit;

-- Login alias: no email or password stored here. Map the confirmed auth UUID separately.
begin;
create table if not exists public.rc_login_aliases (
 alias text primary key check(alias ~ '^[0-9]{4,12}$'),
 user_id uuid unique not null references auth.users(id) on delete cascade
);
alter table public.rc_login_aliases enable row level security;
revoke all on public.rc_login_aliases from public,anon,authenticated;
grant select on public.rc_login_aliases to service_role;
create policy rc_alias_owner_read on public.rc_login_aliases for select to authenticated using(user_id=(select auth.uid()));
grant select(alias,user_id) on public.rc_login_aliases to authenticated;
revoke select on public.rc_login_aliases from service_role;
commit;


-- V7 shared catalog and display guide
begin;
-- V7 additive catalogue, reference photos and grouped shortage identity.
create table public.rc_products(
 id text primary key check(length(id) between 1 and 100),
 name text not null check(length(trim(name)) between 1 and 80),
 color text not null default '' check(length(color)<=40),
 location text not null default '' check(length(location)<=80),
 image text not null default '' check(length(image)<=240000 and (image='' or image ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$')),
 unit_cost integer check(unit_cost between 1 and 100000000),
 created_at timestamptz not null default now()
);
alter table public.rc_products enable row level security;
revoke all on public.rc_products from public,anon,authenticated;
grant select,insert on public.rc_products to authenticated;
grant update(name,color,location,image,unit_cost) on public.rc_products to authenticated;
create policy rc_products_read on public.rc_products for select to authenticated using((select public.rc_role())='manager');
create policy rc_products_insert on public.rc_products for insert to authenticated with check((select public.rc_role())='manager');
create policy rc_products_update on public.rc_products for update to authenticated using((select public.rc_role())='manager') with check((select public.rc_role())='manager');
create table public.rc_guides(
 branch integer not null check(branch in(1,2)),machine text not null check(machine in('yellow','red')),
 image text not null default '' check(length(image)<=900000 and (image='' or image ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$')),
 note text not null default '' check(length(note)<=500),updated_at timestamptz not null default now(),
 primary key(branch,machine)
);
alter table public.rc_guides enable row level security;
revoke all on public.rc_guides from public,anon,authenticated;
grant select,insert,update on public.rc_guides to authenticated;
create policy rc_guides_read on public.rc_guides for select to authenticated using((select public.rc_role()) in ('staff','manager'));
create policy rc_guides_insert on public.rc_guides for insert to authenticated with check((select public.rc_role())='manager');
create policy rc_guides_update on public.rc_guides for update to authenticated using((select public.rc_role())='manager') with check((select public.rc_role())='manager');
create or replace function public.rc_catalog_hydrate() returns trigger language plpgsql set search_path='' as $$
declare it jsonb; prod public.rc_products%rowtype; result jsonb:='[]'::jsonb;
begin
 for it in select value from jsonb_array_elements(new.items) loop
  if coalesce(it->>'catalog_id','')<>'' then
   select * into prod from public.rc_products where id=it->>'catalog_id';
   if not found then raise exception '등록된 상품을 찾을 수 없습니다'; end if;
   if exists(select 1 from jsonb_array_elements(result) x where x->>'catalog_id'=prod.id) then raise exception '같은 상품이 이미 등록되어 있습니다';end if;
   it:=it||jsonb_build_object('name',prod.name,'image',prod.image,'color',prod.color,'location',prod.location,'unit_cost',prod.unit_cost);
  end if;
  result:=result||jsonb_build_array(it);
 end loop;
 new.items:=result;return new;
end $$;
revoke all on function public.rc_catalog_hydrate() from public,anon,authenticated;
create trigger rc_a_catalog_hydrate before insert or update of items on public.rc_slots for each row execute function public.rc_catalog_hydrate();
create or replace function public.rc_catalog_sync() returns trigger language plpgsql set search_path='' as $$
begin
 update public.rc_slots set items=items where items @> jsonb_build_array(jsonb_build_object('catalog_id',new.id));
 return new;
end $$;
revoke all on function public.rc_catalog_sync() from public,anon,authenticated;
create trigger rc_catalog_sync after update on public.rc_products for each row execute function public.rc_catalog_sync();
alter table public.rc_shortages add column catalog_id text references public.rc_products(id);
create index rc_shortages_catalog_idx on public.rc_shortages(catalog_id);
create function public.rc_shortage_catalog() returns trigger language plpgsql set search_path='' as $$
begin
 select x->>'catalog_id' into new.catalog_id from public.rc_slots s cross join lateral jsonb_array_elements(s.items) x where s.id=new.slot_id and x->>'id'=new.item_id;
 return new;
end $$;
revoke all on function public.rc_shortage_catalog() from public,anon,authenticated;
create trigger rc_shortage_catalog before insert on public.rc_shortages for each row execute function public.rc_shortage_catalog();


commit;
