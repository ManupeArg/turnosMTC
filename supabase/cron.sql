-- Tarea programada: cada 5 minutos le pide a la app que envíe los recordatorios que correspondan.
-- Ejecutalo UNA vez en Supabase > SQL Editor, después de reemplazar los dos valores marcados.
--
--   TU-APP.vercel.app  -> el dominio de la app (por ejemplo turnos-mtc.vercel.app)
--   TU_CRON_SECRET     -> el mismo valor que cargaste en Vercel como CRON_SECRET
--
-- No subas este archivo al repositorio con el secreto escrito.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Si ya existía, se reemplaza.
select cron.unschedule(jobid) from cron.job where jobname = 'recordatorios-whatsapp';

select cron.schedule(
  'recordatorios-whatsapp',
  '*/5 * * * *',
  $$
  select net.http_post(
    url := 'https://TU-APP.vercel.app/api/recordatorios',
    headers := '{"Content-Type": "application/json", "Authorization": "Bearer TU_CRON_SECRET"}'::jsonb,
    body := '{}'::jsonb
  );
  $$
);

-- Para ver las últimas ejecuciones:
--   select status, return_message, start_time from cron.job_run_details order by start_time desc limit 10;
-- Para ver qué respondió la app:
--   select status_code, content, created from net._http_response order by created desc limit 10;
-- Para frenar los envíos:
--   select cron.unschedule(jobid) from cron.job where jobname = 'recordatorios-whatsapp';
