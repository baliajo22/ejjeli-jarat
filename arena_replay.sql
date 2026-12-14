-- Éjjeli Járat – aréna-visszajátszás: a postában visszanézheted, hogyan támadtak meg
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run (egyszer kell; a régi játékverzió nem használja, nem zavarja)
-- Csak egy új tábla: a támadó játéka elmenti a harc lefolyását (nevek, kaszt, szint, életerő, a csapások listája).
-- A régieket (7 napnál idősebb) magától törli, így kevés helyet foglal.

create table if not exists public.arena_replay (
  id          bigint generated always as identity primary key,
  attacker_id text not null references public.characters(id) on delete cascade,
  defender_id text not null,
  created_at  timestamptz not null default now(),
  data        jsonb not null
);
create index if not exists arena_replay_def_idx on public.arena_replay(defender_id, created_at desc);
create index if not exists arena_replay_at_idx on public.arena_replay(created_at);
alter table public.arena_replay enable row level security;

drop policy if exists "replay insert" on public.arena_replay;
create policy "replay insert" on public.arena_replay for insert to authenticated with check (
  exists (select 1 from public.characters c where c.id = attacker_id and c.user_id = auth.uid())
  and octet_length(data::text) < 60000);

drop policy if exists "replay read" on public.arena_replay;
create policy "replay read" on public.arena_replay for select to authenticated using (
  exists (select 1 from public.characters c where c.id in (attacker_id, defender_id) and c.user_id = auth.uid()));

grant select, insert on public.arena_replay to authenticated;

create or replace function public.ej_replay_cleanup() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.arena_replay where created_at < now() - interval '7 days';
  return null;
end $$;
drop trigger if exists ej_replay_cleanup on public.arena_replay;
create trigger ej_replay_cleanup after insert on public.arena_replay
  for each statement execute function public.ej_replay_cleanup();
