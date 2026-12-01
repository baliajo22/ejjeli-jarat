-- Éjjeli Járat – céhrangok: tisztek és a vezetőség átadása
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run   (egyszer kell; a régi játékverzióval is működik)

-- a hívó játékos valamelyik hőse tiszt-e ebben a céhben (a vezető mentésében: guild.officers, és tényleg tag)
create or replace function public.ej_is_officer(leader text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.characters l join public.characters o on o.user_id = auth.uid()
     where l.id = leader
       and coalesce(l.data->'guild'->'officers', '[]'::jsonb) ? o.id
       and coalesce(l.data->'guild'->'members', '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', o.id)));
$$;
revoke all on function public.ej_is_officer(text) from public, anon;
grant execute on function public.ej_is_officer(text) to authenticated;

-- hadüzenet: a vezető mellett a tiszt is küldhet a céh nevében
drop policy if exists "gw insert" on public.guild_wars;
create policy "gw insert" on public.guild_wars for insert to authenticated with check (
  created_by = auth.uid() and status = 'pending' and result is null and starts_at >= now() + interval '11 hours'
  and (exists (select 1 from public.characters c where c.id = atk_ch and c.user_id = auth.uid()) or public.ej_is_officer(atk_ch)));

-- meghívó: a tiszt a vezető nevében hív meg (a meghívó a vezetőé marad)
drop policy if exists "gi read"   on public.guild_invites;
drop policy if exists "gi insert" on public.guild_invites;
drop policy if exists "gi delete" on public.guild_invites;
create policy "gi read"   on public.guild_invites for select to authenticated using (
  from_user = auth.uid() or to_user = auth.uid() or public.ej_is_officer(from_char));
create policy "gi insert" on public.guild_invites for insert to authenticated with check (
  (from_user = auth.uid() and exists (select 1 from public.characters c where c.id = from_char and c.user_id = auth.uid()))
  or (public.ej_is_officer(from_char) and from_user = (select c.user_id from public.characters c where c.id = from_char)));
create policy "gi delete" on public.guild_invites for delete to authenticated using (
  from_user = auth.uid() or to_user = auth.uid() or public.ej_is_officer(from_char));

-- a tisztek kérései (fejlesztés a kasszából); a vezető játéka teljesíti a következő belépéskor
create table if not exists public.guild_requests (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  leader_user uuid not null,
  from_char   text not null references public.characters(id) on delete cascade,
  from_user   uuid not null default auth.uid(),
  from_name   text,
  kind        text not null check (kind in ('upg')),
  arg         text,
  created_at  timestamptz not null default now()
);
create index if not exists guild_requests_leader_idx on public.guild_requests(leader_user);
alter table public.guild_requests enable row level security;
drop policy if exists "gq read"   on public.guild_requests;
drop policy if exists "gq insert" on public.guild_requests;
drop policy if exists "gq delete" on public.guild_requests;
create policy "gq read"   on public.guild_requests for select to authenticated using (from_user = auth.uid() or leader_user = auth.uid());
create policy "gq insert" on public.guild_requests for insert to authenticated with check (
  from_user = auth.uid()
  and exists (select 1 from public.characters c where c.id = from_char and c.user_id = auth.uid())
  and public.ej_is_officer(leader_char)
  and leader_user = (select c.user_id from public.characters c where c.id = leader_char));
create policy "gq delete" on public.guild_requests for delete to authenticated using (from_user = auth.uid() or leader_user = auth.uid());
grant select, insert, delete on public.guild_requests to authenticated;

-- vezetőség átadása: a régi vezető kezdeményezi, az új vezető játéka a következő belépéskor átveszi
create table if not exists public.guild_transfers (
  id          bigint generated always as identity primary key,
  from_char   text not null references public.characters(id) on delete cascade,
  from_user   uuid not null default auth.uid(),
  from_name   text,
  to_char     text not null references public.characters(id) on delete cascade,
  to_user     uuid not null,
  to_name     text,
  guild_name  text,
  status      text not null default 'pending' check (status in ('pending','done','cancelled')),
  created_at  timestamptz not null default now(),
  done_at     timestamptz
);
create index if not exists guild_transfers_to_idx on public.guild_transfers(to_user, status);
alter table public.guild_transfers enable row level security;
drop policy if exists "gt read"   on public.guild_transfers;
drop policy if exists "gt insert" on public.guild_transfers;
drop policy if exists "gt update" on public.guild_transfers;
create policy "gt read"   on public.guild_transfers for select to authenticated using (from_user = auth.uid() or to_user = auth.uid());
create policy "gt insert" on public.guild_transfers for insert to authenticated with check (
  from_user = auth.uid() and status = 'pending'
  and exists (select 1 from public.characters c where c.id = from_char and c.user_id = auth.uid()));
-- a régi vezető visszavonhatja, az új vezető lezárhatja
create policy "gt update" on public.guild_transfers for update to authenticated
  using (status = 'pending' and (from_user = auth.uid() or to_user = auth.uid()))
  with check ((from_user = auth.uid() and status = 'cancelled') or (to_user = auth.uid() and status = 'done'));
grant select, insert, update on public.guild_transfers to authenticated;
