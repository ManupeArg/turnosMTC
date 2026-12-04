-- Turnos · Centro Quiropráctico SGO
-- Pegá este archivo completo en Supabase > SQL Editor y ejecutalo.
-- Se puede ejecutar más de una vez: si la base ya existe, solo agrega lo que falta y no borra datos.

create extension if not exists "pgcrypto";

create table if not exists public.pacientes (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  apellido text not null,
  whatsapp text not null,
  email text,
  ciudad text,
  edad integer check (edad is null or (edad >= 0 and edad <= 120)),
  sexo text,
  created_at timestamptz not null default now()
);

create table if not exists public.turnos (
  id uuid primary key default gen_random_uuid(),
  paciente_id uuid not null references public.pacientes(id) on delete cascade,
  fecha date not null,
  hora text not null check (hora ~ '^[0-2][0-9]:[0-5][0-9]$'),
  estado text not null default 'pendiente' check (estado in ('pendiente', 'confirmado', 'no_viene')),
  created_at timestamptz not null default now(),
  unique (fecha, hora)
);

create index if not exists turnos_fecha_idx on public.turnos (fecha);

create table if not exists public.configuracion (
  id integer primary key default 1 check (id = 1),
  recordatorio_cuando text not null default 'dia_anterior' check (recordatorio_cuando in ('dia_anterior', 'mismo_dia')),
  recordatorio_hora text not null default '18:00' check (recordatorio_hora ~ '^[0-2][0-9]:[0-5][0-9]$')
);

insert into public.configuracion (id) values (1) on conflict (id) do nothing;

-- Seguridad: solo usuarios con sesión iniciada pueden leer o escribir.
alter table public.pacientes enable row level security;
alter table public.turnos enable row level security;
alter table public.configuracion enable row level security;

drop policy if exists "pacientes_autenticados" on public.pacientes;
create policy "pacientes_autenticados" on public.pacientes
  for all to authenticated using (true) with check (true);

drop policy if exists "turnos_autenticados" on public.turnos;
create policy "turnos_autenticados" on public.turnos
  for all to authenticated using (true) with check (true);

drop policy if exists "configuracion_autenticados" on public.configuracion;
create policy "configuracion_autenticados" on public.configuracion
  for all to authenticated using (true) with check (true);


-- =====================================================================
-- Versión 2: reserva pública por link y bloqueo manual de días/horarios
-- =====================================================================

-- Quién cargó el turno y si el paciente dijo que era su primera vez.
alter table public.turnos add column if not exists origen text not null default 'consultorio';
alter table public.turnos add column if not exists primera_vez boolean not null default false;
alter table public.turnos drop constraint if exists turnos_origen_check;
alter table public.turnos add constraint turnos_origen_check check (origen in ('consultorio', 'link'));

-- Días u horarios que el profesional cierra a mano. hora null = día completo.
create table if not exists public.bloqueos (
  id uuid primary key default gen_random_uuid(),
  fecha date not null,
  hora text check (hora is null or hora ~ '^[0-2][0-9]:[0-5][0-9]$'),
  created_at timestamptz not null default now()
);
create unique index if not exists bloqueos_unico on public.bloqueos (fecha, coalesce(hora, ''));

alter table public.bloqueos enable row level security;
drop policy if exists "bloqueos_autenticados" on public.bloqueos;
create policy "bloqueos_autenticados" on public.bloqueos
  for all to authenticated using (true) with check (true);

-- Fecha de hoy en el consultorio (el servidor de Supabase corre en UTC).
create or replace function public.hoy_local() returns date
language sql stable as $$
  select (now() at time zone 'America/Argentina/Cordoba')::date
$$;

-- =====================================================================
-- Versión 5: turnos de 15 o 30 minutos y recordatorios predeterminados
-- =====================================================================

-- Hace falta para impedir que dos turnos se superpongan.
create extension if not exists btree_gist;

-- "09:30" -> 570 (minutos desde la medianoche).
create or replace function public.minutos(p_hora text) returns integer
language sql immutable as $$
  select split_part(p_hora, ':', 1)::int * 60 + split_part(p_hora, ':', 2)::int
$$;

-- Duración de cada turno: 30 minutos la primera vez, 15 para pacientes habituales.
-- Los turnos y bloqueos que ya existían eran de 30 minutos y se conservan así (esto corre una sola vez).
do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'turnos' and column_name = 'duracion') then
    alter table public.turnos add column duracion integer not null default 30;
    insert into public.bloqueos (fecha, hora)
    select b.fecha, to_char(make_interval(mins => public.minutos(b.hora) + 15), 'HH24:MI')
      from public.bloqueos b where b.hora is not null
    on conflict do nothing;
  end if;
end $$;
alter table public.turnos alter column duracion set default 15;
alter table public.turnos drop constraint if exists turnos_duracion_check;
alter table public.turnos add constraint turnos_duracion_check check (duracion in (15, 30));

-- Dos turnos vigentes no pueden pisarse. Los "no viene" quedan guardados pero no ocupan lugar.
drop index if exists public.turnos_horario_vigente;
alter table public.turnos drop constraint if exists turnos_fecha_hora_key;
alter table public.turnos drop constraint if exists turnos_sin_superposicion;
alter table public.turnos add constraint turnos_sin_superposicion exclude using gist (
  fecha with =,
  int4range(public.minutos(hora), public.minutos(hora) + duracion) with &&
) where (estado <> 'no_viene');

-- Recordatorios por WhatsApp.
--   aviso1: 'dia_anterior_12' (el día anterior al mediodía) o una cantidad de horas antes ('24').
--   aviso2: '3h_1h_primeros' (3 horas antes; 1 hora antes para los turnos de 8:00 a 9:45), horas antes ('2') o 'ninguno'.
-- (Las columnas recordatorio_* de versiones anteriores quedan sin uso.)
alter table public.configuracion add column if not exists aviso1 text not null default 'dia_anterior_12';
alter table public.configuracion add column if not exists aviso2 text not null default '3h_1h_primeros';
alter table public.configuracion drop constraint if exists configuracion_aviso1_check;
alter table public.configuracion add constraint configuracion_aviso1_check check (aviso1 ~ '^(dia_anterior_12|[0-9]{1,3})$');
alter table public.configuracion drop constraint if exists configuracion_aviso2_check;
alter table public.configuracion add constraint configuracion_aviso2_check check (aviso2 ~ '^(3h_1h_primeros|ninguno|[0-9]{1,3})$');
alter table public.configuracion add column if not exists recordatorio_horas_antes integer not null default 24;
alter table public.pacientes add column if not exists como_nos_conocio text;

-- Las funciones cambiaron de parámetros o de resultado: se borran las versiones anteriores.
drop function if exists public.horario_de_atencion(date, text);
drop function if exists public.horarios_no_disponibles(date, date);
drop function if exists public.reservar_turno(text, text, text, date, text, boolean, text, text, integer, text);

-- Horario de atención: lunes a viernes de 8 a 12 y de 16 a 20, jueves solo a la tarde.
-- Los turnos de 15 minutos empiezan cada 15; los de 30, en punto o y media.
-- IMPORTANTE: si cambiás ATENCION en src/config.ts, cambiá también esta función.
create or replace function public.horario_de_atencion(p_fecha date, p_hora text, p_duracion integer) returns boolean
language plpgsql immutable as $$
declare
  v_dia int;
  v_ini int;
  v_fin int;
begin
  if p_fecha is null or p_hora is null or p_hora !~ '^[0-2][0-9]:[0-5][0-9]$' or p_duracion not in (15, 30) then return false; end if;
  v_dia := extract(isodow from p_fecha);  -- 1 = lunes ... 7 = domingo
  v_ini := public.minutos(p_hora);
  v_fin := v_ini + p_duracion;
  if v_dia > 5 or v_ini % p_duracion <> 0 then return false; end if;
  if v_ini >= 16 * 60 and v_fin <= 20 * 60 then return true; end if;
  if v_ini >= 8 * 60 and v_fin <= 12 * 60 and v_dia <> 4 then return true; end if;
  return false;
end;
$$;

-- Lo único que puede leer la página pública: qué horarios NO están libres y cuántos minutos ocupan.
-- No devuelve datos de pacientes. hora null = día completo bloqueado.
create or replace function public.horarios_no_disponibles(desde date, hasta date)
returns table (fecha date, hora text, duracion integer)
language sql stable security definer set search_path = public as $$
  select t.fecha, t.hora, t.duracion from public.turnos t where t.fecha between desde and hasta and t.estado <> 'no_viene'
  union
  select b.fecha, b.hora, 15 from public.bloqueos b where b.fecha between desde and hasta
$$;

-- Reserva desde el link. Devuelve 'ok', 'ocupado', 'limite' o 'invalido'.
-- Reconoce al paciente por los últimos 10 dígitos del WhatsApp; si no existe, lo crea.
-- El turno dura 30 minutos si es la primera vez y 15 si ya es paciente.
create or replace function public.reservar_turno(
  p_nombre text, p_apellido text, p_whatsapp text, p_fecha date, p_hora text,
  p_primera_vez boolean default false, p_email text default null, p_ciudad text default null,
  p_edad integer default null, p_sexo text default null, p_como_nos_conocio text default null
) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_digitos text := right(regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g'), 10);
  v_hoy date := public.hoy_local();
  v_ahora text := to_char(now() at time zone 'America/Argentina/Cordoba', 'HH24:MI');
  v_duracion int := case when coalesce(p_primera_vez, false) then 30 else 15 end;
  v_ini int;
  v_paciente uuid;
begin
  if length(trim(coalesce(p_nombre, ''))) < 2 or length(trim(coalesce(p_apellido, ''))) < 2 or length(v_digitos) < 8
     or length(p_nombre) > 80 or length(p_apellido) > 80 or length(p_whatsapp) > 30
     or length(coalesce(p_email, '')) > 120 or length(coalesce(p_ciudad, '')) > 80 or length(coalesce(p_sexo, '')) > 20
     or length(coalesce(p_como_nos_conocio, '')) > 40 then
    return 'invalido';
  end if;
  if p_fecha < v_hoy or p_fecha > v_hoy + 365 or not public.horario_de_atencion(p_fecha, p_hora, v_duracion)
     or (p_fecha = v_hoy and p_hora <= v_ahora) then
    return 'invalido';
  end if;
  v_ini := public.minutos(p_hora);
  if exists (select 1 from public.bloqueos b where b.fecha = p_fecha
              and (b.hora is null or (public.minutos(b.hora) >= v_ini and public.minutos(b.hora) < v_ini + v_duracion)))
     or exists (select 1 from public.turnos t where t.fecha = p_fecha and t.estado <> 'no_viene'
                 and public.minutos(t.hora) < v_ini + v_duracion and public.minutos(t.hora) + t.duracion > v_ini) then
    return 'ocupado';
  end if;

  select p.id into v_paciente from public.pacientes p
   where right(regexp_replace(p.whatsapp, '\D', '', 'g'), 10) = v_digitos
   order by p.created_at limit 1;

  if v_paciente is null then
    insert into public.pacientes (nombre, apellido, whatsapp, email, ciudad, edad, sexo, como_nos_conocio)
    values (trim(p_nombre), trim(p_apellido), trim(p_whatsapp), nullif(trim(coalesce(p_email, '')), ''),
            nullif(trim(coalesce(p_ciudad, '')), ''), case when p_edad between 0 and 120 then p_edad end,
            nullif(trim(coalesce(p_sexo, '')), ''), nullif(trim(coalesce(p_como_nos_conocio, '')), ''))
    returning id into v_paciente;
  elsif (select count(*) from public.turnos t where t.paciente_id = v_paciente and t.fecha >= v_hoy and t.estado <> 'no_viene') >= 2 then
    return 'limite';
  end if;

  begin
    insert into public.turnos (paciente_id, fecha, hora, duracion, estado, origen, primera_vez)
    values (v_paciente, p_fecha, p_hora, v_duracion, 'pendiente', 'link', coalesce(p_primera_vez, false));
  exception when unique_violation or exclusion_violation then
    return 'ocupado';
  end;
  return 'ok';
end;
$$;

-- La página pública (rol anon) solo puede usar estas dos funciones; las tablas siguen cerradas.
revoke all on function public.horarios_no_disponibles(date, date) from public;
revoke all on function public.reservar_turno(text, text, text, date, text, boolean, text, text, integer, text, text) from public;
grant execute on function public.horarios_no_disponibles(date, date) to anon, authenticated;
grant execute on function public.reservar_turno(text, text, text, date, text, boolean, text, text, integer, text, text) to anon, authenticated;

-- =====================================================================
-- Versión 6: envío real de recordatorios por WhatsApp
-- =====================================================================
-- El envío lo hace la función /api/recordatorios (Vercel) y las respuestas llegan a /api/whatsapp.
-- Las dos usan la clave "service_role" de Supabase y solo pueden tocar la base a través de estas funciones.

-- Registro de cada recordatorio: sirve para no mandarlo dos veces y para que la agenda muestre si salió.
create table if not exists public.avisos_whatsapp (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null references public.turnos(id) on delete cascade,
  tipo text not null check (tipo in ('aviso1', 'aviso2')),
  estado text not null default 'enviando' check (estado in ('enviando', 'enviado', 'error')),
  intentos integer not null default 1,
  wamid text,      -- identificador del mensaje que devuelve WhatsApp
  detalle text,    -- motivo del error, si falló
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (turno_id, tipo)
);

alter table public.avisos_whatsapp enable row level security;
drop policy if exists "avisos_lectura" on public.avisos_whatsapp;
create policy "avisos_lectura" on public.avisos_whatsapp
  for select to authenticated using (true);

-- Momento exacto en que empieza un turno (hora de Argentina).
create or replace function public.inicio_turno(p_fecha date, p_hora text) returns timestamptz
language sql stable as $$
  select (p_fecha + make_interval(mins => public.minutos(p_hora))) at time zone 'America/Argentina/Cordoba'
$$;

-- Cuándo sale un recordatorio según la regla configurada. Devuelve null si no corresponde enviarlo.
-- IMPORTANTE: son las mismas reglas que src/lib/avisos.ts; si cambiás una, cambiá la otra.
create or replace function public.momento_aviso(p_tipo text, p_regla text, p_fecha date, p_hora text) returns timestamptz
language sql stable as $$
  select case
    when p_regla = 'ninguno' then null
    when p_tipo = 'aviso1' and p_regla = 'dia_anterior_12'
      then ((p_fecha - 1) + time '12:00') at time zone 'America/Argentina/Cordoba'
    when p_tipo = 'aviso2' and p_regla = '3h_1h_primeros'
      then public.inicio_turno(p_fecha, p_hora) - case when p_hora < '10:00' then interval '1 hour' else interval '3 hours' end
    when p_regla ~ '^[0-9]{1,3}$'
      then public.inicio_turno(p_fecha, p_hora) - make_interval(hours => p_regla::int)
  end
$$;

-- Devuelve los recordatorios que hay que mandar AHORA y los deja marcados como "enviando",
-- para que dos ejecuciones seguidas no manden el mismo mensaje.
-- No se envía si: el paciente avisó que no viene, el turno ya empezó, o el turno se reservó después
-- del momento en que debía salir el aviso. Si fallan, se reintentan hasta 3 veces.
create or replace function public.tomar_avisos_pendientes()
returns table (aviso_id uuid, turno_id uuid, tipo text, whatsapp text, nombre text, fecha date, hora text)
language sql volatile security definer set search_path = public as $$
  with cfg as (select c.aviso1, c.aviso2 from public.configuracion c where c.id = 1),
  cand as (
    select t.id as turno_id, x.tipo
      from public.turnos t
      cross join cfg
      cross join lateral (values
        ('aviso1', public.momento_aviso('aviso1', cfg.aviso1, t.fecha, t.hora)),
        ('aviso2', public.momento_aviso('aviso2', cfg.aviso2, t.fecha, t.hora))) as x(tipo, sale)
     where t.estado <> 'no_viene'
       and t.fecha between public.hoy_local() and public.hoy_local() + 8
       and x.sale is not null
       and x.sale <= now()
       and public.inicio_turno(t.fecha, t.hora) > now()
       and t.created_at <= x.sale
       -- si ya es hora del segundo recordatorio, el primero no tiene sentido
       and not (x.tipo = 'aviso1' and coalesce(public.momento_aviso('aviso2', cfg.aviso2, t.fecha, t.hora) <= now(), false))
       and not exists (
         select 1 from public.avisos_whatsapp a
          where a.turno_id = t.id and a.tipo = x.tipo
            and not (a.estado in ('error', 'enviando') and a.intentos < 3 and a.updated_at < now() - interval '10 minutes'))
     order by t.fecha, t.hora
     limit 50
  ),
  tomados as (
    insert into public.avisos_whatsapp as a (turno_id, tipo)
    select c.turno_id, c.tipo from cand c
    on conflict (turno_id, tipo) do update
       set estado = 'enviando', intentos = a.intentos + 1, updated_at = now()
     where a.estado in ('error', 'enviando') and a.intentos < 3 and a.updated_at < now() - interval '10 minutes'
    returning a.id, a.turno_id, a.tipo
  )
  select k.id, k.turno_id, k.tipo, p.whatsapp, p.nombre, t.fecha, t.hora
    from tomados k
    join public.turnos t on t.id = k.turno_id
    join public.pacientes p on p.id = t.paciente_id
$$;

-- Anota cómo terminó el envío de un recordatorio.
create or replace function public.registrar_aviso(p_aviso uuid, p_ok boolean, p_wamid text default null, p_detalle text default null)
returns void
language sql volatile security definer set search_path = public as $$
  update public.avisos_whatsapp
     set estado = case when p_ok then 'enviado' else 'error' end,
         wamid = coalesce(p_wamid, wamid),
         detalle = case when p_ok then null else left(coalesce(p_detalle, 'Error desconocido'), 500) end,
         updated_at = now()
   where id = p_aviso
$$;

-- Respuesta del paciente desde los botones del recordatorio.
-- p_respuesta: 'confirmar' o 'cancelar'. Devuelve 'confirmado', 'cancelado', 'ocupado', 'ya_paso',
-- 'telefono_distinto', 'no_encontrado' o 'invalido'.
create or replace function public.responder_turno(p_turno uuid, p_respuesta text, p_telefono text) returns text
language plpgsql volatile security definer set search_path = public as $$
declare
  v_fecha date;
  v_hora text;
  v_whatsapp text;
begin
  select t.fecha, t.hora, p.whatsapp into v_fecha, v_hora, v_whatsapp
    from public.turnos t join public.pacientes p on p.id = t.paciente_id
   where t.id = p_turno;
  if not found then return 'no_encontrado'; end if;
  -- El mensaje tiene que venir del mismo WhatsApp del paciente (se comparan los últimos 8 dígitos).
  if right(regexp_replace(coalesce(v_whatsapp, ''), '\D', '', 'g'), 8) <> right(regexp_replace(coalesce(p_telefono, ''), '\D', '', 'g'), 8) then
    return 'telefono_distinto';
  end if;
  if public.inicio_turno(v_fecha, v_hora) <= now() then return 'ya_paso'; end if;

  if p_respuesta = 'confirmar' then
    begin
      update public.turnos set estado = 'confirmado' where id = p_turno;
    exception when exclusion_violation then
      return 'ocupado';  -- había avisado que no venía y otro paciente ya tomó el horario
    end;
    return 'confirmado';
  elsif p_respuesta = 'cancelar' then
    update public.turnos set estado = 'no_viene' where id = p_turno;
    return 'cancelado';
  end if;
  return 'invalido';
end;
$$;

-- Respuesta automática a quien escribe texto libre al número de recordatorios (nadie lee ese número).
-- Devuelve true como mucho una vez cada 24 horas por teléfono, para no pagar un mensaje por cada cosa que escriban.
create table if not exists public.respuestas_automaticas (
  telefono text primary key,
  ultima timestamptz not null default now()
);
alter table public.respuestas_automaticas enable row level security;  -- sin políticas: solo la usa el servidor

create or replace function public.puede_autoresponder(p_telefono text) returns boolean
language plpgsql volatile security definer set search_path = public as $$
declare
  v_tel text := right(regexp_replace(coalesce(p_telefono, ''), '\D', '', 'g'), 15);
  v_filas int;
begin
  if length(v_tel) < 8 then return false; end if;
  insert into public.respuestas_automaticas as r (telefono) values (v_tel)
  on conflict (telefono) do update set ultima = now() where r.ultima < now() - interval '24 hours';
  get diagnostics v_filas = row_count;
  return v_filas > 0;
end;
$$;
revoke all on function public.puede_autoresponder(text) from public, anon, authenticated;
grant execute on function public.puede_autoresponder(text) to service_role;

-- Estas funciones solo las puede ejecutar el servidor (clave service_role), nunca la página pública.
revoke all on function public.tomar_avisos_pendientes() from public, anon, authenticated;
revoke all on function public.registrar_aviso(uuid, boolean, text, text) from public, anon, authenticated;
revoke all on function public.responder_turno(uuid, text, text) from public, anon, authenticated;
grant execute on function public.tomar_avisos_pendientes() to service_role;
grant execute on function public.registrar_aviso(uuid, boolean, text, text) to service_role;
grant execute on function public.responder_turno(uuid, text, text) to service_role;

-- =====================================================================
-- Versión 7: notas por sesión y estadísticas mensuales
-- =====================================================================

-- Notas que el profesional escribe sobre cada sesión. Solo las ve quien inicia sesión en la agenda.
alter table public.turnos add column if not exists notas text;

-- Resumen por mes (según la fecha del turno) de los últimos p_meses meses.
-- total: turnos asignados (incluye los cancelados) · cancelados: el paciente avisó que no venía.
create or replace function public.estadisticas_mensuales(p_meses integer default 6)
returns table (mes text, total bigint, cancelados bigint, primera_vez bigint, por_link bigint)
language sql stable set search_path = public as $$
  select to_char(t.fecha, 'YYYY-MM'),
         count(*),
         count(*) filter (where t.estado = 'no_viene'),
         count(*) filter (where t.primera_vez),
         count(*) filter (where t.origen = 'link')
    from public.turnos t
   where t.fecha >= (date_trunc('month', public.hoy_local()::timestamp) - make_interval(months => greatest(least(coalesce(p_meses, 6), 24), 1) - 1))::date
     and t.fecha < (date_trunc('month', public.hoy_local()::timestamp) + interval '1 month')::date
   group by 1
   order by 1
$$;
revoke all on function public.estadisticas_mensuales(integer) from public, anon;
grant execute on function public.estadisticas_mensuales(integer) to authenticated;

-- Avisa a la API de Supabase que hay tablas y funciones nuevas.
notify pgrst, 'reload schema';
