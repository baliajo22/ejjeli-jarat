-- Éjjeli Járat – moderálás: jelentések és letiltások (Google Play-követelmény)
-- Supabase: SQL Editor -> New query -> illeszd be -> Run. Többször is lefuttatható. A meglévő adatokhoz nem nyúl.

create table if not exists public.admin_users (user_id uuid primary key);
alter table public.admin_users enable row level security;

-- 1) Jelentések: a játékos csak beküldeni tud, olvasni senki (csak az admin az irányítópulton)
create table if not exists public.reports (
  id            bigint generated always as identity primary key,
  created_at    timestamptz not null default now(),
  reporter_user uuid not null default auth.uid(),
  reporter_char text,
  target_char   text not null,
  target_name   text,
  msg_id        bigint,
  msg_body      text check (msg_body is null or char_length(msg_body) <= 500),
  reason        text not null check (reason in ('sertes','zaklatas','spam','csalas','nev','egyeb')),
  status        text not null default 'open' check (status in ('open','done'))
);
alter table public.reports enable row level security;
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports for insert to authenticated with check (reporter_user = auth.uid());

-- napi legfeljebb 20 jelentés fiókonként (spam ellen)
create or replace function public.ej_reports_limit() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.reports where reporter_user = new.reporter_user and created_at > now() - interval '1 day') >= 20 then
    raise exception 'túl sok jelentés';
  end if;
  return new;
end $$;
drop trigger if exists ej_reports_limit on public.reports;
create trigger ej_reports_limit before insert on public.reports for each row execute function public.ej_reports_limit();

-- 2) Letiltások: a saját listádat látod és szerkeszted
create table if not exists public.blocks (
  blocker_user uuid not null default auth.uid(),
  blocked_char text not null,
  created_at   timestamptz not null default now(),
  primary key (blocker_user, blocked_char)
);
alter table public.blocks enable row level security;
drop policy if exists blocks_own on public.blocks;
create policy blocks_own on public.blocks for all to authenticated using (blocker_user = auth.uid()) with check (blocker_user = auth.uid());

-- 3) Akit letiltottál, az nem tud neked postát küldeni (a céhes chatben csak te nem látod)
create or replace function public.ej_block_check() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.kind in ('dm','friend') and new.to_user is not null and exists (
       select 1 from public.blocks b where b.blocker_user = new.to_user and b.blocked_char = new.from_char) then
    raise exception 'blocked';
  end if;
  return new;
end $$;
drop trigger if exists ej_block_check on public.messages;
create trigger ej_block_check before insert on public.messages for each row execute function public.ej_block_check();

-- 4) Admin: jelentés lezárása (az irányítópultról)
create or replace function public.ej_report_done(rid bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.admin_users where user_id = auth.uid()) then raise exception 'nincs jogosultság'; end if;
  update public.reports set status = 'done' where id = rid;
end $$;
revoke all on function public.ej_report_done(bigint) from public, anon;
grant execute on function public.ej_report_done(bigint) to authenticated;
