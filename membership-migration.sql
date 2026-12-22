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
  if new.machine='red' and new.grade<>case when price<10000 then 'A' else 'B' end then raise exception 'Red grade does not match unit cost'; end if;
  if new.machine='yellow' and price not between 9500 and 10500 then raise exception 'Yellow unit cost must be 9500 to 10500'; end if;
 end loop;
 return new;
end $$;
drop trigger if exists rc_unit_cost_validate on public.rc_slots;
create trigger rc_unit_cost_validate before insert or update of items on public.rc_slots for each row execute function public.rc_validate_unit_cost();

commit;
