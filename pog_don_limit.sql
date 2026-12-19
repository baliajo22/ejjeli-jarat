-- Éjjeli Járat – pogácsát csak legalább 30-as szintű, legalább 3 napja céhtag karakter fizethet be a céhkasszába.
-- A belépés idejét a szerver jegyzi fel a saját órája szerint (a vezető mentésében tárolt dátum átírható volna).
-- Többször is nyugodtan lefuttatható. Forint-befizetést nem érint.

-- 1) Mikor lépett be a karakter a jelenlegi céhébe
create table if not exists public.ej_guild_join (
  char_id   text primary key references public.characters(id) on delete cascade,
  leader_ch text not null,
  joined_at timestamptz not null default now()
);
alter table public.ej_guild_join enable row level security;   -- nincs policy: kliens nem olvassa, nem írja
revoke all on public.ej_guild_join from anon, authenticated;

-- 2) Mentéskor: ha megváltozik, melyik céhben van, új belépési idő (a szerver órája szerint)
create or replace function public.ej_track_guild_join() returns trigger
language plpgsql security definer set search_path = public as $$
declare nl text; ol text;
begin
  nl := nullif(new.data #>> '{memberOf,leaderCid}', '');
  ol := case when tg_op = 'UPDATE' then nullif(old.data #>> '{memberOf,leaderCid}', '') else null end;
  if nl is null then
    delete from public.ej_guild_join where char_id = new.id;
  elsif nl is distinct from ol or not exists (select 1 from public.ej_guild_join j where j.char_id = new.id and j.leader_ch = nl) then
    -- vezetőváltás: a régi vezető a saját céhében marad tag, nála nem indul újra a 3 nap
    insert into public.ej_guild_join (char_id, leader_ch, joined_at)
    values (new.id, nl, case when tg_op = 'UPDATE' and old.data -> 'guild' is not null and jsonb_typeof(old.data -> 'guild') = 'object'
                                  and new.data #>> '{guildMoved,to}' = nl then timestamptz '2000-01-01' else now() end)
    on conflict (char_id) do update set leader_ch = excluded.leader_ch, joined_at = excluded.joined_at
    where public.ej_guild_join.leader_ch is distinct from excluded.leader_ch;
  end if;
  return new;
end $$;

drop trigger if exists ej_track_guild_join on public.characters;
create trigger ej_track_guild_join after insert or update of data on public.characters
  for each row execute function public.ej_track_guild_join();

-- 3) A mostani tagok: a vezető mentésében lévő belépési idő (ha nincs, régi tagnak számít)
insert into public.ej_guild_join (char_id, leader_ch, joined_at)
select c.id, c.data #>> '{memberOf,leaderCid}',
       coalesce(
         (select case when (m->>'since') ~ '^\d+(\.\d+)?$' and (m->>'since')::numeric > 0
                      then least(now(), to_timestamp((m->>'since')::numeric / 1000.0))
                      else timestamptz '2000-01-01' end
            from public.characters l, jsonb_array_elements(coalesce(l.data #> '{guild,members}', '[]'::jsonb)) m
           where l.id = c.data #>> '{memberOf,leaderCid}' and m->>'cid' = c.id
           limit 1),
         now())
from public.characters c
where nullif(c.data #>> '{memberOf,leaderCid}', '') is not null
on conflict (char_id) do nothing;

-- 4) Mehet-e pogácsa-befizetés: a vezető saját magának mindig; tagnál 30. szint + 3 nap tagság ugyanabban a céhben
create or replace function public.ej_pog_don_ok(p_from text, p_leader text) returns boolean
language sql stable security definer set search_path = public as $$
  select p_from = p_leader
      or (exists (select 1 from public.characters c where c.id = p_from and c.level >= 30)
          and exists (select 1 from public.ej_guild_join j
                       where j.char_id = p_from and j.leader_ch = p_leader
                         and j.joined_at <= now() - interval '3 days'));
$$;
grant execute on function public.ej_pog_don_ok(text, text) to authenticated;

-- 5) A befizetés szabálya
drop policy if exists "gd insert" on public.guild_donations;
create policy "gd insert" on public.guild_donations for insert to authenticated with check (
  from_user = auth.uid()
  and exists (select 1 from public.characters c where c.id = from_char and c.user_id = auth.uid())
  and (currency <> 'pog' or public.ej_pog_don_ok(from_char, leader_char)));
