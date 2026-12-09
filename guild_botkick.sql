-- Éjjeli Járat – a tisztek a gépi tagokat („Tag”) is kirúghatják, nem csak a játékosokat
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run (egyszer kell)
--
-- A gépi tagok a vezető mentésében vannak. A szerver kiveszi a tagot a vezető mentéséből, és naplózza.
-- Ha a vezető közben játszik, és a játéka még a régi tagnévsort mentené vissza, a mentéskor a szerver
-- ismét kiveszi a kirúgott gépi tagot (ehhez kell a napló).

create table if not exists public.guild_botkick_log (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  gname       text,
  member_id   text not null,
  member_name text,
  by_char     text,
  by_name     text,
  created_at  timestamptz not null default now()
);
create index if not exists guild_botkick_log_leader_idx on public.guild_botkick_log(leader_char, created_at);
alter table public.guild_botkick_log enable row level security;
drop policy if exists "gbk read" on public.guild_botkick_log;
create policy "gbk read" on public.guild_botkick_log for select to authenticated using (
  exists (select 1 from public.characters c where c.id = leader_char and c.user_id = auth.uid()) or public.ej_is_officer(leader_char));
grant select on public.guild_botkick_log to authenticated;

create or replace function public.ej_guild_botkick(leader text, mid text, by_char text) returns json
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare d jsonb; g jsonb; m jsonb; nm text; mn text;
begin
  if not exists (select 1 from public.characters o where o.id = by_char and o.user_id = auth.uid()) then
    raise exception 'EJ_KICK: ez nem a te hősöd'; end if;
  select data into d from public.characters where id = leader for update;
  g := d->'guild';
  if g is null then raise exception 'EJ_KICK: nincs ilyen céh'; end if;
  if not (coalesce(g->'officers', '[]'::jsonb) ? by_char
          and coalesce(g->'members', '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', by_char))) then
    raise exception 'EJ_KICK: csak tiszt rúghat ki'; end if;
  select x into m from jsonb_array_elements(coalesce(g->'members', '[]'::jsonb)) x where x->>'id' = mid limit 1;
  if m is null then raise exception 'EJ_KICK: ez a tag már nincs a céhben'; end if;
  if coalesce((m->>'real')::boolean, false) or m ? 'cid' then raise exception 'EJ_KICK: ez nem gépi tag'; end if;
  mn := m->>'name';
  g := jsonb_set(g, '{members}', coalesce((select jsonb_agg(x) from jsonb_array_elements(g->'members') x where x->>'id' <> mid), '[]'::jsonb));
  select name into nm from public.characters where id = by_char;
  perform set_config('ej.gtouch', '1', true);
  update public.characters set data = jsonb_set(data, '{guild}', g) where id = leader;
  perform set_config('ej.gtouch', '', true);
  insert into public.guild_botkick_log(leader_char, gname, member_id, member_name, by_char, by_name)
    values (leader, g->>'name', mid, mn, by_char, nm);
  delete from public.guild_botkick_log where created_at < now() - interval '3 days';
  return json_build_object('id', mid, 'name', mn);
end $$;
revoke all on function public.ej_guild_botkick(text, text, text) from public, anon;
grant execute on function public.ej_guild_botkick(text, text, text) to authenticated;

-- ha a vezető játéka még a régi tagnévsort menti, a szerver újra kiveszi a kirúgott gépi tagot
create or replace function public.ej_guild_botkick_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare g jsonb; ids text[];
begin
  if coalesce(current_setting('ej.gtouch', true), '') = '1' then return new; end if;
  g := new.data->'guild';
  if g is null or jsonb_typeof(g) <> 'object' or jsonb_typeof(g->'members') <> 'array' then return new; end if;
  select array_agg(member_id) into ids from public.guild_botkick_log
   where leader_char = new.id and created_at > now() - interval '3 days' and coalesce(gname, '') = coalesce(g->>'name', '');
  if ids is null then return new; end if;
  if exists (select 1 from jsonb_array_elements(g->'members') x where x->>'id' = any(ids)) then
    g := jsonb_set(g, '{members}', coalesce((select jsonb_agg(x) from jsonb_array_elements(g->'members') x where not (x->>'id' = any(ids))), '[]'::jsonb));
    new.data := jsonb_set(new.data, '{guild}', g);
  end if;
  return new;
end $$;
drop trigger if exists ej_guild_botkick_guard on public.characters;
create trigger ej_guild_botkick_guard before update of data on public.characters
  for each row execute function public.ej_guild_botkick_guard();
