-- Éjjeli Járat – a céhtagok „utoljára elérhető" ideje
-- Supabase: SQL Editor -> New query -> illeszd be -> Run. Többször is lefuttatható.
-- Egy kis külön tábla, amit a játék 2 percenként frissít, amíg nyitva van (nem érinti a hős mentését).
create table if not exists public.char_seen (
  char_id text primary key references public.characters(id) on delete cascade,
  seen    timestamptz not null default now()
);
alter table public.char_seen enable row level security;
drop policy if exists "seen read" on public.char_seen;
create policy "seen read" on public.char_seen for select to authenticated using (true);

create or replace function public.ej_seen(p_char text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.characters where id = p_char and user_id = auth.uid()) then
    insert into public.char_seen(char_id, seen) values (p_char, now())
    on conflict (char_id) do update set seen = now();
  end if;
end $$;
revoke all on function public.ej_seen(text) from public;
grant execute on function public.ej_seen(text) to authenticated;
