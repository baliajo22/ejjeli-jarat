-- Céhkassza: egyszerre 100 000 helyett 10 000 000 Ft fizethető be (pogácsánál marad a 100 000).
-- Többször is lefuttatható, meglévő adatot nem módosít.
alter table public.guild_donations drop constraint if exists guild_donations_amount_check;
alter table public.guild_donations add constraint guild_donations_amount_check
  check (amount > 0 and amount <= case when currency = 'pog' then 100000 else 10000000 end);

-- Ellenőrzés: egy sor, benne true
select pg_get_constraintdef(oid) like '%10000000%' as kesz
from pg_constraint where conname = 'guild_donations_amount_check';
