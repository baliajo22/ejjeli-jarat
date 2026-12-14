-- Éjjeli Járat – a tiszt a friss (még be nem könyvelt) befizetésekből is azonnal fejleszthet
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is futtatható, adatot nem töröl.
--
-- Eddig a tagok befizetését csak a vezető játéka könyvelte be a kasszába, a belépésekor. Mostantól a tiszt
-- fejlesztésekor a szerver előbb bekönyveli a várakozó befizetéseket (kassza + ki mennyit adott), és utána fejleszt.
-- A könyvelésről napló készül (guild_don_book). Ha a vezető játéka egy régebbi állapotot mentene vissza,
-- a szerver a mentéskor hozzáadja a már bekönyvelt összegeket (a donBook jelző alapján, kétszer soha).

-- a tisztek fejlesztésnaplója (ha még nem lenne meg)
create table if not exists public.guild_upg_log (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  gname       text,
  upg         text not null,
  lvl         int  not null,          -- a fejlesztés utáni szint
  ft          numeric not null,
  pog         numeric not null,
  by_char     text,
  by_name     text,
  created_at  timestamptz not null default now()
);
create index if not exists guild_upg_log_leader_idx on public.guild_upg_log(leader_char, created_at);
alter table public.guild_upg_log enable row level security;
drop policy if exists "gul read" on public.guild_upg_log;
create policy "gul read" on public.guild_upg_log for select to authenticated using (
  exists (select 1 from public.characters c where c.id = leader_char and c.user_id = auth.uid()) or public.ej_is_officer(leader_char));
grant select on public.guild_upg_log to authenticated;

create table if not exists public.guild_don_book (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  gname       text,
  ft          numeric not null default 0,
  pog         numeric not null default 0,
  contrib     jsonb not null default '{}'::jsonb,     -- név -> forint
  contrib_pog jsonb not null default '{}'::jsonb,     -- név -> pogácsa
  created_at  timestamptz not null default now()
);
create index if not exists guild_don_book_leader_idx on public.guild_don_book(leader_char, id);
alter table public.guild_don_book enable row level security;
drop policy if exists "gdb read" on public.guild_don_book;
create policy "gdb read" on public.guild_don_book for select to authenticated using (
  exists (select 1 from public.characters c where c.id = leader_char and c.user_id = auth.uid()) or public.ej_is_officer(leader_char));
grant select on public.guild_don_book to authenticated;

-- a név szerinti összegeket hozzáadja egy {név: összeg} objektumhoz
create or replace function public.ej_add_map(m jsonb, add jsonb) returns jsonb
language sql immutable as $$
  select coalesce(m, '{}'::jsonb) || coalesce((select jsonb_object_agg(k, coalesce(public.ej_num(m->k), 0) + public.ej_num(v))
                                              from jsonb_each(coalesce(add, '{}'::jsonb)) x(k, v)), '{}'::jsonb);
$$;

-- a várakozó befizetések bekönyvelése a céh adataiba (a hívó már zárolta a vezető sorát)
create or replace function public.ej_book_donations(leader text, g jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; ft numeric := 0; pg numeric := 0; cf jsonb := '{}'::jsonb; cp jsonb := '{}'::jsonb; bid bigint; nm text;
begin
  for r in delete from public.guild_donations where leader_char = leader
           returning coalesce(from_name, 'Ismeretlen') as fname, amount, coalesce(currency, 'ft') as cur loop
    nm := r.fname;
    if r.cur = 'pog' then pg := pg + r.amount; cp := cp || jsonb_build_object(nm, coalesce(public.ej_num(cp->nm), 0) + r.amount);
    else ft := ft + r.amount; cf := cf || jsonb_build_object(nm, coalesce(public.ej_num(cf->nm), 0) + r.amount); end if;
  end loop;
  if ft = 0 and pg = 0 then return g; end if;
  insert into public.guild_don_book(leader_char, gname, ft, pog, contrib, contrib_pog)
    values (leader, g->>'name', ft, pg, cf, cp) returning id into bid;
  g := g || jsonb_build_object(
    'treasury',   coalesce(public.ej_num(g->'treasury'), 0) + ft,
    'pog',        coalesce(public.ej_num(g->'pog'), 0) + pg,
    'contrib',    public.ej_add_map(g->'contrib', cf),
    'contribPog', public.ej_add_map(g->'contribPog', cp),
    'donBook',    bid);
  return g;
end $$;
revoke all on function public.ej_book_donations(text, jsonb) from public, anon, authenticated;

-- a tiszt fejlesztése: előbb könyvel, utána ellenőriz, levon, szintet emel a vezető mentésében, naplóz
create or replace function public.ej_guild_upgrade(leader text, upg text, by_char text) returns json
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare d jsonb; g jsonb; l int; c numeric; p numeric; t numeric; gp numeric; nm text;
begin
  if upg not in ('kincstar','edzo','klub','fegyver') then raise exception 'EJ_UPG: ismeretlen fejlesztés'; end if;
  if not exists (select 1 from public.characters o where o.id = by_char and o.user_id = auth.uid()) then
    raise exception 'EJ_UPG: ez nem a te hősöd'; end if;
  select data into d from public.characters where id = leader for update;
  g := d->'guild';
  if g is null then raise exception 'EJ_UPG: nincs ilyen céh'; end if;
  if not (coalesce(g->'officers', '[]'::jsonb) ? by_char
          and coalesce(g->'members', '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', by_char))) then
    raise exception 'EJ_UPG: csak tiszt fejleszthet'; end if;
  l := coalesce(public.ej_num(g->'upg'->upg), 0)::int;
  if l >= 30 then raise exception 'EJ_UPG: ez már a legmagasabb szint'; end if;
  if upg = 'klub' and 5 + 2 * l >= 40 then raise exception 'EJ_UPG: a céh már elérte a 40 fős maximumot'; end if;
  c := round(250 * power(l + 1, 2) / 10.0) * 10;          -- ugyanaz, mint a játékban: upgCost
  p := case when l >= 10 then l - 9 else 0 end;            -- upgPog
  g := public.ej_book_donations(leader, g);                -- a friss befizetések is számítanak
  t := coalesce(public.ej_num(g->'treasury'), 0); gp := coalesce(public.ej_num(g->'pog'), 0);
  if t < c or gp < p then raise exception 'EJ_UPG: nincs rá elég a kasszában'; end if;   -- ilyenkor a könyvelés is visszavonódik, a befizetések várnak tovább
  select name into nm from public.characters where id = by_char;
  g := jsonb_set(g, '{upg}', coalesce(g->'upg', '{}'::jsonb) || jsonb_build_object(upg, l + 1));
  g := g || jsonb_build_object('treasury', t - c, 'pog', gp - p);
  perform set_config('ej.gtouch', '1', true);              -- szerveres frissítés, nem játékos-mentés
  update public.characters set data = jsonb_set(data, '{guild}', g) where id = leader;
  perform set_config('ej.gtouch', '', true);
  insert into public.guild_upg_log(leader_char, gname, upg, lvl, ft, pog, by_char, by_name)
    values (leader, g->>'name', upg, l + 1, c, p, by_char, nm);
  delete from public.guild_upg_log where created_at < now() - interval '3 days';
  delete from public.guild_don_book where created_at < now() - interval '60 days';
  return json_build_object('upg', upg, 'lvl', l + 1, 'ft', c, 'pog', p, 'treasury', t - c, 'gpog', gp - p,
                           'contrib', g->'contrib', 'contribPog', g->'contribPog', 'donBook', g->'donBook');
end $$;
revoke all on function public.ej_guild_upgrade(text, text, text) from public, anon;
grant execute on function public.ej_guild_upgrade(text, text, text) to authenticated;

-- ha a vezető játéka régebbi állapotot ment: előbb a bekönyvelt befizetések, utána a tisztek fejlesztései kerülnek vissza
create or replace function public.ej_guild_upg_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record; g jsonb; cur int; ch boolean := false; nb bigint;
begin
  if coalesce(current_setting('ej.gtouch', true), '') = '1' then return new; end if;
  g := new.data->'guild';
  if g is null or jsonb_typeof(g) <> 'object' then return new; end if;
  nb := coalesce(public.ej_num(g->'donBook'), 0)::bigint;
  for r in select * from public.guild_don_book
           where leader_char = new.id and id > nb and coalesce(gname, '') = coalesce(g->>'name', '') order by id loop
    g := g || jsonb_build_object(
      'treasury',   coalesce(public.ej_num(g->'treasury'), 0) + r.ft,
      'pog',        coalesce(public.ej_num(g->'pog'), 0) + r.pog,
      'contrib',    public.ej_add_map(g->'contrib', r.contrib),
      'contribPog', public.ej_add_map(g->'contribPog', r.contrib_pog),
      'donBook',    r.id);
    ch := true;
  end loop;
  for r in select * from public.guild_upg_log
           where leader_char = new.id and created_at > now() - interval '3 days' and coalesce(gname, '') = coalesce(g->>'name', '')
           order by lvl, id loop
    cur := coalesce(public.ej_num(g->'upg'->r.upg), 0)::int;
    if cur < r.lvl then
      g := jsonb_set(g, '{upg}', coalesce(g->'upg', '{}'::jsonb) || jsonb_build_object(r.upg, r.lvl));
      g := g || jsonb_build_object('treasury', greatest(0, coalesce(public.ej_num(g->'treasury'), 0) - r.ft),
                                   'pog', greatest(0, coalesce(public.ej_num(g->'pog'), 0) - r.pog));
      ch := true;
    end if;
  end loop;
  if ch then new.data := jsonb_set(new.data, '{guild}', g); end if;
  return new;
end $$;
drop trigger if exists ej_guild_upg_guard on public.characters;
create trigger ej_guild_upg_guard before update of data on public.characters
  for each row execute function public.ej_guild_upg_guard();
