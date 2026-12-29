-- sql/301 · 29/12/2026 · 🛰️ Preoperacional: el kilometraje lo trae SONAR (odómetro del GPS), el conductor no lo escribe
-- Pedido: «Los odómetros directamente son para que ellos no coloquen qué kilometraje tiene el vehículo, sino que
-- directamente los traiga de Sonar … a partir de que hagan la preoperación el día de mañana».
-- Decisión del usuario (29/12): «El de SONAR tal cual». OJO: NO es el del tablero: es lo que ha sumado el equipo GPS
-- (de 11 buses comparados el 29/12, ninguno coincidía con lo digitado; 8 por más de 50.000 km). Para que coincida, cada
-- equipo se calibra en SONAR con el proveedor y desde ahí la preoperacional trae el número correcto sin tocar nada.
--
-- Cómo funciona (la página es pública/anon con tope de 3 s: NUNCA llama a SONAR en vivo):
--  · GET_TrackerOdometer(TrackerId = mId) da OdoCount (km) y LastOdoDateTime (UTC). Un equipo por llamada (~0,4 s);
--    sin TrackerId o con una lista responde error.
--  · odometro_sonar: el último odómetro BUENO de cada bus activo. Un fallo no borra la lectura buena.
--  · odometro_barrer: recorre los buses activos, lo más viejo primero, con tope de tiempo. Cron a las 2:00 y a las
--    11:00 a. m. (hora Colombia), antes de las preoperacionales de la madrugada y del mediodía.
--  · preop_odometro(cedula, movil): lo que ve el conductor al escoger el bus (solo lee la tabla).
--  · preop_guardar: el kilometraje sale de SONAR si hay lectura de los últimos 3 días (kms_fuente = 'SONAR'); si no,
--    el que escriba el conductor (kms_fuente = 'CONDUCTOR'), opcional como antes.
--  · odometro_preop_refrescar: al minuto de guardada, vuelve a leer SONAR en vivo y deja el odómetro de ese momento.
set lock_timeout = '5s';

-- ---------------------------------------------------------------------------
-- 1) El odómetro de cada bus (caché)
-- ---------------------------------------------------------------------------
create table if not exists public.odometro_sonar (
  movil          text primary key,
  mid            text,
  odometro       numeric,
  lectura        timestamptz,            -- LastOdoDateTime de SONAR (viene en UTC)
  consultado_en  timestamptz,
  ok             boolean not null default false,
  error          text,
  intentos       int not null default 0
);
alter table public.odometro_sonar enable row level security;
revoke all on public.odometro_sonar from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) La preoperacional guarda de dónde salió el kilometraje
-- ---------------------------------------------------------------------------
alter table public.preoperacionales
  add column if not exists kms_fuente        text,          -- 'SONAR' | 'CONDUCTOR' | null
  add column if not exists kms_lectura       timestamptz,   -- hora de la lectura del GPS
  add column if not exists kms_refrescado_en timestamptz,   -- cuándo se volvió a leer en vivo después de guardar
  add column if not exists kms_intentos      smallint not null default 0;

-- ---------------------------------------------------------------------------
-- 3) Una llamada a SONAR: el odómetro de un equipo
-- ---------------------------------------------------------------------------
create or replace function public._odometro_sonar_leer(p_mid text, out o_odo numeric, out o_lectura timestamptz, out o_error text)
language plpgsql volatile security definer set search_path to 'public', 'extensions', 'vault'
as $function$
declare
  v_user text; v_pass text; v_url text; v_ns text;
  v_resp extensions.http_response; v_x text; v_st text; v_f text;
begin
  select decrypted_secret into v_user from vault.decrypted_secrets where name = 'SONAR_USER';
  select decrypted_secret into v_pass from vault.decrypted_secrets where name = 'SONAR_PASSWORD';
  select decrypted_secret into v_url  from vault.decrypted_secrets where name = 'SONAR_URL';
  select decrypted_secret into v_ns   from vault.decrypted_secrets where name = 'SONAR_NAMESPACE';
  v_ns := coalesce(v_ns, 'http://sonaravl.com/webservices/');
  perform set_config('http.timeout_msec', '10000', true);
  select * into v_resp from extensions.http(('POST', v_url,
    array[extensions.http_header('SOAPAction', '"' || rtrim(v_ns, '/') || '/ServiceSoap/GET_TrackerOdometer"')],
    'text/xml; charset=utf-8',
    '<?xml version="1.0" encoding="utf-8"?><soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/">'
    || '<soap:Body><GET_TrackerOdometer xmlns="' || v_ns || '">'
    || '<User>' || public._xmlesc(v_user) || '</User><Password>' || public._xmlesc(v_pass) || '</Password>'
    || '<TrackerId>' || public._xmlesc(p_mid) || '</TrackerId>'
    || '</GET_TrackerOdometer></soap:Body></soap:Envelope>')::extensions.http_request);
  v_x := coalesce(v_resp.content, '');
  if v_resp.status is distinct from 200 then
    o_error := 'http ' || coalesce(v_resp.status::text, '?'); return;
  end if;
  v_st := substring(v_x from '<status>([^<]*)</status>');
  if v_st is distinct from 'OK' then
    o_error := left(coalesce(substring(v_x from '<description>([^<]*)</description>'), v_st, 'sin respuesta'), 80); return;
  end if;
  o_odo := nullif(btrim(substring(v_x from '<OdoCount>([^<]*)</OdoCount>')), '')::numeric;
  v_f := nullif(btrim(substring(v_x from '<LastOdoDateTime>([^<]*)</LastOdoDateTime>')), '');
  if v_f ~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}' then o_lectura := (left(replace(v_f, 'T', ' '), 19)::timestamp at time zone 'UTC'); end if;
  if o_odo is null or o_odo <= 0 then o_odo := null; o_error := 'sin odómetro'; end if;
exception when others then
  o_odo := null; o_lectura := null; o_error := left(sqlerrm, 120);
end $function$;
revoke all on function public._odometro_sonar_leer(text) from public, anon, authenticated;

-- El mId vigente de cada bus ACTIVO del parque (el que reportó más reciente en ubicaciones)
create or replace function public._odometro_buses()
returns table (movil text, mid text)
language sql stable security definer set search_path to 'public'
as $function$
  select distinct on (btrim(pa.numero_interno)) btrim(pa.numero_interno), u.mid
    from public.parque_automotor pa
    join public.ubicaciones u on u.movil = btrim(pa.numero_interno) and nullif(btrim(u.mid), '') is not null
   where pa.estado = 'Activo'
   order by btrim(pa.numero_interno), u.gps_gmt desc nulls last
$function$;
revoke all on function public._odometro_buses() from public, anon, authenticated;

-- Guarda una lectura. Solo pisa el odómetro con un resultado BUENO (o si cambió el equipo GPS del bus).
create or replace function public._odometro_guardar(p_movil text, p_mid text, p_odo numeric, p_lectura timestamptz, p_error text)
returns void language sql volatile security definer set search_path to 'public'
as $function$
  insert into public.odometro_sonar as s (movil, mid, odometro, lectura, consultado_en, ok, error, intentos)
  values (p_movil, p_mid, p_odo, p_lectura, now(), p_error is null, p_error, case when p_error is null then 0 else 1 end)
  on conflict (movil) do update set
    odometro      = case when excluded.ok or s.mid is distinct from excluded.mid then excluded.odometro else s.odometro end,
    lectura       = case when excluded.ok or s.mid is distinct from excluded.mid then excluded.lectura else s.lectura end,
    mid           = excluded.mid,
    consultado_en = now(),
    ok            = excluded.ok,
    error         = excluded.error,
    intentos      = case when excluded.ok then 0 else s.intentos + 1 end;
$function$;
revoke all on function public._odometro_guardar(text, text, numeric, timestamptz, text) from public, anon, authenticated;

-- La lectura que vale para la preoperacional: la del GPS de los últimos 3 días (un equipo mudo no cuenta)
create or replace function public._preop_odometro_de(p_movil text, out o_odo numeric, out o_lectura timestamptz)
language sql stable security definer set search_path to 'public'
as $function$
  select s.odometro, s.lectura from public.odometro_sonar s
   where s.movil = btrim(coalesce(p_movil, '')) and s.odometro > 0 and s.lectura >= now() - interval '3 days'
$function$;
revoke all on function public._preop_odometro_de(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) Barrido de la flota (cron): lo más viejo primero, con tope de tiempo
-- ---------------------------------------------------------------------------
create or replace function public.odometro_barrer(p_seg int default 80, p_horas int default 6)
returns jsonb language plpgsql volatile security definer
set search_path to 'public', 'extensions', 'vault' set statement_timeout to '110s'
as $function$
declare
  v_t0 timestamptz := clock_timestamp(); r record; o record; v_ok int := 0; v_mal int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('odometro_barrer')) then
    return jsonb_build_object('ok', true, 'nota', 'ya hay otro barrido corriendo');
  end if;
  for r in
    select b.movil, b.mid
      from public._odometro_buses() b
      left join public.odometro_sonar s on s.movil = b.movil
     where s.movil is null
        or s.mid is distinct from b.mid
        or s.consultado_en < now() - make_interval(hours => p_horas)
        or (not s.ok and s.intentos < 3 and s.consultado_en < now() - interval '10 minutes')
     order by s.consultado_en nulls first, b.movil
  loop
    exit when clock_timestamp() - v_t0 > make_interval(secs => p_seg);
    select * into o from public._odometro_sonar_leer(r.mid);
    perform public._odometro_guardar(r.movil, r.mid, o.o_odo, o.o_lectura, o.o_error);
    if o.o_error is null then v_ok := v_ok + 1; else v_mal := v_mal + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'leidos', v_ok, 'fallos', v_mal,
    'segundos', round(extract(epoch from clock_timestamp() - v_t0)::numeric, 1),
    'con_lectura_3_dias', (select count(*) from public.odometro_sonar where odometro > 0 and lectura >= now() - interval '3 days'));
end $function$;
revoke all on function public.odometro_barrer(int, int) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5) Al minuto de guardada la preoperacional: el odómetro en vivo de ese momento
-- ---------------------------------------------------------------------------
create or replace function public.odometro_preop_refrescar(p_seg int default 40)
returns jsonb language plpgsql volatile security definer
set search_path to 'public', 'extensions', 'vault' set statement_timeout to '60s'
as $function$
declare
  v_t0 timestamptz := clock_timestamp(); r record; o record; v_ok int := 0; v_mal int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('odometro_preop_refrescar')) then
    return jsonb_build_object('ok', true, 'nota', 'ya hay otro corriendo');
  end if;
  for r in
    select pr.id, pr.movil, b.mid
      from public.preoperacionales pr
      join public._odometro_buses() b on b.movil = pr.movil
     where pr.fecha >= (now() at time zone 'America/Bogota')::date - 1
       and pr.kms_fuente = 'SONAR' and pr.kms_refrescado_en is null and pr.kms_intentos < 3
     order by pr.id
     limit 200
  loop
    exit when clock_timestamp() - v_t0 > make_interval(secs => p_seg);
    select * into o from public._odometro_sonar_leer(r.mid);
    perform public._odometro_guardar(r.movil, r.mid, o.o_odo, o.o_lectura, o.o_error);
    if o.o_error is null and o.o_odo > 0 and o.o_lectura >= now() - interval '3 days' then
      update public.preoperacionales
         set kms = o.o_odo, kms_lectura = o.o_lectura, kms_refrescado_en = now()
       where id = r.id;
      v_ok := v_ok + 1;
    else
      update public.preoperacionales set kms_intentos = kms_intentos + 1 where id = r.id;
      v_mal := v_mal + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'refrescadas', v_ok, 'fallos', v_mal,
    'segundos', round(extract(epoch from clock_timestamp() - v_t0)::numeric, 1));
end $function$;
revoke all on function public.odometro_preop_refrescar(int) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6) Lo que ve el conductor al escoger el bus (anon): solo lee la tabla, nunca llama a SONAR
-- ---------------------------------------------------------------------------
create or replace function public.preop_odometro(p_cedula text, p_movil text)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  v_mov text := btrim(coalesce(p_movil, ''));
  o record;
begin
  if not exists (select 1 from public.perfilsociodemografico p
                  where regexp_replace(coalesce(p.cedula, ''), '\D', '', 'g') = v_ced
                    and p.estado = 'ACTIVO' and p.cargo = 'CONDUCTOR') then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no aparece como conductor activo.');
  end if;
  select * into o from public._preop_odometro_de(v_mov);
  return jsonb_build_object('ok', true, 'movil', v_mov, 'odometro', o.o_odo, 'lectura', o.o_lectura);
end $function$;
revoke all on function public.preop_odometro(text, text) from public;
grant execute on function public.preop_odometro(text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7) preop_guardar: el kilometraje sale de SONAR (misma firma de 8 argumentos: no queda otra sobrecarga)
-- ---------------------------------------------------------------------------
create or replace function public.preop_guardar(p_cedula text, p_movil text, p_kms numeric, p_items jsonb, p_foto text,
    p_lat numeric default null::numeric, p_lon numeric default null::numeric, p_prec numeric default null::numeric)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  v_nombre text; v_placa text; v_mov text := btrim(coalesce(p_movil, ''));
  v_id bigint; v_mal int := 0; v_total int; it jsonb; v_resp text; v_com text;
  v_foto text := nullif(btrim(coalesce(p_foto, '')), '');
  v_kms numeric; v_fuente text; v_lectura timestamptz; o record;   -- 🛰️ sql/301
begin
  select p.nombre into v_nombre
    from public.perfilsociodemografico p
   where regexp_replace(coalesce(p.cedula, ''), '\D', '', 'g') = v_ced
     and p.estado = 'ACTIVO' and p.cargo = 'CONDUCTOR'
   limit 1;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no aparece como conductor activo.');
  end if;

  select placa into v_placa from public.parque_automotor
   where btrim(numero_interno) = v_mov and estado = 'Activo' limit 1;
  if v_placa is null then
    return jsonb_build_object('ok', false, 'error', 'El bus ' || v_mov || ' no está activo en el parque.');
  end if;

  -- La foto es el soporte de que la revisión se hizo en el carro: sin ella no se guarda.
  if v_foto is null then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto tuya dentro del bus.');
  end if;

  -- Deben venir TODAS las preguntas activas respondidas
  select count(*) into v_total from public.preoperacional_preguntas where activa;
  if coalesce(jsonb_array_length(p_items), 0) <> v_total then
    return jsonb_build_object('ok', false, 'error', 'Faltan preguntas por responder.');
  end if;

  -- Solo BIEN o MAL, y una respuesta MAL sin explicación no le sirve al taller
  for it in select * from jsonb_array_elements(p_items) loop
    v_resp := upper(btrim(coalesce(it->>'respuesta', '')));
    v_com  := nullif(btrim(coalesce(it->>'comentario', '')), '');
    if v_resp not in ('BIEN', 'MAL') then
      return jsonb_build_object('ok', false, 'error', 'Cada punto se responde Bien o Mal.');
    end if;
    if v_resp = 'MAL' then
      v_mal := v_mal + 1;
      if v_com is null then
        return jsonb_build_object('ok', false, 'error', 'Cuéntanos qué pasa con lo que marcaste en mal estado.');
      end if;
    end if;
  end loop;

  -- 🛰️ sql/301: el kilometraje es el odómetro de SONAR (lectura de los últimos 3 días); si el bus no lo tiene,
  -- el que escribió el conductor (opcional). Al minuto, odometro_preop_refrescar lo vuelve a leer en vivo.
  select * into o from public._preop_odometro_de(v_mov);
  if o.o_odo is not null then
    v_kms := o.o_odo; v_fuente := 'SONAR'; v_lectura := o.o_lectura;
  elsif p_kms is not null and p_kms > 0 then
    v_kms := p_kms; v_fuente := 'CONDUCTOR';
  end if;

  insert into public.preoperacionales
    (fecha, cedula, nombre, movil, placa, kms, kms_fuente, kms_lectura, estado, novedades, selfie, lat, lon, precision_m)
  values ((now() at time zone 'America/Bogota')::date, v_ced, v_nombre, v_mov, v_placa, v_kms, v_fuente, v_lectura,
          case when v_mal > 0 then 'PENDIENTE' else 'SIN NOVEDAD' end, v_mal, v_foto,
          p_lat, p_lon, p_prec)
  on conflict (fecha, cedula, movil) do nothing
  returning id into v_id;

  if v_id is null then
    return jsonb_build_object('ok', false, 'error',
      'Ya registraste hoy el preoperacional del bus ' || v_mov || '.');
  end if;

  insert into public.preoperacional_items (preop_id, orden, pregunta, respuesta, comentario)
  select v_id,
         (it2->>'orden')::int,
         coalesce(pq.texto, 'Pregunta ' || (it2->>'orden')),
         upper(btrim(it2->>'respuesta')),
         nullif(btrim(coalesce(it2->>'comentario', '')), '')
    from jsonb_array_elements(p_items) it2
    left join public.preoperacional_preguntas pq on pq.orden = (it2->>'orden')::int;

  return jsonb_build_object('ok', true, 'id', v_id, 'novedades', v_mal,
                            'estado', case when v_mal > 0 then 'PENDIENTE' else 'SIN NOVEDAD' end,
                            'kms', v_kms, 'kms_fuente', v_fuente);
end $function$;

-- ---------------------------------------------------------------------------
-- 8) Crons (hora UTC; Colombia = UTC-5)
-- ---------------------------------------------------------------------------
select cron.unschedule(jobid) from cron.job where jobname in ('odometro-noche', 'odometro-mediodia', 'odometro-preop');
select cron.schedule('odometro-noche',    '*/2 7 * * *',  'select public.odometro_barrer(80, 6)');     -- 2:00–2:58 a. m.
select cron.schedule('odometro-mediodia', '*/2 16 * * *', 'select public.odometro_barrer(80, 6)');     -- 11:00–11:58 a. m.
select cron.schedule('odometro-preop',    '* 8-23 * * *', 'select public.odometro_preop_refrescar(40)'); -- 3:00 a. m.–6:59 p. m.

notify pgrst, 'reload schema';

-- comprobación (solo conteos y permisos)
select jsonb_build_object(
  'tabla', to_regclass('public.odometro_sonar') is not null,
  'columnas_preop', (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'preoperacionales' and column_name like 'kms\_%'),
  'guardar_versiones', (select count(*) from pg_proc where proname = 'preop_guardar' and pronamespace = 'public'::regnamespace),
  'guardar_usa_sonar', (select prosrc like '%_preop_odometro_de%' from pg_proc where proname = 'preop_guardar' and pronamespace = 'public'::regnamespace),
  'odometro_anon', has_function_privilege('anon', 'public.preop_odometro(text,text)', 'execute'),
  'barrer_anon', has_function_privilege('anon', 'public.odometro_barrer(int,int)', 'execute'),
  'leer_anon', has_function_privilege('anon', 'public._odometro_sonar_leer(text)', 'execute'),
  'tabla_anon', has_table_privilege('anon', 'public.odometro_sonar', 'select'),
  'crons', (select count(*) from cron.job where jobname like 'odometro-%')
) as comprobacion;
