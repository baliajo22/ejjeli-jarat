-- Éjjeli Járat – Eredmények: az eddigi teljesítmény jóváírása (egyszer kell lefuttatni, az Eredmények élesítése előtt vagy után)
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run
-- A játék a következő belépéskor egyszer beolvassa a hős sorát, és a meglévő számlálókhoz a nagyobbik értéket veszi.
--  pontos adat: arénagyőzelmek, kazamata-emeletek (a Mélység nélkül), a város és a céh főgonoszára mért csapások, megnyert céhharcok, játéknapok
--  becslés a szint alapján (óvatosan, alulbecsülve): küldetések, keresett forint, elfogyasztott kávé

create table if not exists public.ach_backfill (
  char_id    text primary key references public.characters(id) on delete cascade,
  user_id    uuid not null,
  life       jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.ach_backfill enable row level security;
drop policy if exists "ab read" on public.ach_backfill;
create policy "ab read" on public.ach_backfill for select to authenticated using (user_id = auth.uid());
grant select on public.ach_backfill to authenticated;

with base as (
  select c.id, c.user_id, greatest(1, c.level) as lvl, c.data as d from public.characters c
), est as (
  -- szintenként: a szintlépéshez kellő XP fele küldetésből jön (óvatos becslés)
  select b.id,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5))                                         as quests,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5 * (5+7.5*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3)) as gold,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5 * 0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))))           as coffee
    from base b, generate_series(1, greatest(1, b.lvl-1)) l
   group by b.id
), dung as (
  select b.id, coalesce((select sum(case when jsonb_typeof(v)='number' then v::text::numeric else 0 end) from jsonb_each(case when jsonb_typeof(b.d->'dungeons')='object' then b.d->'dungeons' else '{}'::jsonb end) x(k,v)),0)
             as floors   -- a Mélység külön számít (A Mélység eredmény), ide nem
    from base b
), boss as (select char_id as id, count(*) as n from public.world_boss_hits group by char_id
), raid as (select char_id as id, count(*) as n from public.guild_raid_hits group by char_id
), days as (select char_id as id, count(distinct (created_at at time zone 'Europe/Budapest')::date) as n from public.events where char_id is not null group by char_id
), gw as (
  select b.id, count(*) as n
    from base b join public.guild_wars w on w.status = 'done' and w.result is not null
   where (coalesce(w.result->'A','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', b.id)) and coalesce((w.result->>'atkWon')::boolean,false))
      or (coalesce(w.result->'D','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', b.id)) and not coalesce((w.result->>'atkWon')::boolean,false))
   group by b.id
)
insert into public.ach_backfill (char_id, user_id, life)
select b.id, b.user_id, jsonb_build_object(
    'quest',     greatest(coalesce(public.ej_num(b.d #> '{petStat,q}'),0), coalesce(e.quests,0))::bigint,
    'arena_win', coalesce(public.ej_num(b.d->'wins'),0)::bigint,
    'dungeon',   coalesce(dg.floors,0)::bigint,
    'boss',      coalesce(bo.n,0),
    'raid',      coalesce(ra.n,0),
    'gwwin',     coalesce(g.n,0),
    'days',      greatest(coalesce(da.n,0), coalesce(public.ej_num(b.d #> '{petStat,days}'),0))::bigint,
    'gold',      coalesce(e.gold,0)::bigint,
    'coffee',    coalesce(e.coffee,0)::bigint)
  from base b
  left join est e on e.id = b.id left join dung dg on dg.id = b.id left join boss bo on bo.id = b.id
  left join raid ra on ra.id = b.id left join days da on da.id = b.id left join gw g on g.id = b.id
on conflict (char_id) do update set life = excluded.life, created_at = now();

-- ellenőrzés: a legmagasabb szintűek
select c.name, c.level, a.life from public.ach_backfill a join public.characters c on c.id = a.char_id order by c.level desc limit 15;
