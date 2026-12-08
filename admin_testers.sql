-- Éjjeli Járat – az irányítópulton (admin.html) a Play-es appból játszók listája
-- Supabase: SQL Editor -> New query -> illeszd be -> Run (egyszer kell). Csak admin hívhatja.
-- A játék a hős mentésébe beírja, mikor nyitották meg először / utoljára a Google Play appból (twaFirst / twaLast).
create or replace function public.ej_admin_testers() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.admin_users where user_id = auth.uid()) then
    raise exception 'nincs jogosultság';
  end if;
  return (select coalesce(jsonb_agg(x order by x.elso), '[]') from (
    select c.name, c.level, u.email,
           to_timestamp((c.data->>'twaFirst')::bigint / 1000.0) elso,
           to_timestamp(coalesce((c.data->>'twaLast')::bigint, (c.data->>'twaFirst')::bigint) / 1000.0) utolso
      from public.characters c left join auth.users u on u.id = c.user_id
     where c.data ? 'twaFirst' and (c.data->>'twaFirst') ~ '^[0-9]+$') x);
end $$;
revoke all on function public.ej_admin_testers() from public, anon;
grant execute on function public.ej_admin_testers() to authenticated;
