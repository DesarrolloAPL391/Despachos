-- 271: CASOS DEL TALLER — la bitácora dividida en pasos (22/12/2026).
--
-- Pedido (22/12): «dividir la aplicación de la bitácora para que desde la portería registren el vehículo, después
-- pase al diagnóstico y después ya pase para órdenes de trabajo», y «cómo hacemos para que la información esté en
-- Supabase y que podamos anexarle más». El usuario aprobó (22/12, «si hazlo»): cada llegada NUEVA de la hoja del taller
-- (desde taller_casos_config.desde_hoja = 22/12/2026) se vuelve un CASO, y el resto del proceso se anota en el ERP:
--   1. llegada (hoy la trae la hoja; portería del taller la podrá registrar en el ERP)
--   2. diagnóstico (jefe de mantenimiento)       3. orden de trabajo: trabajos + mecánico + repuestos (jefe)
--   4. pedido y entrega de repuestos (compras)    5. trabajos hechos (mecánico o jefe)
--   6. listo para salir (jefe)                    7. salida (portería)
-- Los ingresos VIEJOS de la hoja se dejan como están («no hay que cerrar ningún caso»). Nada se escribe en la hoja ni
-- en bitacora_taller (la carga de cada hora la reescribe): lo del ERP va en estas tablas, amarradas por la KEY de
-- AppSheet (bit_key). De la llegada manda la hoja: si allá la corrigen, el caso se actualiza. Nada que ver con
-- CloudFleet (sus tablas taller_config/taller_ordenes/... son otra cosa y no se tocan).
-- Por ahora solo administración (_tcaso_puede); para abrirlo al taller por roles se cambia esa función.
-- Las tablas no se leen directo (RLS sin políticas): solo por taller_casos_tablero y taller_caso_anotar.

-- ---------------------------------------------------------------------------
-- 1) Tablas
-- ---------------------------------------------------------------------------
create table if not exists public.taller_casos_config (
  id             boolean primary key default true check (id),
  desde_hoja     date not null default date '2026-12-22',   -- desde qué día la hoja abre casos (lo viejo se deja así)
  actualizado_en timestamptz not null default now()
);
insert into public.taller_casos_config (id) values (true) on conflict (id) do nothing;
alter table public.taller_casos_config enable row level security;
revoke all on public.taller_casos_config from public, anon, authenticated;

create sequence if not exists public.taller_casos_ot_seq;
revoke all on sequence public.taller_casos_ot_seq from public, anon, authenticated;

create table if not exists public.taller_casos (
  id               bigint generated always as identity primary key,
  origen           text not null check (origen in ('HOJA', 'ERP')),
  bit_key          text unique,                    -- KEY de AppSheet (bitacora_taller.key) si la llegada está en la hoja
  -- 1. llegada
  movil            text,
  placa            text,
  conductor        text,
  km               bigint,
  relato           text,                           -- lo que cuenta el conductor
  fotos            int not null default 0,
  llegada_en       timestamptz not null,
  llegada          jsonb not null default '{}'::jsonb,   -- {por, nombre, en}; de la hoja: {nombre: 'Hoja del taller'}
  -- 2. diagnóstico
  revision         text check (revision in ('MECANICO', 'SINIESTRO', 'PREOPERACIONAL')),
  tipo             text check (tipo in ('PREVENTIVO', 'CORRECTIVO', 'COLISION', 'OTRO')),
  sistemas         text[],
  diagnostico      text,
  salida_estimada  date,
  diag             jsonb,                          -- {por, nombre, en}: quién y cuándo
  -- 3. orden de trabajo (los trabajos y repuestos van en sus tablas)
  ot_numero        text unique,
  ot_mecanico      text,
  ot_obs           text,
  ot               jsonb,
  -- 4. compras
  proveedor        text,
  nit              text,
  orden_tm         text,
  precio           bigint,
  pedido           jsonb,
  entrega_en       timestamptz,
  entrega_recibe   text,
  entrega          jsonb,
  -- 6. listo para salir
  listo_obs        text,
  listo            jsonb,
  -- 7. salida
  salida_en        timestamptz,
  salida_conductor text,
  salida_km        bigint,
  salida_obs       text,
  salida           jsonb,
  historial        jsonb not null default '[]'::jsonb,   -- correcciones: cómo estaba antes, quién y cuándo
  creado_en        timestamptz not null default now(),
  actualizado_en   timestamptz not null default now()
);
comment on table public.taller_casos is
  'Casos del taller (sql/271): cada llegada al taller y su proceso. Solo por taller_casos_tablero / taller_caso_anotar.';
create index if not exists taller_casos_abiertos on public.taller_casos (movil) where salida_en is null;
create index if not exists taller_casos_salida on public.taller_casos (salida_en);
alter table public.taller_casos enable row level security;
revoke all on public.taller_casos from public, anon, authenticated;

create table if not exists public.taller_casos_trabajos (
  id       bigint generated always as identity primary key,
  caso_id  bigint not null references public.taller_casos (id) on delete cascade,
  orden    smallint not null,
  texto    text not null,
  sistema  text,
  hecho_en timestamptz,
  hecho    jsonb                                   -- {por, nombre, en, mecanico}
);
create index if not exists taller_casos_trabajos_caso on public.taller_casos_trabajos (caso_id);
alter table public.taller_casos_trabajos enable row level security;
revoke all on public.taller_casos_trabajos from public, anon, authenticated;

create table if not exists public.taller_casos_repuestos (
  id       bigint generated always as identity primary key,
  caso_id  bigint not null references public.taller_casos (id) on delete cascade,
  orden    smallint not null,
  texto    text not null,
  cantidad numeric(8, 2) not null check (cantidad > 0)
);
create index if not exists taller_casos_repuestos_caso on public.taller_casos_repuestos (caso_id);
alter table public.taller_casos_repuestos enable row level security;
revoke all on public.taller_casos_repuestos from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) Ayudas (ninguna se llama desde la app)
-- ---------------------------------------------------------------------------
-- Quién trabaja los casos. Hoy: administración. Para abrirlo a portería, jefe, compras y mecánicos se cambia aquí.
create or replace function public._tcaso_puede()
returns boolean language sql stable security definer set search_path to 'public' as $function$
  select public.es_admin();
$function$;

create or replace function public._tcaso_firma()
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select jsonb_build_object('por', auth.uid(), 'en', now(),
    'nombre', (select coalesce(nullif(btrim(p.nombre), ''), p.email) from public.perfiles p where p.id = auth.uid()));
$function$;

-- '2026-12-22T08:30' (hora de Colombia, como la manda un <input type="datetime-local">) -> timestamptz; si no, null
create or replace function public._tcaso_local(v text)
returns timestamptz language plpgsql stable as $function$
begin
  if btrim(coalesce(v, '')) !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2})?$' then return null; end if;
  return btrim(v)::timestamp at time zone 'America/Bogota';
exception when others then return null;
end $function$;

-- 'aaaa-mm-dd' -> date; si no es una fecha, null
create or replace function public._tcaso_fecha(v text)
returns date language plpgsql immutable as $function$
begin
  if btrim(coalesce(v, '')) !~ '^\d{4}-\d{2}-\d{2}$' then return null; end if;
  return btrim(v)::date;
exception when others then return null;
end $function$;

-- solo los dígitos de un número escrito a mano ('455.210 km' -> 455210); null si no hay o es absurdo de largo
create or replace function public._tcaso_num(v text)
returns bigint language sql immutable as $function$
  select case when length(d) between 1 and 12 then d::bigint end
    from (select regexp_replace(coalesce(v, ''), '\D', '', 'g') as d) z;
$function$;

create or replace function public._tcaso_etapa(c public.taller_casos)
returns text language sql stable set search_path to 'public' as $function$
  select case
    when c.salida_en is not null then 'SALIO'
    when c.listo is not null then 'LISTO'
    when c.diag is null then 'POR_DIAGNOSTICAR'
    when c.ot is null then 'POR_ORDEN'
    when c.entrega is null and exists (select 1 from public.taller_casos_repuestos r where r.caso_id = c.id) then 'REPUESTOS'
    else 'REPARACION' end;
$function$;

-- El caso como lo pinta la app (misma forma que el ejemplo de la pantalla)
create or replace function public._tcaso_json(c public.taller_casos)
returns jsonb language sql stable set search_path to 'public' as $function$
  select jsonb_build_object(
    'id', c.id, 'origen', c.origen, 'bit_key', c.bit_key,
    'en_hoja', case when c.bit_key is null then null
                    else coalesce((select b.en_hoja from public.bitacora_taller b where b.key = c.bit_key), false) end,
    'movil', c.movil, 'placa', c.placa, 'conductor', c.conductor, 'km', c.km, 'relato', c.relato, 'fotos', c.fotos,
    'llegada', jsonb_build_object('en', c.llegada_en, 'por', coalesce(c.llegada->>'nombre', ''), 'anotado', c.llegada->'en'),
    'diag', case when c.diag is not null then jsonb_build_object(
        'revision', c.revision, 'tipo', c.tipo, 'sistemas', to_jsonb(coalesce(c.sistemas, '{}'::text[])),
        'diagnostico', c.diagnostico, 'estimada', c.salida_estimada, 'por', c.diag->>'nombre', 'en', c.diag->'en') end,
    'ot', case when c.ot is not null then jsonb_build_object(
        'numero', c.ot_numero, 'mecanico', c.ot_mecanico, 'obs', c.ot_obs, 'por', c.ot->>'nombre', 'en', c.ot->'en',
        'trabajos', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'texto', t.texto, 'sistema', t.sistema,
                        'hecho', case when t.hecho_en is not null then jsonb_build_object(
                          'por', coalesce(t.hecho->>'mecanico', t.hecho->>'nombre'), 'anoto', t.hecho->>'nombre', 'en', t.hecho_en) end)
                        order by t.orden, t.id), '[]'::jsonb)
                       from public.taller_casos_trabajos t where t.caso_id = c.id),
        'repuestos', (select coalesce(jsonb_agg(jsonb_build_object('texto', r.texto, 'cant', r.cantidad) order by r.orden, r.id), '[]'::jsonb)
                        from public.taller_casos_repuestos r where r.caso_id = c.id),
        'pedido', case when c.pedido is not null then jsonb_build_object('proveedor', c.proveedor, 'nit', c.nit,
                    'orden_tm', c.orden_tm, 'precio', c.precio, 'por', c.pedido->>'nombre', 'en', c.pedido->'en') end,
        'entrega', case when c.entrega is not null then jsonb_build_object('en', c.entrega_en, 'recibe', c.entrega_recibe,
                     'por', c.entrega->>'nombre', 'anotado', c.entrega->'en') end) end,
    'listo', case when c.listo is not null then jsonb_build_object('obs', c.listo_obs, 'por', c.listo->>'nombre', 'en', c.listo->'en') end,
    'salida', case when c.salida is not null then jsonb_build_object('conductor', c.salida_conductor, 'km', c.salida_km,
                'obs', c.salida_obs, 'por', c.salida->>'nombre', 'en', c.salida_en) end,
    'correcciones', jsonb_array_length(c.historial),
    'etapa', public._tcaso_etapa(c));
$function$;

-- Las llegadas nuevas de la hoja se vuelven casos. Si el mismo bus ya tiene un caso registrado en el ERP (±6 h) y
-- todavía sin su llegada de la hoja, se amarran en vez de duplicar. De la llegada manda la hoja.
create or replace function public._tcaso_desde_hoja()
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_desde date; r record; v_ing timestamptz; v_id bigint;
  n_new int := 0; n_enl int := 0; n_act int := 0;
begin
  select desde_hoja into v_desde from public.taller_casos_config where id;
  if v_desde is null then return jsonb_build_object('nuevos', 0, 'enlazados', 0, 'actualizados', 0); end if;
  perform pg_advisory_xact_lock(hashtext('taller_casos_desde_hoja'));

  update public.taller_casos c
     set movil = nullif(btrim(b.movil), ''), placa = nullif(btrim(b.placa), ''), conductor = nullif(btrim(b.conductor), ''),
         km = b.kilometraje, relato = b.version_conductor,
         llegada_en = (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota',
         fotos = case when jsonb_typeof(b.adjuntos->'fotos') = 'array' then jsonb_array_length(b.adjuntos->'fotos') else 0 end,
         actualizado_en = now()
    from public.bitacora_taller b
   where c.origen = 'HOJA' and b.key = c.bit_key and b.en_hoja
     and (c.movil, c.placa, c.conductor, c.km, c.relato, c.llegada_en) is distinct from
         (nullif(btrim(b.movil), ''), nullif(btrim(b.placa), ''), nullif(btrim(b.conductor), ''), b.kilometraje, b.version_conductor,
          (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota');
  get diagnostics n_act = row_count;

  for r in select b.* from public.bitacora_taller b
            where b.en_hoja and b.fecha >= v_desde
              and not exists (select 1 from public.taller_casos c where c.bit_key = b.key)
            order by b.fecha, b.hora_ingreso, b.key
            limit 500 loop
    v_ing := (r.fecha + coalesce(r.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota';
    v_id := null;
    select c.id into v_id from public.taller_casos c
     where c.origen = 'ERP' and c.bit_key is null and c.movil = nullif(btrim(r.movil), '')
       and abs(extract(epoch from c.llegada_en - v_ing)) <= 6 * 3600
     order by abs(extract(epoch from c.llegada_en - v_ing)) limit 1;
    if v_id is not null then
      update public.taller_casos set bit_key = r.key, actualizado_en = now() where id = v_id;
      n_enl := n_enl + 1;
    else
      insert into public.taller_casos (origen, bit_key, movil, placa, conductor, km, relato, fotos, llegada_en, llegada)
      values ('HOJA', r.key, nullif(btrim(r.movil), ''), nullif(btrim(r.placa), ''), nullif(btrim(r.conductor), ''),
              r.kilometraje, r.version_conductor,
              case when jsonb_typeof(r.adjuntos->'fotos') = 'array' then jsonb_array_length(r.adjuntos->'fotos') else 0 end,
              v_ing, jsonb_build_object('nombre', 'Hoja del taller', 'en', r.registrado_en))
      on conflict (bit_key) do nothing;
      n_new := n_new + 1;
    end if;
  end loop;
  return jsonb_build_object('nuevos', n_new, 'enlazados', n_enl, 'actualizados', n_act);
end $function$;

revoke all on function public._tcaso_puede() from public, anon, authenticated;
revoke all on function public._tcaso_firma() from public, anon, authenticated;
revoke all on function public._tcaso_local(text) from public, anon, authenticated;
revoke all on function public._tcaso_fecha(text) from public, anon, authenticated;
revoke all on function public._tcaso_num(text) from public, anon, authenticated;
revoke all on function public._tcaso_etapa(public.taller_casos) from public, anon, authenticated;
revoke all on function public._tcaso_json(public.taller_casos) from public, anon, authenticated;
revoke all on function public._tcaso_desde_hoja() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) Tablero: los casos abiertos + los que salieron en el periodo (trae primero las llegadas nuevas de la hoja)
-- ---------------------------------------------------------------------------
create or replace function public.taller_casos_tablero(p_desde date default null, p_hasta date default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_d date := coalesce(p_desde, v_hoy - 6);
  v_h date := coalesce(p_hasta, v_hoy);
  v_sync jsonb; v_cfg public.taller_casos_config;
begin
  if not (select public._tcaso_puede()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para los casos del taller.');
  end if;
  if v_h < v_d or v_h - v_d > 400 then
    return jsonb_build_object('ok', false, 'error', 'Periodo inválido (máximo 400 días).');
  end if;
  v_sync := public._tcaso_desde_hoja();
  select * into v_cfg from public.taller_casos_config where id;
  return jsonb_build_object(
    'ok', true, 'hoy', v_hoy, 'desde', v_d, 'hasta', v_h, 'desde_hoja', v_cfg.desde_hoja, 'sync', v_sync, 'puede', true,
    'hoja', (select jsonb_build_object('procesado_en', max(cargado_en)) from public.bitacora_taller),
    'casos', (select coalesce(jsonb_agg(public._tcaso_json(c) order by c.llegada_en desc, c.id desc), '[]'::jsonb)
                from public.taller_casos c
               where c.salida_en is null or (c.salida_en at time zone 'America/Bogota')::date between v_d and v_h),
    'catalogo', jsonb_build_object(
      'proveedores', (select coalesce(jsonb_agg(jsonb_build_object('p', p, 'nit', nit) order by p), '[]'::jsonb)
                        from (select max(upper(btrim(proveedor))) as p, max(nit) as nit
                                from (select proveedor, nit_proveedor as nit from public.bitacora_taller where proveedor is not null and en_hoja
                                      union all
                                      select proveedor, nit from public.taller_casos where proveedor is not null) z
                               group by upper(btrim(proveedor))) y),
      'mecanicos', (select coalesce(jsonb_agg(m order by m), '[]'::jsonb)
                      from (select distinct ot_mecanico as m from public.taller_casos where ot_mecanico is not null) z),
      'buses', (select coalesce(jsonb_agg(jsonb_build_array(numero_interno, placa) order by length(numero_interno), numero_interno), '[]'::jsonb)
                  from public.parque_automotor where numero_interno is not null and coalesce(estado, 'Activo') <> 'Desvinculado')));
end $function$;
revoke all on function public.taller_casos_tablero(date, date) from public, anon;
grant execute on function public.taller_casos_tablero(date, date) to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Anotar un paso
-- ---------------------------------------------------------------------------
-- p_paso: LLEGADA (p_id null) | DIAGNOSTICO | OT | PEDIDO | ENTREGA | TRABAJOS | LISTO | SALIDA
-- Corregir = volver a mandar el paso mientras el siguiente no esté hecho (lo de antes queda en historial).
create or replace function public.taller_caso_anotar(p_id bigint, p_paso text, p_datos jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  c public.taller_casos;
  d jsonb := coalesce(p_datos, '{}'::jsonb);
  v_paso text := upper(btrim(coalesce(p_paso, '')));
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_firma jsonb; v_antes jsonb; v_corr boolean := false;
  v_a text; v_b text; v_t text; v_n bigint; v_en timestamptz; v_f date; v_sis text[];
  v_trab jsonb; v_rep jsonb; v_prev jsonb; v_ids bigint[];
  v_movil text; v_placa text; v_id bigint;
  n_rep int; n_trab int; n_pend int; n int;
  c_sis constant text[] := array['FRENOS', 'SUSPENSION', 'CARROCERIA', 'ELECTRICO', 'LUBRICACION', 'TRANSMISION',
                                 'MOTOR', 'AIRE', 'REFRIGERACION', 'INYECCION', 'DIRECCION', 'RODAMIENTO'];
begin
  if not (select public._tcaso_puede()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para los casos del taller.');
  end if;
  if jsonb_typeof(d) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Datos inválidos.');
  end if;
  v_firma := public._tcaso_firma();

  -- 1. LLEGADA: registrada en el ERP (mientras portería use la hoja, la llegada entra sola desde allá)
  if v_paso = 'LLEGADA' then
    v_movil := nullif(btrim(d->>'movil'), '');
    if v_movil is null then return jsonb_build_object('ok', false, 'error', 'Escriba el número del bus.'); end if;
    select p.numero_interno, p.placa into v_movil, v_placa from public.parque_automotor p where p.numero_interno = v_movil limit 1;
    if not found then return jsonb_build_object('ok', false, 'error', 'Ese número de bus no está en el parque automotor.'); end if;
    v_a := btrim(coalesce(d->>'conductor', ''));
    if length(v_a) < 3 or length(v_a) > 120 then return jsonb_build_object('ok', false, 'error', 'Escriba el conductor que lo trae.'); end if;
    v_n := public._tcaso_num(d->>'km');
    if v_n is null or v_n < 1 or v_n > 2000000 then return jsonb_build_object('ok', false, 'error', 'Escriba el kilometraje.'); end if;
    v_b := btrim(coalesce(d->>'relato', ''));
    if length(v_b) < 3 or length(v_b) > 1000 then return jsonb_build_object('ok', false, 'error', 'Escriba qué le pasa al bus.'); end if;
    v_en := now();
    if nullif(btrim(coalesce(d->>'en', '')), '') is not null then
      v_en := public._tcaso_local(d->>'en');
      if v_en is null then return jsonb_build_object('ok', false, 'error', 'La fecha y hora de llegada no son válidas.'); end if;
      if v_en > now() + interval '10 minutes' then return jsonb_build_object('ok', false, 'error', 'La llegada no puede ser en el futuro.'); end if;
      if v_en < now() - interval '7 days' then return jsonb_build_object('ok', false, 'error', 'La llegada no puede ser de hace más de 7 días.'); end if;
    end if;
    perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || v_movil));
    select id into v_id from public.taller_casos where movil = v_movil and salida_en is null order by id limit 1;
    if v_id is not null then
      return jsonb_build_object('ok', false, 'error', format('El bus %s ya está en el taller (caso %s): primero se registra su salida.', v_movil, v_id));
    end if;
    insert into public.taller_casos (origen, movil, placa, conductor, km, relato, llegada_en, llegada)
    values ('ERP', v_movil, v_placa, v_a, v_n, v_b, v_en, v_firma)
    returning * into c;
    return jsonb_build_object('ok', true, 'id', c.id, 'caso', public._tcaso_json(c));
  end if;

  if p_id is null then return jsonb_build_object('ok', false, 'error', 'Falta el caso.'); end if;
  select * into c from public.taller_casos where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No se encontró ese caso.'); end if;
  if c.salida_en is not null then
    return jsonb_build_object('ok', false, 'error', 'Ese bus ya salió del taller: el caso está terminado.');
  end if;
  select count(*) into n_rep from public.taller_casos_repuestos where caso_id = c.id;
  select count(*), count(*) filter (where hecho_en is null) into n_trab, n_pend from public.taller_casos_trabajos where caso_id = c.id;
  v_antes := to_jsonb(c) - 'historial';

  -- 2. DIAGNÓSTICO
  if v_paso = 'DIAGNOSTICO' then
    if c.ot is not null then return jsonb_build_object('ok', false, 'error', 'Ya tiene orden de trabajo: el diagnóstico ya no se cambia.'); end if;
    v_corr := c.diag is not null;
    v_a := upper(btrim(coalesce(d->>'revision', '')));
    if v_a not in ('MECANICO', 'SINIESTRO', 'PREOPERACIONAL') then return jsonb_build_object('ok', false, 'error', 'Elija por qué se revisa.'); end if;
    v_b := upper(btrim(coalesce(d->>'tipo', '')));
    if v_b not in ('PREVENTIVO', 'CORRECTIVO', 'COLISION', 'OTRO') then return jsonb_build_object('ok', false, 'error', 'Elija el tipo de mantenimiento.'); end if;
    if coalesce(jsonb_typeof(d->'sistemas'), '') <> 'array' then return jsonb_build_object('ok', false, 'error', 'Marque al menos un sistema.'); end if;
    select array_agg(s order by array_position(c_sis, s)) into v_sis
      from (select distinct upper(btrim(x)) as s from jsonb_array_elements_text(d->'sistemas') x where btrim(x) <> '') z;
    if v_sis is null then return jsonb_build_object('ok', false, 'error', 'Marque al menos un sistema.'); end if;
    if not (v_sis <@ c_sis) then return jsonb_build_object('ok', false, 'error', 'Hay un sistema que no está en la lista.'); end if;
    v_t := btrim(coalesce(d->>'diagnostico', ''));
    if length(v_t) < 3 or length(v_t) > 2000 then return jsonb_build_object('ok', false, 'error', 'Escriba el diagnóstico.'); end if;
    v_f := null;
    if nullif(btrim(coalesce(d->>'estimada', '')), '') is not null then
      v_f := public._tcaso_fecha(d->>'estimada');
      if v_f is null or v_f < (c.llegada_en at time zone 'America/Bogota')::date or v_f > v_hoy + 365 then
        return jsonb_build_object('ok', false, 'error', 'La salida estimada debe ser una fecha desde la llegada y de menos de un año.');
      end if;
    end if;
    update public.taller_casos set revision = v_a, tipo = v_b, sistemas = v_sis, diagnostico = v_t, salida_estimada = v_f, diag = v_firma,
           historial = case when v_corr then historial || jsonb_build_array(jsonb_build_object('paso', v_paso, 'antes', v_antes, 'firma', v_firma)) else historial end,
           actualizado_en = now()
     where id = c.id returning * into c;

  -- 3. ORDEN DE TRABAJO: mecánico + trabajos + repuestos
  elsif v_paso = 'OT' then
    if c.diag is null then return jsonb_build_object('ok', false, 'error', 'Primero va el diagnóstico.'); end if;
    if c.ot is not null and (c.pedido is not null or n_pend < n_trab) then
      return jsonb_build_object('ok', false, 'error', 'La orden ya tiene pedido de repuestos o trabajos hechos: ya no se cambia.');
    end if;
    v_corr := c.ot is not null;
    v_a := btrim(coalesce(d->>'mecanico', ''));
    if length(v_a) < 3 or length(v_a) > 120 then return jsonb_build_object('ok', false, 'error', 'Escriba el mecánico asignado.'); end if;
    v_t := nullif(btrim(coalesce(d->>'obs', '')), '');
    if length(v_t) > 1000 then return jsonb_build_object('ok', false, 'error', 'La observación es muy larga (máximo 1.000 letras).'); end if;
    if coalesce(jsonb_typeof(d->'trabajos'), '') <> 'array' then return jsonb_build_object('ok', false, 'error', 'Escriba al menos un trabajo.'); end if;
    select coalesce(jsonb_agg(jsonb_build_object('texto', btrim(x->>'texto'), 'sistema', nullif(upper(btrim(coalesce(x->>'sistema', ''))), '')) order by k), '[]'::jsonb)
      into v_trab from jsonb_array_elements(d->'trabajos') with ordinality as t(x, k)
     where jsonb_typeof(x) = 'object' and btrim(coalesce(x->>'texto', '')) <> '';
    if jsonb_array_length(v_trab) = 0 then return jsonb_build_object('ok', false, 'error', 'Escriba al menos un trabajo.'); end if;
    if jsonb_array_length(v_trab) > 30 then return jsonb_build_object('ok', false, 'error', 'Máximo 30 trabajos por orden.'); end if;
    if exists (select 1 from jsonb_array_elements(v_trab) x where length(x->>'texto') < 3 or length(x->>'texto') > 300) then
      return jsonb_build_object('ok', false, 'error', 'Cada trabajo debe tener entre 3 y 300 letras.');
    end if;
    if exists (select 1 from jsonb_array_elements(v_trab) x where x->>'sistema' is not null and not (x->>'sistema' = any (c_sis))) then
      return jsonb_build_object('ok', false, 'error', 'Hay un trabajo con un sistema que no está en la lista.');
    end if;
    v_rep := '[]'::jsonb;
    if d ? 'repuestos' and jsonb_typeof(d->'repuestos') <> 'null' then
      if jsonb_typeof(d->'repuestos') <> 'array' then return jsonb_build_object('ok', false, 'error', 'Repuestos inválidos.'); end if;
      select coalesce(jsonb_agg(jsonb_build_object('texto', btrim(x->>'texto'), 'cant', btrim(coalesce(x->>'cant', '1'))) order by k), '[]'::jsonb)
        into v_rep from jsonb_array_elements(d->'repuestos') with ordinality as t(x, k)
       where jsonb_typeof(x) = 'object' and btrim(coalesce(x->>'texto', '')) <> '';
    end if;
    if jsonb_array_length(v_rep) > 50 then return jsonb_build_object('ok', false, 'error', 'Máximo 50 repuestos por orden.'); end if;
    if exists (select 1 from jsonb_array_elements(v_rep) x where length(x->>'texto') < 2 or length(x->>'texto') > 300) then
      return jsonb_build_object('ok', false, 'error', 'Cada repuesto debe tener entre 2 y 300 letras.');
    end if;
    if exists (select 1 from jsonb_array_elements(v_rep) x
                where case when x->>'cant' ~ '^\d{1,4}([.,]\d{1,2})?$' then replace(x->>'cant', ',', '.')::numeric <= 0 else true end) then
      return jsonb_build_object('ok', false, 'error', 'Revise la cantidad de los repuestos (de 1 a 9.999).');
    end if;
    if v_corr then
      select jsonb_build_object(
               'trabajos', (select coalesce(jsonb_agg(jsonb_build_object('texto', texto, 'sistema', sistema) order by orden), '[]'::jsonb)
                              from public.taller_casos_trabajos where caso_id = c.id),
               'repuestos', (select coalesce(jsonb_agg(jsonb_build_object('texto', texto, 'cant', cantidad) order by orden), '[]'::jsonb)
                               from public.taller_casos_repuestos where caso_id = c.id)) into v_prev;
      delete from public.taller_casos_trabajos where caso_id = c.id;
      delete from public.taller_casos_repuestos where caso_id = c.id;
    end if;
    insert into public.taller_casos_trabajos (caso_id, orden, texto, sistema)
    select c.id, k, x->>'texto', x->>'sistema' from jsonb_array_elements(v_trab) with ordinality as t(x, k);
    insert into public.taller_casos_repuestos (caso_id, orden, texto, cantidad)
    select c.id, k, x->>'texto', replace(x->>'cant', ',', '.')::numeric from jsonb_array_elements(v_rep) with ordinality as t(x, k);
    update public.taller_casos
       set ot_numero = case when ot_numero is null then 'OT-' || lpad(nextval('public.taller_casos_ot_seq')::text, 5, '0') else ot_numero end,
           ot_mecanico = v_a, ot_obs = v_t, ot = v_firma,
           historial = case when v_corr then historial || jsonb_build_array(jsonb_build_object('paso', v_paso, 'antes', v_antes || v_prev,
                         'firma', v_firma)) else historial end,
           actualizado_en = now()
     where id = c.id returning * into c;

  -- 4a. PEDIDO de repuestos (compras)
  elsif v_paso = 'PEDIDO' then
    if c.ot is null then return jsonb_build_object('ok', false, 'error', 'Primero va la orden de trabajo.'); end if;
    if n_rep = 0 then return jsonb_build_object('ok', false, 'error', 'La orden de trabajo no lleva repuestos.'); end if;
    if c.entrega is not null then return jsonb_build_object('ok', false, 'error', 'Los repuestos ya se entregaron: el pedido ya no se cambia.'); end if;
    v_corr := c.pedido is not null;
    v_a := upper(btrim(coalesce(d->>'proveedor', '')));
    if length(v_a) < 2 or length(v_a) > 150 then return jsonb_build_object('ok', false, 'error', 'Escriba el proveedor.'); end if;
    v_b := nullif(btrim(coalesce(d->>'nit', '')), '');
    if v_b is not null and v_b !~ '^[0-9][0-9. -]{0,18}[0-9]$' then return jsonb_build_object('ok', false, 'error', 'El NIT solo lleva números (y el guion del dígito de verificación).'); end if;
    v_t := btrim(coalesce(d->>'orden_tm', ''));
    if length(v_t) < 1 or length(v_t) > 40 then return jsonb_build_object('ok', false, 'error', 'Escriba la orden TM.'); end if;
    v_n := public._tcaso_num(d->>'precio');
    if v_n is null then return jsonb_build_object('ok', false, 'error', 'Escriba el precio (0 si no tuvo costo).'); end if;
    if v_n > 100000000 then return jsonb_build_object('ok', false, 'error', 'El precio pasa de 100 millones: revíselo.'); end if;
    update public.taller_casos set proveedor = v_a, nit = v_b, orden_tm = v_t, precio = v_n, pedido = v_firma,
           historial = case when v_corr then historial || jsonb_build_array(jsonb_build_object('paso', v_paso, 'antes', v_antes, 'firma', v_firma)) else historial end,
           actualizado_en = now()
     where id = c.id returning * into c;

  -- 4b. ENTREGA de repuestos (compras)
  elsif v_paso = 'ENTREGA' then
    if c.pedido is null then return jsonb_build_object('ok', false, 'error', 'Primero se anota el pedido.'); end if;
    if c.listo is not null then return jsonb_build_object('ok', false, 'error', 'El bus ya está listo para salir.'); end if;
    v_corr := c.entrega is not null;
    v_en := public._tcaso_local(d->>'en');
    if v_en is null then return jsonb_build_object('ok', false, 'error', 'Escriba la fecha y la hora de la entrega.'); end if;
    if v_en > now() + interval '10 minutes' then return jsonb_build_object('ok', false, 'error', 'La fecha y hora no pueden ser en el futuro.'); end if;
    if v_en < (c.pedido->>'en')::timestamptz - interval '1 minute' then
      return jsonb_build_object('ok', false, 'error', 'La entrega no puede ser antes del pedido.');
    end if;
    v_a := btrim(coalesce(d->>'recibe', ''));
    if length(v_a) < 3 or length(v_a) > 120 then return jsonb_build_object('ok', false, 'error', 'Escriba quién recibe los repuestos.'); end if;
    update public.taller_casos set entrega_en = v_en, entrega_recibe = v_a, entrega = v_firma,
           historial = case when v_corr then historial || jsonb_build_array(jsonb_build_object('paso', v_paso, 'antes', v_antes, 'firma', v_firma)) else historial end,
           actualizado_en = now()
     where id = c.id returning * into c;

  -- 5. TRABAJOS hechos (el mecánico, o el jefe por él)
  elsif v_paso = 'TRABAJOS' then
    if c.ot is null then return jsonb_build_object('ok', false, 'error', 'Primero va la orden de trabajo.'); end if;
    if c.listo is not null then return jsonb_build_object('ok', false, 'error', 'El bus ya está listo para salir.'); end if;
    if coalesce(jsonb_typeof(d->'hechos'), '') <> 'array' then return jsonb_build_object('ok', false, 'error', 'Marque al menos un trabajo terminado.'); end if;
    select array_agg(distinct x::bigint) into v_ids from jsonb_array_elements_text(d->'hechos') x where x ~ '^\d{1,15}$';
    update public.taller_casos_trabajos set hecho_en = now(), hecho = v_firma || jsonb_build_object('mecanico', c.ot_mecanico)
     where caso_id = c.id and id = any (coalesce(v_ids, '{}'::bigint[])) and hecho_en is null;
    get diagnostics n = row_count;
    if n = 0 then return jsonb_build_object('ok', false, 'error', 'Marque al menos un trabajo terminado.'); end if;
    update public.taller_casos set actualizado_en = now() where id = c.id returning * into c;

  -- 6. LISTO para salir (jefe)
  elsif v_paso = 'LISTO' then
    if c.ot is null then return jsonb_build_object('ok', false, 'error', 'Primero va la orden de trabajo.'); end if;
    if c.listo is not null then return jsonb_build_object('ok', false, 'error', 'Ya está listo para salir.'); end if;
    if n_pend > 0 then return jsonb_build_object('ok', false, 'error', case when n_pend = 1 then 'Falta 1 trabajo por terminar.' else format('Faltan %s trabajos por terminar.', n_pend) end); end if;
    if n_rep > 0 and c.entrega is null then return jsonb_build_object('ok', false, 'error', 'Faltan los repuestos por entregar.'); end if;
    v_t := btrim(coalesce(d->>'obs', ''));
    if length(v_t) < 3 or length(v_t) > 2000 then return jsonb_build_object('ok', false, 'error', 'Escriba el trabajo realizado.'); end if;
    update public.taller_casos set listo_obs = v_t, listo = v_firma, actualizado_en = now() where id = c.id returning * into c;

  -- 7. SALIDA (portería)
  elsif v_paso = 'SALIDA' then
    if c.listo is null then return jsonb_build_object('ok', false, 'error', 'El jefe de mantenimiento todavía no lo deja listo para salir.'); end if;
    v_a := btrim(coalesce(d->>'conductor', ''));
    if length(v_a) < 3 or length(v_a) > 120 then return jsonb_build_object('ok', false, 'error', 'Escriba el conductor que se lo lleva.'); end if;
    v_n := null;
    if nullif(btrim(coalesce(d->>'km', '')), '') is not null then
      v_n := public._tcaso_num(d->>'km');
      if v_n is null or v_n > 2000000 then return jsonb_build_object('ok', false, 'error', 'El kilometraje no es válido.'); end if;
      if c.km is not null and v_n < c.km then
        return jsonb_build_object('ok', false, 'error', format('El kilometraje no puede ser menor que el de la llegada (%s).', replace(to_char(c.km, 'FM999,999,999'), ',', '.')));
      end if;
    end if;
    v_t := nullif(btrim(coalesce(d->>'obs', '')), '');
    if length(v_t) > 500 then return jsonb_build_object('ok', false, 'error', 'La observación es muy larga (máximo 500 letras).'); end if;
    update public.taller_casos set salida_en = now(), salida_conductor = v_a, salida_km = v_n, salida_obs = v_t, salida = v_firma,
           actualizado_en = now()
     where id = c.id returning * into c;

  else
    return jsonb_build_object('ok', false, 'error', 'Paso desconocido.');
  end if;

  return jsonb_build_object('ok', true, 'id', c.id, 'caso', public._tcaso_json(c));
end $function$;
revoke all on function public.taller_caso_anotar(bigint, text, jsonb) from public, anon;
grant execute on function public.taller_caso_anotar(bigint, text, jsonb) to authenticated;

notify pgrst, 'reload schema';
