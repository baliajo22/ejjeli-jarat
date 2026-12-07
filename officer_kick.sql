-- Éjjeli Járat – a tisztek kirúghatják a sima tagokat, a többi tisztet nem
-- Supabase: SQL Editor -> New query -> illeszd be -> Run. Többször is lefuttatható.
-- (A tisztek törlési jogát a guild_roles.sql már megadta; ez csak azt tiltja meg, hogy tisztet rúgjanak ki.)
create or replace function public.ej_officer_kick_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- a vezető (from_user) és maga a tag (to_user, kilépés) bármikor törölhet
  if auth.uid() is null or old.from_user = auth.uid() or old.to_user = auth.uid() then return old; end if;
  -- tiszt törölne: tisztet nem rúghat ki
  if exists (select 1 from public.characters l where l.id = old.from_char
             and coalesce(l.data->'guild'->'officers', '[]'::jsonb) ? old.to_char) then
    raise exception 'Tisztet csak a vezető rúghat ki.';
  end if;
  return old;
end $$;
drop trigger if exists ej_officer_kick_guard on public.guild_invites;
create trigger ej_officer_kick_guard before delete on public.guild_invites for each row execute function public.ej_officer_kick_guard();
