-- Éjjeli Járat – Beérkezett: a Discord-csatornák lehúzása 10 percenként
-- Előfeltétel: Database → Extensions: a "pg_cron" és a "pg_net" legyen bekapcsolva,
--              és a "beerkezett" Edge Function telepítve legyen, beállított titkokkal.
-- FONTOS: futtatás előtt az IDE_A_TITKOT helyére írd be ugyanazt az INBOX_SECRET értéket, amit a Secrets-nél megadtál.
--         (Ez csak az adatbázis időzítőjébe kerül, a játék oldalára nem.)
-- Többször is lefuttatható: a régi időzítést lecseréli.

select cron.unschedule('beerkezett-discord') where exists (select 1 from cron.job where jobname = 'beerkezett-discord');

select cron.schedule(
  'beerkezett-discord',
  '*/10 * * * *',
  $job$
  select net.http_post(
    url     := 'https://nvkycpwxsnyozxzjkfrs.supabase.co/functions/v1/beerkezett',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-inbox-secret', 'IDE_A_TITKOT'),
    body    := '{"mode":"discord"}'::jsonb
  );
  $job$
);

-- ellenőrzés: egy sor "beerkezett-discord" névvel, active = true
select jobname, schedule, active from cron.job where jobname = 'beerkezett-discord';

-- (később) az utolsó futások eredménye – 200-as státusz és {"ok":true,...} a jó:
-- select created, status_code, left(content, 200) from net._http_response order by created desc limit 5;
