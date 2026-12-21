-- 261_bitacora_taller.sql
-- 📒 BITÁCORA DE TALLER: la hoja de Google donde el taller lleva cada ingreso de un bus
-- (llegada, qué contó el conductor, diagnóstico, repuestos con compras, entrega y salida)
-- se trae a la base, ordenada y con los datos limpios, para verla en el ERP.
--
-- LA HOJA (revisada el 21/12/2026): 50 columnas, 9.166 ingresos del 29/08/2024 al 19/12/2026,
-- 4,6 MB. Viene de AppSheet: KEY de 8 caracteres única por fila, fechas d/m/aaaa, horas H:MM:SS.
-- Trae textos largos con comas y saltos de línea DENTRO de comillas (versión del conductor,
-- solución, descripción del pedido): por eso NO sirve partir por comas como en Liquidaciones.
-- El enlace del CSV publicado NO va en el código: vive en bitacora_taller_fuente (id = 1), sin
-- acceso para nadie (solo las funciones de aquí lo leen), igual que liquidaciones_fuente.
--
-- EL PROCESO DE LA HOJA (columna ESTADO DEL PROCESO):
--   VEHICULO PENDIENTE DE REVISION      -> llegó y nadie lo ha revisado en la hoja
--   REVISADO POR JEFE DE MANTENIMIENTO  -> diagnóstico y solución, sin gestión de compras
--   REVISADO Y GESTIONADO POR COMPRAS   -> además se pidieron/entregaron repuestos (orden TM)
-- OJO: desde septiembre de 2026 la hoja SOLO registra la llegada (fecha, hora, bus, conductor):
-- todo lo de septiembre en adelante está en "pendiente de revisión", porque el diagnóstico y la
-- orden de trabajo se hacen en CloudFleet (sql/111). Por eso el tablero junta cada llegada con la
-- orden de CloudFleet del mismo bus (un día antes o después) y toma de ahí la salida.
--
-- DESCARGA EN DOS TIEMPOS (lo aprendido en sql/139): bitacora_pedir() lanza la descarga con
-- pg_net y se va; bitacora_procesar() la lee cuando llegó. Ninguna espera a Google.
-- Lo que se borra de la hoja queda marcado en_hoja = false (no se borra), con freno: si la
-- descarga llega a medias (menos del 90 % de lo que había) no se marca nada.
--
-- Solo administración (como todo módulo nuevo: primero en local y solo para el admin).

-- ---------------------------------------------------------------------------
-- 1) Ayudantes de lectura
-- ---------------------------------------------------------------------------

-- CSV de verdad: respeta comillas, comas y saltos de línea dentro de comillas y las comillas
-- dobles escapadas (""). Va por conjuntos (sin recorrer letra por letra): partir el texto por el
-- caracter comilla deja en las posiciones PARES lo que va dentro de comillas; ahí las comas y los
-- saltos se cambian por marcas (chr 2 y chr 1), se parte por líneas y por comas, y al final se
-- devuelven las marcas a su caracter.
create or replace function public._bit_csv(p_texto text)
returns table(nro bigint, c text[])
language sql
immutable
as $function$
  with limpio as (
    select string_agg(case when ord % 2 = 0
                           then replace(replace(replace(seg, ',', chr(2)), E'\n', chr(1)), E'\r', '')
                           else seg end, '"' order by ord) as t
      from unnest(string_to_array(coalesce(p_texto, ''), '"')) with ordinality as u(seg, ord)
  )
  select x.nro,
         array(select replace(replace(
                        case when f ~ '^".*"$' then replace(substr(f, 2, length(f) - 2), '""', '"') else f end,
                        chr(2), ','), chr(1), E'\n')
                 from unnest(string_to_array(btrim(x.l, E'\r'), ',')) with ordinality as y(f, o)
                order by o)
    from limpio, regexp_split_to_table(limpio.t, E'\n') with ordinality as x(l, nro)
   where btrim(x.l, E' \r') <> '';
$function$;
revoke all on function public._bit_csv(text) from public, anon, authenticated;

create or replace function public._bit_txt(v text)
returns text language sql immutable as $function$
  select nullif(btrim(coalesce(v, ''), E' \t\r\n'), '');
$function$;

-- Hora H:MM o H:MM:SS. Cualquier otra cosa (un número suelto, texto) -> null.
create or replace function public._bit_hora(v text)
returns time language plpgsql immutable as $function$
begin
  if coalesce(btrim(v), '') !~ '^\d{1,2}:\d{2}(:\d{2})?$' then return null; end if;
  return btrim(v)::time;
exception when others then return null;
end $function$;

-- Fecha y hora d/m/aaaa H:MM:SS de Colombia -> timestamptz.
create or replace function public._bit_ts(v text)
returns timestamptz language plpgsql immutable as $function$
begin
  if coalesce(btrim(v), '') !~ '^\d{1,2}/\d{1,2}/\d{4} \d{1,2}:\d{2}(:\d{2})?$' then return null; end if;
  return to_timestamp(btrim(v), 'DD/MM/YYYY HH24:MI:SS')::timestamp at time zone 'America/Bogota';
exception when others then return null;
end $function$;

-- Número entero (precio, kilometraje). Solo si la celda es un número: 1.250.000, $ 80000.
create or replace function public._bit_num(v text)
returns bigint language plpgsql immutable as $function$
declare d text := regexp_replace(coalesce(v, ''), '\D', '', 'g');
begin
  if coalesce(btrim(v), '') !~ '^[\s$\d.,]+$' or d = '' or length(d) > 15 then return null; end if;
  return d::bigint;
end $function$;

-- El diagnóstico viene escrito a mano ("MTTO PREVENTIVO.", "mto preventivo", "MTTO"...): se
-- lleva a un tipo para poder contar.
create or replace function public._bit_tipo(v text)
returns text language sql immutable as $function$
  select case
    when d = '' then null
    when d ~ 'PREVENT' then 'PREVENTIVO'
    when d ~ 'CORRECT' then 'CORRECTIVO'
    when d ~ 'COLISI|SINIESTR|CHOQU|ACCIDENT|GOLPE' then 'COLISION'
    when d ~ '^(MTTO|MTO|MANTENIMIENTO|MANTENIMIENT)$' then 'SIN_DETALLE'
    else 'OTRO' end
  from (select btrim(regexp_replace(
                 translate(upper(coalesce(v, '')), 'ÁÉÍÓÚÜÑ', 'AEIOUUN'),
                 '[^A-Z0-9]+', ' ', 'g')) as d) s;
$function$;

-- "SISTEMA DE FRENOS , SISTEMA DE   SUSPENSIÓN" -> {FRENOS, SUSPENSION}
create or replace function public._bit_sistemas(v text)
returns text[] language sql immutable as $function$
  select nullif(array(
    select distinct s from (
      select btrim(regexp_replace(regexp_replace(
               translate(upper(btrim(p)), 'ÁÉÍÓÚÜÑ', 'AEIOUUN'),
               '\s+', ' ', 'g'), '^SISTEMAS? (DE |DEL )?', '')) as s
        from unnest(string_to_array(coalesce(v, ''), ',')) as p) z
     where s <> '' order by s), '{}');
$function$;

-- ---------------------------------------------------------------------------
-- 2) Tablas
-- ---------------------------------------------------------------------------
create table if not exists public.bitacora_taller_fuente (
  id           int primary key default 1 check (id = 1),
  url          text,
  request_id   bigint,
  pedido_en    timestamptz,
  procesado_id bigint,
  procesado_en timestamptz,
  resultado    jsonb
);
comment on table public.bitacora_taller_fuente is
  'Enlace del CSV publicado de la bitácora de taller. Público y con datos de conductores: nadie lo lee directo.';
alter table public.bitacora_taller_fuente enable row level security;
revoke all on public.bitacora_taller_fuente from public, anon, authenticated;

create table if not exists public.bitacora_taller (
  key                     text primary key,           -- KEY de AppSheet
  fecha                   date not null,              -- día de ingreso
  hora_ingreso            time,
  registrado_en           timestamptz,                -- HORA DEL SISTEMA (cuando se digitó)
  placa                   text,
  movil                   text,                       -- # INTERNO
  conductor               text,
  cedula                  text,
  kilometraje             bigint,
  version_conductor       text,                       -- qué pasó, según el conductor
  estado_proceso          text,
  etapa                   text,                       -- PENDIENTE | REVISADO | GESTIONADO | OTRO
  estado_revision         text,                       -- MECANICO | SINIESTRO | PREOPERACIONAL | PENDIENTE DIAGNOSTICO
  diagnostico             text,
  tipo                    text,                       -- PREVENTIVO | CORRECTIVO | COLISION | SIN_DETALLE | OTRO
  sistemas                text[],
  solucion                text,
  requiere_repuestos      boolean,
  descripcion_pedido      text,
  gestion_repuestos       text,
  nit_proveedor           text,
  proveedor               text,
  orden_tm                text,
  precio                  bigint,
  costo_siniestro         bigint,
  entrega_compras_fecha   date,
  entrega_compras_hora    time,
  entrega_jefe_fecha      date,
  entrega_jefe_hora       time,
  personal_entrega        text,
  requiere_herramienta    boolean,
  descripcion_herramienta text,
  fecha_estimada_salida   date,
  fecha_salida            date,
  hora_salida             time,
  adjuntos                jsonb not null default '{}'::jsonb,  -- firmas, fotos y videos (siguen en AppSheet)
  datos_origen            jsonb,                               -- la fila tal cual (solo celdas con algo)
  en_hoja                 boolean not null default true,       -- false = ya no está en la hoja
  cargado_en              timestamptz not null default now(),
  actualizado_en          timestamptz not null default now()
);
create index if not exists bitacora_taller_fecha_idx on public.bitacora_taller (fecha desc, hora_ingreso desc);
create index if not exists bitacora_taller_movil_idx on public.bitacora_taller (movil, fecha);

alter table public.bitacora_taller enable row level security;
-- Supabase le da TODO a authenticated por defecto en tablas nuevas: se quita y se deja solo leer.
revoke all on public.bitacora_taller from public, anon, authenticated;
grant select on public.bitacora_taller to authenticated;
drop policy if exists bit_admin_lee on public.bitacora_taller;
create policy bit_admin_lee on public.bitacora_taller for select to authenticated
  using ((select public.es_admin()));
drop policy if exists sin_liquidaciones on public.bitacora_taller;
create policy sin_liquidaciones on public.bitacora_taller as restrictive for all to authenticated
  using (not (select public.es_liquidaciones()));
drop policy if exists sin_vigilante on public.bitacora_taller;
create policy sin_vigilante on public.bitacora_taller as restrictive for all to authenticated
  using (not (select public.es_vigilante()));

-- ---------------------------------------------------------------------------
-- 3) Paso 1: pedir la hoja (no espera)
-- ---------------------------------------------------------------------------
-- OJO con el control: dentro de una función SECURITY DEFINER current_user es el DUEÑO (postgres),
-- así que «current_user = postgres» deja pasar a cualquier cuenta. es_consola() mira session_user
-- y que no haya cuenta conectada: solo el cron y la consola (lo mismo que se corrigió en sql/243).
create or replace function public.bitacora_pedir()
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'net'
as $function$
declare v_url text; v_id bigint;
begin
  if not (select public.es_admin()) and not public.es_consola() then   -- el cron o la consola (sql/114)
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;
  select url into v_url from public.bitacora_taller_fuente where id = 1;
  if coalesce(btrim(v_url), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Falta configurar el enlace de la hoja de la bitácora.');
  end if;
  select net.http_get(v_url, timeout_milliseconds => 280000) into v_id;
  update public.bitacora_taller_fuente set request_id = v_id, pedido_en = now() where id = 1;
  return jsonb_build_object('ok', true, 'peticion', v_id, 'nota', 'La hoja se está descargando.');
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $function$;
revoke all on function public.bitacora_pedir() from public, anon;
grant execute on function public.bitacora_pedir() to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Paso 2: procesar lo que llegó
-- ---------------------------------------------------------------------------
create or replace function public.bitacora_procesar()
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'net'
as $function$
declare
  v_req bigint; v_hecho bigint; v_st int; v_err text; v_txt text;
  v_cab text[]; v_n int; v_falta text;
  v_leidas int := 0; v_sin_fecha int := 0; v_antes int; v_en_hoja int; v_toc int := 0;
  v_nuevas int; v_quitadas int := 0; v_freno boolean := false; v_out jsonb;
begin
  if not (select public.es_admin()) and not public.es_consola() then   -- el cron o la consola (sql/114)
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;

  select request_id, procesado_id into v_req, v_hecho from public.bitacora_taller_fuente where id = 1;
  if v_req is null then
    return jsonb_build_object('ok', false, 'error', 'No hay ninguna descarga pedida.');
  end if;
  if v_req is not distinct from v_hecho then
    return jsonb_build_object('ok', true, 'sin_cambios', true, 'nota', 'Esa descarga ya se había procesado.');
  end if;

  select status_code, error_msg, content into v_st, v_err, v_txt
    from net._http_response where id = v_req;
  if not found then
    return jsonb_build_object('ok', true, 'esperando', true, 'nota', 'La hoja todavía se está descargando.');
  end if;
  if coalesce(v_st, 0) <> 200 then
    return jsonb_build_object('ok', false,
      'error', 'La hoja respondió ' || coalesce(v_st::text, 'sin código') || coalesce(' - ' || v_err, ''));
  end if;

  drop table if exists _bit_lin;
  create temp table _bit_lin on commit drop as select * from public._bit_csv(v_txt);

  -- Encabezados normalizados (sin tildes, mayúsculas, un espacio): se lee POR NOMBRE, así una
  -- columna que cambie de lugar no daña nada. Si falta una de las básicas, se frena todo.
  select array(select public._norm_cab(h) from unnest(c) with ordinality as u(h, o) order by o)
    into v_cab from _bit_lin order by nro limit 1;
  v_n := coalesce(array_length(v_cab, 1), 0);
  select string_agg(k, ', ') into v_falta
    from unnest(array['KEY', 'FECHA', 'PLACA', '# INTERNO', 'ESTADO DEL PROCESO', 'HORA DE INGRESO']) as k
   where not (k = any (coalesce(v_cab, '{}')));
  if v_falta is not null then
    return jsonb_build_object('ok', false, 'error', 'La hoja cambió: no se encontró la columna ' || v_falta || '. No se cargó nada.');
  end if;

  drop table if exists _bit_fil;
  create temp table _bit_fil on commit drop as
  select jsonb_object(v_cab, (l.c || array_fill(''::text, array[v_n]))[1:v_n]) as r
    from _bit_lin l
   where l.nro > (select min(nro) from _bit_lin);

  drop table if exists _bit;
  create temp table _bit on commit drop as
  with g as (
    select r, public._bit_txt(r->>'KEY') as key,
           public._bit_txt(r->>'ESTADO DEL PROCESO') as estado_proceso,
           public._bit_txt(r->>'DIAGNOSTICO') as diagnostico
      from _bit_fil
  )
  select g.key,
         public._f_cl(r->>'FECHA') as fecha,
         public._bit_hora(r->>'HORA DE INGRESO') as hora_ingreso,
         public._bit_ts(r->>'HORA DEL SISTEMA') as registrado_en,
         nullif(upper(regexp_replace(coalesce(r->>'PLACA', ''), '\s', '', 'g')), '') as placa,
         nullif(regexp_replace(coalesce(r->>'# INTERNO', ''), '\D', '', 'g'), '') as movil,
         public._bit_txt(r->>'NOMBRE CONDUCTOR') as conductor,
         nullif(regexp_replace(coalesce(r->>'CEDULA', ''), '\D', '', 'g'), '') as cedula,
         public._bit_num(r->>'KILOMETRAJE') as kilometraje,
         public._bit_txt(r->>'VERSION DEL CONDUCTOR') as version_conductor,
         g.estado_proceso,
         case upper(coalesce(g.estado_proceso, ''))
           when 'VEHICULO PENDIENTE DE REVISION' then 'PENDIENTE'
           when 'REVISADO POR JEFE DE MANTENIMIENTO' then 'REVISADO'
           when 'REVISADO Y GESTIONADO POR COMPRAS' then 'GESTIONADO'
           else 'OTRO' end as etapa,
         public._bit_txt(r->>'ESTADO DE REVISION') as estado_revision,
         g.diagnostico,
         public._bit_tipo(g.diagnostico) as tipo,
         public._bit_sistemas(r->>'SISTEMA') as sistemas,
         public._bit_txt(r->>'SOLUCION') as solucion,
         case upper(public._bit_txt(r->>'REQUIERE PEDIDO DE RESPUESTOS')) when 'SI' then true when 'NO' then false end as requiere_repuestos,
         public._bit_txt(r->>'DESCRIPCION DE PEDIDO') as descripcion_pedido,
         public._bit_txt(r->>'GESTION DE RESPUESTOS') as gestion_repuestos,
         public._bit_txt(r->>'NIT PROVEEDOR') as nit_proveedor,
         public._bit_txt(r->>'PROVEEDOR') as proveedor,
         case when regexp_replace(coalesce(r->>'NUMERO DE ORDEN TM', ''), '[\s0]', '', 'g') = '' then null
              else public._bit_txt(r->>'NUMERO DE ORDEN TM') end as orden_tm,
         public._bit_num(r->>'PRECIO') as precio,
         public._bit_num(r->>'COSTO SINIESTRO') as costo_siniestro,
         public._f_cl(r->>'FECHA DE ENTREGA RESPUESTOS AREA DE COMPRA') as entrega_compras_fecha,
         public._bit_hora(r->>'HORA DE ENTREGA RESPUESTOS AREA DE COMPRA') as entrega_compras_hora,
         public._f_cl(r->>'FECHA DE ENTREGA RESPUESTOS JEFE MATENIMIENTO') as entrega_jefe_fecha,
         public._bit_hora(r->>'HORA DE ENTREGA RESPUESTOS JEFE MATENIMIENTO') as entrega_jefe_hora,
         public._bit_txt(r->>'PERSONAL DE ENTREGA') as personal_entrega,
         case upper(public._bit_txt(r->>'REQUIERE HERRAMIENTA')) when 'SI' then true when 'NO' then false end as requiere_herramienta,
         public._bit_txt(r->>'DESCRIPCION DE HERRAMIENTA') as descripcion_herramienta,
         public._f_cl(r->>'FECHA ESTIMADA DE SALIDA') as fecha_estimada_salida,
         public._f_cl(r->>'FECHA DE SALIDA DEL VEHICULO') as fecha_salida,
         public._bit_hora(r->>'HORA DE SALIDA') as hora_salida,
         jsonb_strip_nulls(jsonb_build_object(
           'firma_conductor', public._bit_txt(r->>'FIRMA CONDUCTOR'),
           'firma_entrega',   public._bit_txt(r->>'FIRMA ENTREGA RESPUESTOS'),
           'video_ingreso',   public._bit_txt(r->>'VIDEO DE INGRESO'),
           'video_salida',    public._bit_txt(r->>'VIDEO DE SALIDA'),
           'factura',         public._bit_txt(r->>'FACTURA'),
           'fotos', (select nullif(jsonb_agg(f), '[]'::jsonb) from (
                      select public._bit_txt(r->>('FOTO DANO DE VEHICULO ' || i)) as f
                        from generate_series(1, 5) as i) z where f is not null))) as adjuntos,
         (select jsonb_object_agg(k, btrim(v, E' \t\r\n')) from jsonb_each_text(r) as e(k, v)
           where btrim(coalesce(v, ''), E' \t\r\n') <> '') as datos_origen
    from g
   where g.key is not null;

  select count(*) into v_leidas from _bit;
  select count(*) into v_sin_fecha from _bit where fecha is null;
  delete from _bit a using _bit b where a.key = b.key and a.ctid < b.ctid;   -- por si se repite una KEY

  select count(*) into v_antes from public.bitacora_taller;
  select count(*) into v_en_hoja from public.bitacora_taller where en_hoja;

  with up as (
    insert into public.bitacora_taller as t (
      key, fecha, hora_ingreso, registrado_en, placa, movil, conductor, cedula, kilometraje,
      version_conductor, estado_proceso, etapa, estado_revision, diagnostico, tipo, sistemas,
      solucion, requiere_repuestos, descripcion_pedido, gestion_repuestos, nit_proveedor,
      proveedor, orden_tm, precio, costo_siniestro, entrega_compras_fecha, entrega_compras_hora,
      entrega_jefe_fecha, entrega_jefe_hora, personal_entrega, requiere_herramienta,
      descripcion_herramienta, fecha_estimada_salida, fecha_salida, hora_salida, adjuntos, datos_origen)
    select key, fecha, hora_ingreso, registrado_en, placa, movil, conductor, cedula, kilometraje,
      version_conductor, estado_proceso, etapa, estado_revision, diagnostico, tipo, sistemas,
      solucion, requiere_repuestos, descripcion_pedido, gestion_repuestos, nit_proveedor,
      proveedor, orden_tm, precio, costo_siniestro, entrega_compras_fecha, entrega_compras_hora,
      entrega_jefe_fecha, entrega_jefe_hora, personal_entrega, requiere_herramienta,
      descripcion_herramienta, fecha_estimada_salida, fecha_salida, hora_salida, adjuntos, datos_origen
      from _bit where fecha is not null
    on conflict (key) do update set
      fecha = excluded.fecha, hora_ingreso = excluded.hora_ingreso, registrado_en = excluded.registrado_en,
      placa = excluded.placa, movil = excluded.movil, conductor = excluded.conductor,
      cedula = excluded.cedula, kilometraje = excluded.kilometraje,
      version_conductor = excluded.version_conductor, estado_proceso = excluded.estado_proceso,
      etapa = excluded.etapa, estado_revision = excluded.estado_revision,
      diagnostico = excluded.diagnostico, tipo = excluded.tipo, sistemas = excluded.sistemas,
      solucion = excluded.solucion, requiere_repuestos = excluded.requiere_repuestos,
      descripcion_pedido = excluded.descripcion_pedido, gestion_repuestos = excluded.gestion_repuestos,
      nit_proveedor = excluded.nit_proveedor, proveedor = excluded.proveedor,
      orden_tm = excluded.orden_tm, precio = excluded.precio, costo_siniestro = excluded.costo_siniestro,
      entrega_compras_fecha = excluded.entrega_compras_fecha, entrega_compras_hora = excluded.entrega_compras_hora,
      entrega_jefe_fecha = excluded.entrega_jefe_fecha, entrega_jefe_hora = excluded.entrega_jefe_hora,
      personal_entrega = excluded.personal_entrega, requiere_herramienta = excluded.requiere_herramienta,
      descripcion_herramienta = excluded.descripcion_herramienta,
      fecha_estimada_salida = excluded.fecha_estimada_salida, fecha_salida = excluded.fecha_salida,
      hora_salida = excluded.hora_salida, adjuntos = excluded.adjuntos, datos_origen = excluded.datos_origen,
      en_hoja = true, actualizado_en = now()
    where t.datos_origen is distinct from excluded.datos_origen or not t.en_hoja
    returning 1
  ) select count(*) into v_toc from up;

  v_nuevas := (select count(*) from public.bitacora_taller) - v_antes;

  -- Lo que ya no está en la hoja: se marca, no se borra. Con freno por si la descarga llegó a medias.
  if v_leidas < 0.9 * v_en_hoja then
    v_freno := true;
  else
    update public.bitacora_taller t set en_hoja = false, actualizado_en = now()
     where t.en_hoja and not exists (select 1 from _bit b where b.key = t.key);
    get diagnostics v_quitadas = row_count;
  end if;

  v_out := jsonb_build_object('ok', true,
    'leidas', v_leidas, 'sin_fecha', v_sin_fecha,
    'nuevas', v_nuevas, 'actualizadas', greatest(0, v_toc - v_nuevas),
    'quitadas', v_quitadas, 'freno', v_freno,
    'desde', (select min(fecha) from _bit), 'hasta', (select max(fecha) from _bit),
    'total', (select count(*) from public.bitacora_taller where en_hoja));

  update public.bitacora_taller_fuente
     set procesado_id = v_req, procesado_en = now(), resultado = v_out
   where id = 1;
  return v_out;
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $function$;
revoke all on function public.bitacora_procesar() from public, anon;
grant execute on function public.bitacora_procesar() to authenticated;

-- ---------------------------------------------------------------------------
-- 5) El tablero (solo administración)
-- ---------------------------------------------------------------------------
-- Cada ingreso con: su etapa, la salida (de la hoja o, si la hoja no la tiene, de CloudFleet),
-- los días en taller y las alertas de calidad del dato.
create or replace function public.bitacora_tablero(
  p_desde date, p_hasta date, p_movil text default null, p_etapa text default null, p_tipo text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_mov text := nullif(upper(regexp_replace(coalesce(p_movil, ''), '\s', '', 'g')), '');
  v_out jsonb; v_cf_desde date; v_lim int := 4000;
begin
  if not (select public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde then
    return jsonb_build_object('ok', false, 'error', 'Revise las fechas.');
  end if;
  select (min(fecha_taller) at time zone 'America/Bogota')::date into v_cf_desde from public.taller_ordenes;

  with b as (
    select t.*
      from public.bitacora_taller t
     where t.en_hoja and t.fecha between p_desde and p_hasta
       and (v_mov is null or t.movil = v_mov or t.placa = v_mov)
       and (p_tipo is null or coalesce(t.tipo, 'SIN_DATO') = p_tipo)
  ),
  cf as (   -- la orden de CloudFleet del mismo bus, un día antes o después de la llegada
    select distinct on (b.key) b.key, o.numero, o.estado, o.tipo, o.motivo, o.falla,
           o.fecha_taller, o.salio_en, o.cierre_tecnico_en, o.costo_total
      from b join public.taller_ordenes o
        on o.movil = b.movil
       and (o.fecha_taller at time zone 'America/Bogota')::date between b.fecha - 1 and b.fecha + 1
     order by b.key, abs((o.fecha_taller at time zone 'America/Bogota')::date - b.fecha), o.numero
  ),
  par as (select numero_interno::text as ni, upper(replace(placa, ' ', '')) as pl from public.parque_automotor),
  rep as (select placa, fecha, hora_ingreso from public.bitacora_taller where en_hoja
           group by 1, 2, 3 having count(*) > 1),
  x0 as (
    select b.*, cf.numero as cf_numero, cf.estado as cf_estado, cf.tipo as cf_tipo,
           coalesce(cf.falla, cf.motivo) as cf_motivo, cf.costo_total as cf_costo,
           case when b.fecha_salida is not null
                then (b.fecha_salida + coalesce(b.hora_salida, '00:00'::time)) at time zone 'America/Bogota'
                else coalesce(cf.salio_en, cf.cierre_tecnico_en) end as salida_en,
           case when b.fecha_salida is not null then 'HOJA'
                when coalesce(cf.salio_en, cf.cierre_tecnico_en) is not null then 'CLOUDFLEET' end as salida_fuente,
           (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota' as ingreso_en
      from b left join cf on cf.key = b.key
  ),
  x as (
    select x0.*,
           case when x0.salida_en is null then null
                else greatest(0, round(extract(epoch from (x0.salida_en - x0.ingreso_en)) / 3600.0, 1)) end as horas,
           (x0.salida_en is null) as en_taller,
           array_remove(array[
             case when x0.fecha_salida < x0.fecha then 'SALIDA_ANTES' end,
             case when x0.precio > 20000000 then 'PRECIO_RARO' end,
             case when x0.kilometraje > 2000000 then 'KM_RARO' end,
             case when not exists (select 1 from par where par.pl = x0.placa and par.ni = x0.movil) then 'NO_CUADRA_PARQUE' end,
             case when exists (select 1 from rep where rep.placa = x0.placa and rep.fecha = x0.fecha
                                  and rep.hora_ingreso is not distinct from x0.hora_ingreso) then 'REPETIDO' end,
             case when x0.etapa = 'GESTIONADO' and x0.requiere_repuestos and x0.orden_tm is null then 'SIN_ORDEN' end,
             case when x0.salida_en is null and x0.fecha < v_hoy - 7 then 'SIN_SALIDA' end,
             case when x0.etapa = 'PENDIENTE' and x0.cf_numero is null and x0.fecha >= v_cf_desde then 'SIN_CLOUDFLEET' end
           ], null) as alertas
      from x0
  ),
  f as (select * from x where p_etapa is null or (case when p_etapa = 'EN_TALLER' then en_taller else etapa = p_etapa end))
  select jsonb_build_object('ok', true,
    'hoy', v_hoy, 'cf_desde', v_cf_desde,
    'sync', (select jsonb_build_object('pedido_en', pedido_en, 'procesado_en', procesado_en, 'resultado', resultado,
                                       'hace_min', round(extract(epoch from (now() - procesado_en)) / 60))
               from public.bitacora_taller_fuente where id = 1),
    'resumen', (select jsonb_build_object(
        'ingresos', count(*), 'buses', count(distinct movil),
        'en_taller', count(*) filter (where en_taller),
        'con_salida', count(*) filter (where not en_taller),
        'salida_cf', count(*) filter (where salida_fuente = 'CLOUDFLEET'),
        'prom_horas', round(avg(horas) filter (where horas is not null), 1),
        'mediana_horas', percentile_cont(0.5) within group (order by horas) filter (where horas is not null),
        'repuestos', count(*) filter (where requiere_repuestos),
        'costo', coalesce(sum(precio) filter (where 'PRECIO_RARO' <> all (alertas)), 0),
        'con_alerta', count(*) filter (where cardinality(alertas) > 0),
        'pendientes', count(*) filter (where etapa = 'PENDIENTE'),
        'con_cf', count(*) filter (where cf_numero is not null)) from f),
    'etapas', (select jsonb_build_object(
        'ingreso', count(*),
        'diagnostico', count(*) filter (where diagnostico is not null or cf_numero is not null),
        'repuestos', count(*) filter (where requiere_repuestos),
        'compras', count(*) filter (where entrega_compras_fecha is not null),
        'jefe', count(*) filter (where entrega_jefe_fecha is not null),
        'salida', count(*) filter (where not en_taller)) from f),
    'alertas', (select coalesce(jsonb_object_agg(a, n), '{}'::jsonb)
                  from (select a, count(*) as n from f, unnest(alertas) as a group by a) z),
    'por_tipo', (select coalesce(jsonb_agg(jsonb_build_object('tipo', t, 'n', n) order by n desc), '[]'::jsonb)
                   from (select coalesce(tipo, case when cf_tipo is not null then 'CF_' || cf_tipo else 'SIN_DATO' end) as t, count(*) as n
                           from f group by 1) z),
    'por_sistema', (select coalesce(jsonb_agg(jsonb_build_object('sistema', s, 'n', n) order by n desc), '[]'::jsonb)
                      from (select s, count(*) as n from f, unnest(sistemas) as s group by s order by 2 desc limit 15) z),
    'por_proveedor', (select coalesce(jsonb_agg(jsonb_build_object('proveedor', p, 'n', n, 'costo', c) order by c desc nulls last), '[]'::jsonb)
                        from (select proveedor as p, count(*) as n,
                                     sum(precio) filter (where 'PRECIO_RARO' <> all (alertas)) as c
                                from f where proveedor is not null group by 1 order by 3 desc nulls last limit 15) z),
    'por_bus', (select coalesce(jsonb_agg(jsonb_build_object('movil', m, 'placa', pl, 'n', n, 'horas', h, 'costo', c) order by n desc), '[]'::jsonb)
                  from (select movil as m, max(placa) as pl, count(*) as n, sum(horas) as h,
                               sum(precio) filter (where 'PRECIO_RARO' <> all (alertas)) as c
                          from f group by 1 order by 3 desc limit 15) z),
    'total', (select count(*) from f),
    'cortado', (select count(*) > v_lim from f),
    'filas', (select coalesce(jsonb_agg(jsonb_build_object(
        'key', key, 'fecha', fecha, 'hora', hora_ingreso, 'ingreso_en', ingreso_en, 'registrado_en', registrado_en,
        'movil', movil, 'placa', placa, 'conductor', conductor, 'km', kilometraje,
        'version', version_conductor, 'estado_proceso', estado_proceso, 'etapa', etapa,
        'estado_revision', estado_revision, 'diagnostico', diagnostico, 'tipo', tipo, 'sistemas', sistemas,
        'solucion', solucion, 'repuestos', requiere_repuestos, 'pedido', descripcion_pedido,
        'gestion', gestion_repuestos, 'nit', nit_proveedor, 'proveedor', proveedor, 'orden_tm', orden_tm,
        'precio', precio, 'costo_siniestro', costo_siniestro,
        'compras_fecha', entrega_compras_fecha, 'compras_hora', entrega_compras_hora,
        'jefe_fecha', entrega_jefe_fecha, 'jefe_hora', entrega_jefe_hora, 'entrego', personal_entrega,
        'herramienta', descripcion_herramienta, 'estimada', fecha_estimada_salida,
        'fecha_salida', fecha_salida, 'hora_salida', hora_salida, 'salida_en', salida_en,
        'salida_fuente', salida_fuente, 'horas', horas, 'en_taller', en_taller, 'adjuntos', adjuntos,
        'cf_numero', cf_numero, 'cf_estado', cf_estado, 'cf_tipo', cf_tipo, 'cf_motivo', cf_motivo,
        'alertas', alertas) order by fecha desc, hora_ingreso desc nulls last, key), '[]'::jsonb)
        from (select * from f order by fecha desc, hora_ingreso desc nulls last, key limit v_lim) z)
  ) into v_out;
  return v_out;
end $function$;
revoke all on function public.bitacora_tablero(date, date, text, text, text) from public, anon;
grant execute on function public.bitacora_tablero(date, date, text, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 6) Crons: pedir cada hora de 6:20 a 19:20 de Colombia (11:20 a 00:20 UTC) y procesar a los
--    5, 15 y 30 minutos. El intento que encuentra la respuesta la carga; los otros salen de una.
-- ---------------------------------------------------------------------------
select cron.unschedule('bit-pedir') where exists (select 1 from cron.job where jobname = 'bit-pedir');
select cron.unschedule('bit-procesar') where exists (select 1 from cron.job where jobname = 'bit-procesar');
select cron.schedule('bit-pedir',    '20 0,11-23 * * *',       $cron$select public.bitacora_pedir()$cron$);
select cron.schedule('bit-procesar', '25,35,50 0,11-23 * * *', $cron$select public.bitacora_procesar()$cron$);

-- ---------------------------------------------------------------------------
-- El enlace se carga APARTE (no va en el repositorio):
--   insert into public.bitacora_taller_fuente (id, url) values (1, '<enlace del CSV publicado>')
--   on conflict (id) do update set url = excluded.url;
-- ---------------------------------------------------------------------------
