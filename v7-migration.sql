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

