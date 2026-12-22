-- 270: BITÁCORA DE TALLER — anotar en el ERP lo que la hoja ya no trae (22/12/2026).
--
-- Pedido (22/12): «tenemos que hacer que esto funcione y que se tenga para ingresar la información». Desde el
-- 09/09/2026 la hoja de AppSheet solo trae la LLEGADA del bus. La llegada sigue entrando por la hoja (para quien la
-- anota no cambia nada) y el resto del proceso se anota en el ERP sobre cada ingreso:
--   2. revisión y diagnóstico (jefe de mantenimiento)   3. pedido de repuestos (compras)
--   4. compras entrega los repuestos                    5. el jefe de mantenimiento los recibe
--   6. salida del vehículo
-- Lo del ERP va en su PROPIA tabla (bitacora_gestion, por la KEY de AppSheet): la carga de la hoja cada hora
-- reescribe bitacora_taller y no la toca. Lo que la hoja tenga manda: si un paso ya está en la hoja, no se anota.
-- Los ingresos viejos que nunca van a tener su salida se pueden cerrar «sin registro» (uno o en bloque): dejan de
-- contar como «en el taller». Nada se escribe en la hoja de Google. Nada tiene que ver con CloudFleet.
-- Por ahora solo administración anota (_bit_puede_anotar); para abrirlo al taller basta cambiar esa función.
-- bitacora_tablero conserva su firma (la app publicada la llama con p_cf = false) y ahora une la hoja con el ERP.

-- ---------------------------------------------------------------------------
-- 1) Tabla de lo anotado en el ERP
-- ---------------------------------------------------------------------------
create table if not exists public.bitacora_gestion (
  key                     text primary key,            -- KEY de AppSheet (bitacora_taller.key)
  -- 2. revisión y diagnóstico
  version_conductor       text,                        -- solo si la hoja no lo trae
  kilometraje             bigint,                      -- solo si la hoja no lo trae
  estado_revision         text check (estado_revision in ('MECANICO', 'SINIESTRO', 'PREOPERACIONAL')),
  tipo                    text check (tipo in ('PREVENTIVO', 'CORRECTIVO', 'COLISION', 'OTRO')),
  sistemas                text[],
  diagnostico             text,
  solucion                text,                        -- el trabajo que se le hizo (también se pide en la salida)
  requiere_repuestos      boolean,
  descripcion_pedido      text,
  requiere_herramienta    boolean,
  descripcion_herramienta text,
  fecha_estimada_salida   date,
  -- 3. pedido de repuestos (compras)
  proveedor               text,
  nit_proveedor           text,
  orden_tm                text,
  precio                  bigint,
  gestion_repuestos       text,
  -- 4. y 5. entregas
  entrega_compras_en      timestamptz,
  personal_entrega        text,
  entrega_jefe_en         timestamptz,
  -- 6. salida
  salida_en               timestamptz,
  salida_obs              text,
  -- cierre sin registro (ingresos viejos que nunca tendrán su salida)
  cerrado                 boolean not null default false,
  cierre_motivo           text,
  registro                jsonb not null default '{}'::jsonb,   -- {paso: {por, nombre, en}} quién anotó cada paso
  historial               jsonb not null default '[]'::jsonb,   -- correcciones y quitados: cómo estaba antes
  creado_en               timestamptz not null default now(),
  actualizado_en          timestamptz not null default now()
);
comment on table public.bitacora_gestion is
  'Bitácora de taller: lo que se anota en el ERP sobre cada ingreso de la hoja (sql/270). Solo por bitacora_anotar.';
alter table public.bitacora_gestion enable row level security;
revoke all on public.bitacora_gestion from public, anon, authenticated;   -- nadie la lee directo: solo las funciones

-- ---------------------------------------------------------------------------
-- 2) Ayudas
-- ---------------------------------------------------------------------------
-- Quién puede anotar. Hoy: administración. Para abrirlo al taller (jefe de mantenimiento, compras) se cambia aquí.
create or replace function public._bit_puede_anotar()
returns boolean language sql stable security definer set search_path to 'public' as $function$
  select public.es_admin();
$function$;
revoke all on function public._bit_puede_anotar() from public, anon;
grant execute on function public._bit_puede_anotar() to authenticated;

-- ¿La hoja ya trae ese paso? (si lo trae, manda la hoja y no se anota en el ERP)
create or replace function public._bit_hoja_tiene(t public.bitacora_taller, p_paso text)
returns boolean language sql stable set search_path to 'public' as $function$
  select case p_paso
    when 'DIAGNOSTICO' then t.diagnostico is not null or t.solucion is not null or t.sistemas is not null
                            or coalesce(t.estado_revision, 'PENDIENTE DIAGNOSTICO') <> 'PENDIENTE DIAGNOSTICO'
    when 'COMPRAS' then t.proveedor is not null or t.orden_tm is not null or t.precio is not null or t.nit_proveedor is not null
    when 'ENTREGA_COMPRAS' then t.entrega_compras_fecha is not null
    when 'ENTREGA_JEFE' then t.entrega_jefe_fecha is not null
    when 'SALIDA' then t.fecha_salida is not null
    else false end;
$function$;
revoke all on function public._bit_hoja_tiene(public.bitacora_taller, text) from public, anon, authenticated;

-- '2026-12-22T08:30' (hora de Colombia, como la manda un <input type="datetime-local">) -> timestamptz
create or replace function public._bit_local(v text)
returns timestamptz language sql stable as $function$
  select case when btrim(coalesce(v, '')) ~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2})?$'
              then btrim(v)::timestamp at time zone 'America/Bogota' end;
$function$;
revoke all on function public._bit_local(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) Anotar un paso
-- ---------------------------------------------------------------------------
-- p_paso: DIAGNOSTICO | COMPRAS | ENTREGA_COMPRAS | ENTREGA_JEFE | SALIDA | CERRAR | REABRIR | QUITAR
-- Si el paso ya estaba anotado en el ERP, se corrige (lo de antes queda en historial). QUITAR borra un paso
-- anotado en el ERP si no hay pasos después.
create or replace function public.bitacora_anotar(p_key text, p_paso text, p_datos jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t public.bitacora_taller;
  g public.bitacora_gestion;
  d jsonb := coalesce(p_datos, '{}'::jsonb);
  v_paso text := upper(btrim(coalesce(p_paso, '')));
  v_q text;  v_k text;
  v_nom text; v_firma jsonb; v_antes jsonb;
  v_ing timestamptz; v_en timestamptz;
  v_txt text; v_km bigint; v_precio bigint; v_sis text[]; v_est date; v_rep boolean; v_her boolean;
  h_diag boolean; h_comp boolean; h_sal boolean;
  m_diag boolean; m_rep boolean; m_comp boolean; m_ecom timestamptz; m_ejef timestamptz; m_sal timestamptz;
  c_sis constant text[] := array['FRENOS', 'SUSPENSION', 'CARROCERIA', 'ELECTRICO', 'LUBRICACION', 'TRANSMISION',
                                 'MOTOR', 'AIRE', 'REFRIGERACION', 'INYECCION', 'DIRECCION', 'RODAMIENTO'];
begin
  if not (select public._bit_puede_anotar()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para anotar en la bitácora de taller.');
  end if;
  if jsonb_typeof(d) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Datos inválidos.');
  end if;
  select * into t from public.bitacora_taller where key = p_key and en_hoja;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'No se encontró ese ingreso en la bitácora.');
  end if;
  insert into public.bitacora_gestion (key) values (p_key) on conflict (key) do nothing;
  select * into g from public.bitacora_gestion where key = p_key for update;

  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  v_firma := jsonb_build_object('por', auth.uid(), 'nombre', v_nom, 'en', now());
  v_antes := to_jsonb(g) - 'historial';
  v_ing := (t.fecha + coalesce(t.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota';

  h_diag := public._bit_hoja_tiene(t, 'DIAGNOSTICO');
  h_comp := public._bit_hoja_tiene(t, 'COMPRAS');
  h_sal  := public._bit_hoja_tiene(t, 'SALIDA');
  m_diag := h_diag or g.registro ? 'diagnostico';
  m_rep  := coalesce(t.requiere_repuestos, g.requiere_repuestos);
  m_comp := h_comp or g.registro ? 'compras';
  m_ecom := coalesce((t.entrega_compras_fecha + coalesce(t.entrega_compras_hora, '00:00'::time)) at time zone 'America/Bogota', g.entrega_compras_en);
  m_ejef := coalesce((t.entrega_jefe_fecha + coalesce(t.entrega_jefe_hora, '00:00'::time)) at time zone 'America/Bogota', g.entrega_jefe_en);
  m_sal  := coalesce((t.fecha_salida + coalesce(t.hora_salida, '00:00'::time)) at time zone 'America/Bogota', g.salida_en);

  -- La fecha y hora de los pasos 4, 5 y 6
  if v_paso in ('ENTREGA_COMPRAS', 'ENTREGA_JEFE', 'SALIDA') then
    v_en := public._bit_local(d->>'en');
    if v_en is null then
      return jsonb_build_object('ok', false, 'error', 'Escriba la fecha y la hora.');
    end if;
    if v_en < v_ing - interval '1 minute' then
      return jsonb_build_object('ok', false, 'error', 'La fecha y hora no pueden ser antes de la llegada del bus al taller ('
        || to_char(v_ing at time zone 'America/Bogota', 'DD/MM/YYYY HH24:MI') || ').');
    end if;
    if v_en > now() + interval '10 minutes' then
      return jsonb_build_object('ok', false, 'error', 'La fecha y hora no pueden ser en el futuro.');
    end if;
  end if;

  if v_paso = 'DIAGNOSTICO' then
    if h_diag then
      return jsonb_build_object('ok', false, 'error', 'La hoja ya tiene la revisión de este ingreso: no se anota dos veces.');
    end if;
    if upper(coalesce(d->>'estado_revision', '')) not in ('MECANICO', 'SINIESTRO', 'PREOPERACIONAL') then
      return jsonb_build_object('ok', false, 'error', 'Elija por qué se revisa: mecánico, siniestro o preoperacional.');
    end if;
    if upper(coalesce(d->>'tipo', '')) not in ('PREVENTIVO', 'CORRECTIVO', 'COLISION', 'OTRO') then
      return jsonb_build_object('ok', false, 'error', 'Elija el tipo de mantenimiento.');
    end if;
    if jsonb_typeof(d->'sistemas') = 'array' then
      v_sis := array(select distinct upper(btrim(x)) from jsonb_array_elements_text(d->'sistemas') as x
                      where btrim(x) <> '' order by 1);
    end if;
    if coalesce(cardinality(v_sis), 0) = 0 then
      return jsonb_build_object('ok', false, 'error', 'Marque al menos un sistema del vehículo.');
    end if;
    if exists (select 1 from unnest(v_sis) as s where s <> all (c_sis)) then
      return jsonb_build_object('ok', false, 'error', 'Hay un sistema que no está en la lista.');
    end if;
    if length(btrim(coalesce(d->>'diagnostico', ''))) < 3 then
      return jsonb_build_object('ok', false, 'error', 'Escriba el diagnóstico: qué tiene el bus.');
    end if;
    if jsonb_typeof(d->'requiere_repuestos') is distinct from 'boolean' then
      return jsonb_build_object('ok', false, 'error', 'Diga si requiere repuestos.');
    end if;
    v_rep := (d->>'requiere_repuestos')::boolean;
    if v_rep and length(btrim(coalesce(d->>'descripcion_pedido', ''))) < 3 then
      return jsonb_build_object('ok', false, 'error', 'Escriba qué repuestos se piden.');
    end if;
    if not v_rep and (g.registro ?| array['compras', 'entrega_compras', 'entrega_jefe']) then
      return jsonb_build_object('ok', false, 'error', 'Ya hay compras o entregas de repuestos anotadas: quítelas antes de decir que no requiere repuestos.');
    end if;
    v_her := coalesce(case when jsonb_typeof(d->'requiere_herramienta') = 'boolean' then (d->>'requiere_herramienta')::boolean end, false);
    if v_her and length(btrim(coalesce(d->>'descripcion_herramienta', ''))) < 3 then
      return jsonb_build_object('ok', false, 'error', 'Escriba qué herramienta se requiere.');
    end if;
    v_txt := regexp_replace(coalesce(d->>'kilometraje', ''), '\D', '', 'g');
    if v_txt <> '' then
      if length(v_txt) > 9 or v_txt::bigint <= 0 or v_txt::bigint > 2000000 then
        return jsonb_build_object('ok', false, 'error', 'Revise el kilometraje.');
      end if;
      v_km := v_txt::bigint;
    end if;
    v_txt := btrim(coalesce(d->>'fecha_estimada_salida', ''));
    if v_txt <> '' then
      if v_txt !~ '^\d{4}-\d{2}-\d{2}$' then
        return jsonb_build_object('ok', false, 'error', 'Revise la fecha estimada de salida.');
      end if;
      v_est := v_txt::date;
      if v_est < t.fecha then
        return jsonb_build_object('ok', false, 'error', 'La salida estimada no puede ser antes de la llegada.');
      end if;
    end if;
    update public.bitacora_gestion set
      estado_revision = upper(d->>'estado_revision'),
      tipo = upper(d->>'tipo'),
      sistemas = v_sis,
      diagnostico = left(btrim(d->>'diagnostico'), 2000),
      solucion = coalesce(nullif(left(btrim(coalesce(d->>'solucion', '')), 2000), ''), case when g.registro ? 'salida' then solucion end),
      requiere_repuestos = v_rep,
      descripcion_pedido = case when v_rep then left(btrim(d->>'descripcion_pedido'), 2000) end,
      requiere_herramienta = v_her,
      descripcion_herramienta = case when v_her then left(btrim(d->>'descripcion_herramienta'), 500) end,
      kilometraje = case when t.kilometraje is null then v_km end,
      version_conductor = case when t.version_conductor is null then nullif(left(btrim(coalesce(d->>'version_conductor', '')), 2000), '') end,
      fecha_estimada_salida = v_est,
      registro = registro || jsonb_build_object('diagnostico', v_firma),
      historial = case when g.registro ? 'diagnostico'
                       then historial || jsonb_build_array(jsonb_build_object('accion', 'CORREGIR', 'paso', 'diagnostico', 'antes', v_antes, 'por', v_firma))
                       else historial end,
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'COMPRAS' then
    if not m_diag then
      return jsonb_build_object('ok', false, 'error', 'Primero anote la revisión y el diagnóstico.');
    end if;
    if m_rep is not true then
      return jsonb_build_object('ok', false, 'error', 'En el diagnóstico dice que no requiere repuestos.');
    end if;
    if h_comp then
      return jsonb_build_object('ok', false, 'error', 'La hoja ya tiene el pedido de repuestos de este ingreso.');
    end if;
    if length(btrim(coalesce(d->>'proveedor', ''))) < 2 then
      return jsonb_build_object('ok', false, 'error', 'Escriba el proveedor.');
    end if;
    v_txt := regexp_replace(coalesce(d->>'precio', ''), '\D', '', 'g');
    if v_txt = '' then
      return jsonb_build_object('ok', false, 'error', 'Escriba el precio (0 si no tuvo costo).');
    end if;
    if length(v_txt) > 10 or v_txt::bigint > 100000000 then
      return jsonb_build_object('ok', false, 'error', 'Revise el precio: es más de 100 millones.');
    end if;
    v_precio := v_txt::bigint;
    update public.bitacora_gestion set
      proveedor = left(upper(btrim(d->>'proveedor')), 150),
      nit_proveedor = nullif(left(regexp_replace(coalesce(d->>'nit_proveedor', ''), '[^0-9-]', '', 'g'), 20), ''),
      orden_tm = nullif(left(btrim(coalesce(d->>'orden_tm', '')), 40), ''),
      precio = v_precio,
      gestion_repuestos = nullif(left(btrim(coalesce(d->>'gestion_repuestos', '')), 1000), ''),
      registro = registro || jsonb_build_object('compras', v_firma),
      historial = case when g.registro ? 'compras'
                       then historial || jsonb_build_array(jsonb_build_object('accion', 'CORREGIR', 'paso', 'compras', 'antes', v_antes, 'por', v_firma))
                       else historial end,
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'ENTREGA_COMPRAS' then
    if not m_comp then
      return jsonb_build_object('ok', false, 'error', 'Primero anote el pedido de repuestos (paso 3).');
    end if;
    if public._bit_hoja_tiene(t, 'ENTREGA_COMPRAS') then
      return jsonb_build_object('ok', false, 'error', 'La hoja ya tiene la entrega de compras de este ingreso.');
    end if;
    if length(btrim(coalesce(d->>'personal_entrega', ''))) < 3 then
      return jsonb_build_object('ok', false, 'error', 'Escriba quién entregó los repuestos.');
    end if;
    if g.entrega_jefe_en is not null and v_en > g.entrega_jefe_en then
      return jsonb_build_object('ok', false, 'error', 'Queda después de que el jefe de mantenimiento los recibió: revise la hora.');
    end if;
    update public.bitacora_gestion set
      entrega_compras_en = v_en,
      personal_entrega = left(upper(btrim(d->>'personal_entrega')), 150),
      registro = registro || jsonb_build_object('entrega_compras', v_firma),
      historial = case when g.registro ? 'entrega_compras'
                       then historial || jsonb_build_array(jsonb_build_object('accion', 'CORREGIR', 'paso', 'entrega_compras', 'antes', v_antes, 'por', v_firma))
                       else historial end,
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'ENTREGA_JEFE' then
    if m_ecom is null then
      return jsonb_build_object('ok', false, 'error', 'Primero anote que compras entregó los repuestos (paso 4).');
    end if;
    if public._bit_hoja_tiene(t, 'ENTREGA_JEFE') then
      return jsonb_build_object('ok', false, 'error', 'La hoja ya tiene la entrega al jefe de mantenimiento.');
    end if;
    if v_en < m_ecom then
      return jsonb_build_object('ok', false, 'error', 'No puede ser antes de que compras los entregara ('
        || to_char(m_ecom at time zone 'America/Bogota', 'DD/MM/YYYY HH24:MI') || ').');
    end if;
    if g.salida_en is not null and v_en > g.salida_en then
      return jsonb_build_object('ok', false, 'error', 'Queda después de la salida del bus: revise la hora.');
    end if;
    update public.bitacora_gestion set
      entrega_jefe_en = v_en,
      registro = registro || jsonb_build_object('entrega_jefe', v_firma),
      historial = case when g.registro ? 'entrega_jefe'
                       then historial || jsonb_build_array(jsonb_build_object('accion', 'CORREGIR', 'paso', 'entrega_jefe', 'antes', v_antes, 'por', v_firma))
                       else historial end,
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'SALIDA' then
    if not m_diag then
      return jsonb_build_object('ok', false, 'error', 'Primero anote la revisión y el diagnóstico.');
    end if;
    if h_sal then
      return jsonb_build_object('ok', false, 'error', 'La hoja ya tiene la salida de este ingreso.');
    end if;
    if m_ejef is not null and v_en < m_ejef then
      return jsonb_build_object('ok', false, 'error', 'La salida no puede ser antes de que llegaran los repuestos ('
        || to_char(m_ejef at time zone 'America/Bogota', 'DD/MM/YYYY HH24:MI') || ').');
    end if;
    v_txt := nullif(left(btrim(coalesce(d->>'solucion', '')), 2000), '');
    if coalesce(t.solucion, g.solucion, v_txt) is null or (v_txt is not null and length(v_txt) < 3) then
      return jsonb_build_object('ok', false, 'error', 'Escriba el trabajo que se le hizo al bus.');
    end if;
    update public.bitacora_gestion set
      salida_en = v_en,
      salida_obs = nullif(left(btrim(coalesce(d->>'salida_obs', '')), 1000), ''),
      solucion = case when t.solucion is null then coalesce(v_txt, solucion) else solucion end,
      cerrado = false, cierre_motivo = null,
      registro = (registro - 'cierre') || jsonb_build_object('salida', v_firma),
      historial = case when g.registro ?| array['salida', 'cierre']
                       then historial || jsonb_build_array(jsonb_build_object('accion', 'CORREGIR', 'paso', 'salida', 'antes', v_antes, 'por', v_firma))
                       else historial end,
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'CERRAR' then
    if m_sal is not null then
      return jsonb_build_object('ok', false, 'error', 'Este ingreso ya tiene su salida.');
    end if;
    if length(btrim(coalesce(d->>'motivo', ''))) < 5 then
      return jsonb_build_object('ok', false, 'error', 'Escriba por qué se cierra sin salida.');
    end if;
    update public.bitacora_gestion set
      cerrado = true, cierre_motivo = left(btrim(d->>'motivo'), 500),
      registro = registro || jsonb_build_object('cierre', v_firma),
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'REABRIR' then
    if not g.cerrado then
      return jsonb_build_object('ok', false, 'error', 'Este ingreso no está cerrado.');
    end if;
    update public.bitacora_gestion set
      cerrado = false, cierre_motivo = null, registro = registro - 'cierre',
      historial = historial || jsonb_build_array(jsonb_build_object('accion', 'REABRIR', 'paso', 'cierre', 'antes', v_antes, 'por', v_firma)),
      actualizado_en = now()
    where key = p_key;

  elsif v_paso = 'QUITAR' then
    v_q := upper(btrim(coalesce(d->>'paso', '')));
    v_k := lower(v_q);
    if v_q not in ('DIAGNOSTICO', 'COMPRAS', 'ENTREGA_COMPRAS', 'ENTREGA_JEFE', 'SALIDA') or not (g.registro ? v_k) then
      return jsonb_build_object('ok', false, 'error', 'Ese paso no está anotado en el ERP.');
    end if;
    if (v_q = 'DIAGNOSTICO' and g.registro ?| array['compras', 'entrega_compras', 'entrega_jefe', 'salida'])
       or (v_q = 'COMPRAS' and g.registro ?| array['entrega_compras', 'entrega_jefe'])
       or (v_q = 'ENTREGA_COMPRAS' and g.registro ? 'entrega_jefe') then
      return jsonb_build_object('ok', false, 'error', 'Primero quite los pasos que siguen.');
    end if;
    update public.bitacora_gestion set
      estado_revision = case when v_q = 'DIAGNOSTICO' then null else estado_revision end,
      tipo = case when v_q = 'DIAGNOSTICO' then null else tipo end,
      sistemas = case when v_q = 'DIAGNOSTICO' then null else sistemas end,
      diagnostico = case when v_q = 'DIAGNOSTICO' then null else diagnostico end,
      solucion = case when v_q = 'DIAGNOSTICO' then null else solucion end,
      requiere_repuestos = case when v_q = 'DIAGNOSTICO' then null else requiere_repuestos end,
      descripcion_pedido = case when v_q = 'DIAGNOSTICO' then null else descripcion_pedido end,
      requiere_herramienta = case when v_q = 'DIAGNOSTICO' then null else requiere_herramienta end,
      descripcion_herramienta = case when v_q = 'DIAGNOSTICO' then null else descripcion_herramienta end,
      kilometraje = case when v_q = 'DIAGNOSTICO' then null else kilometraje end,
      version_conductor = case when v_q = 'DIAGNOSTICO' then null else version_conductor end,
      fecha_estimada_salida = case when v_q = 'DIAGNOSTICO' then null else fecha_estimada_salida end,
      proveedor = case when v_q = 'COMPRAS' then null else proveedor end,
      nit_proveedor = case when v_q = 'COMPRAS' then null else nit_proveedor end,
      orden_tm = case when v_q = 'COMPRAS' then null else orden_tm end,
      precio = case when v_q = 'COMPRAS' then null else precio end,
      gestion_repuestos = case when v_q = 'COMPRAS' then null else gestion_repuestos end,
      entrega_compras_en = case when v_q = 'ENTREGA_COMPRAS' then null else entrega_compras_en end,
      personal_entrega = case when v_q = 'ENTREGA_COMPRAS' then null else personal_entrega end,
      entrega_jefe_en = case when v_q = 'ENTREGA_JEFE' then null else entrega_jefe_en end,
      salida_en = case when v_q = 'SALIDA' then null else salida_en end,
      salida_obs = case when v_q = 'SALIDA' then null else salida_obs end,
      registro = registro - v_k,
      historial = historial || jsonb_build_array(jsonb_build_object('accion', 'QUITAR', 'paso', v_k, 'antes', v_antes, 'por', v_firma)),
      actualizado_en = now()
    where key = p_key;

  else
    return jsonb_build_object('ok', false, 'error', 'Paso desconocido.');
  end if;

  return jsonb_build_object('ok', true, 'paso', v_paso, 'key', p_key);
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $function$;
revoke all on function public.bitacora_anotar(text, text, jsonb) from public, anon;
grant execute on function public.bitacora_anotar(text, text, jsonb) to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Cerrar en bloque los ingresos viejos sin salida (solo administración)
-- ---------------------------------------------------------------------------
-- p_probar = true solo cuenta (para mostrar cuántos antes de confirmar).
create or replace function public.bitacora_cerrar_viejos(p_hasta date, p_motivo text default null, p_probar boolean default true)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_nom text; v_n int; v_desde date; v_hasta date;
begin
  if not (select public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;
  if p_hasta is null or p_hasta > v_hoy then
    return jsonb_build_object('ok', false, 'error', 'Revise la fecha.');
  end if;
  select count(*), min(t.fecha), max(t.fecha) into v_n, v_desde, v_hasta
    from public.bitacora_taller t left join public.bitacora_gestion g on g.key = t.key
   where t.en_hoja and t.fecha <= p_hasta and t.fecha_salida is null
     and g.salida_en is null and not coalesce(g.cerrado, false);
  if p_probar then
    return jsonb_build_object('ok', true, 'probar', true, 'n', v_n, 'desde', v_desde, 'hasta', v_hasta);
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then
    return jsonb_build_object('ok', false, 'error', 'Escriba por qué se cierran.');
  end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  insert into public.bitacora_gestion as g (key, cerrado, cierre_motivo, registro)
  select t.key, true, left(btrim(p_motivo), 500),
         jsonb_build_object('cierre', jsonb_build_object('por', auth.uid(), 'nombre', v_nom, 'en', now(), 'en_bloque', true))
    from public.bitacora_taller t left join public.bitacora_gestion x on x.key = t.key
   where t.en_hoja and t.fecha <= p_hasta and t.fecha_salida is null
     and x.salida_en is null and not coalesce(x.cerrado, false)
  on conflict (key) do update
     set cerrado = true, cierre_motivo = excluded.cierre_motivo,
         registro = g.registro || excluded.registro, actualizado_en = now()
   where not g.cerrado and g.salida_en is null;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'cerrados', v_n);
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $function$;
revoke all on function public.bitacora_cerrar_viejos(date, text, boolean) from public, anon;
grant execute on function public.bitacora_cerrar_viejos(date, text, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 5) El tablero: la hoja + lo anotado en el ERP (misma firma que sql/269)
-- ---------------------------------------------------------------------------
create or replace function public.bitacora_tablero(
  p_desde date, p_hasta date, p_movil text default null, p_etapa text default null, p_tipo text default null,
  p_cf boolean default true)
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
  if p_cf then
    select (min(fecha_taller) at time zone 'America/Bogota')::date into v_cf_desde from public.taller_ordenes;
  end if;

  with m as (   -- sql/270: cada ingreso de la hoja con lo anotado en el ERP (lo que la hoja tenga manda)
    select t.key, t.fecha, t.hora_ingreso, t.registrado_en, t.placa, t.movil, t.conductor, t.cedula,
           coalesce(t.kilometraje, g.kilometraje) as kilometraje,
           coalesce(t.version_conductor, g.version_conductor) as version_conductor,
           t.estado_proceso,
           case when t.etapa = 'PENDIENTE' and g.registro ? 'compras' then 'GESTIONADO'
                when t.etapa = 'PENDIENTE' and g.registro ? 'diagnostico' then 'REVISADO'
                else t.etapa end as etapa,
           case when coalesce(t.estado_revision, 'PENDIENTE DIAGNOSTICO') = 'PENDIENTE DIAGNOSTICO' and g.estado_revision is not null
                then g.estado_revision else t.estado_revision end as estado_revision,
           coalesce(t.diagnostico, g.diagnostico) as diagnostico,
           coalesce(t.tipo, g.tipo) as tipo,
           coalesce(t.sistemas, g.sistemas) as sistemas,
           coalesce(t.solucion, g.solucion) as solucion,
           coalesce(t.requiere_repuestos, g.requiere_repuestos) as requiere_repuestos,
           coalesce(t.descripcion_pedido, g.descripcion_pedido) as descripcion_pedido,
           coalesce(t.gestion_repuestos, g.gestion_repuestos) as gestion_repuestos,
           coalesce(t.nit_proveedor, g.nit_proveedor) as nit_proveedor,
           coalesce(t.proveedor, g.proveedor) as proveedor,
           coalesce(t.orden_tm, g.orden_tm) as orden_tm,
           coalesce(t.precio, g.precio) as precio,
           t.costo_siniestro,
           coalesce(t.entrega_compras_fecha, (g.entrega_compras_en at time zone 'America/Bogota')::date) as entrega_compras_fecha,
           case when t.entrega_compras_fecha is not null then t.entrega_compras_hora
                else (g.entrega_compras_en at time zone 'America/Bogota')::time end as entrega_compras_hora,
           coalesce(t.entrega_jefe_fecha, (g.entrega_jefe_en at time zone 'America/Bogota')::date) as entrega_jefe_fecha,
           case when t.entrega_jefe_fecha is not null then t.entrega_jefe_hora
                else (g.entrega_jefe_en at time zone 'America/Bogota')::time end as entrega_jefe_hora,
           coalesce(t.personal_entrega, g.personal_entrega) as personal_entrega,
           coalesce(t.requiere_herramienta, g.requiere_herramienta) as requiere_herramienta,
           coalesce(t.descripcion_herramienta, g.descripcion_herramienta) as descripcion_herramienta,
           coalesce(t.fecha_estimada_salida, g.fecha_estimada_salida) as fecha_estimada_salida,
           t.fecha_salida, t.hora_salida, t.adjuntos,
           g.salida_en as erp_salida_en, g.salida_obs,
           coalesce(g.cerrado, false) as cerrado, g.cierre_motivo,
           coalesce(g.registro, '{}'::jsonb) as erp
      from public.bitacora_taller t
      left join public.bitacora_gestion g on g.key = t.key
     where t.en_hoja and t.fecha between p_desde and p_hasta
       and (v_mov is null or t.movil = v_mov or t.placa = v_mov)
  ),
  b as (
    select * from m where p_tipo is null or coalesce(m.tipo, 'SIN_DATO') = p_tipo
  ),
  cf as (   -- la orden de CloudFleet del mismo bus, un día antes o después de la llegada (solo con p_cf = true)
    select distinct on (b.key) b.key, o.numero, o.estado, o.tipo, o.motivo, o.falla,
           o.fecha_taller, o.salio_en, o.cierre_tecnico_en, o.costo_total
      from b join public.taller_ordenes o
        on o.movil = b.movil
       and (o.fecha_taller at time zone 'America/Bogota')::date between b.fecha - 1 and b.fecha + 1
     where p_cf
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
                else coalesce(b.erp_salida_en, cf.salio_en, cf.cierre_tecnico_en) end as salida_en,
           case when b.fecha_salida is not null then 'HOJA'
                when b.erp_salida_en is not null then 'ERP'
                when coalesce(cf.salio_en, cf.cierre_tecnico_en) is not null then 'CLOUDFLEET' end as salida_fuente,
           (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota' as ingreso_en,
           (b.diagnostico is not null or b.solucion is not null or b.sistemas is not null
             or coalesce(b.estado_revision, 'PENDIENTE DIAGNOSTICO') <> 'PENDIENTE DIAGNOSTICO') as con_diag,
           (b.proveedor is not null or b.orden_tm is not null or b.precio is not null or b.nit_proveedor is not null) as con_compras
      from b left join cf on cf.key = b.key
  ),
  x as (
    select x0.*,
           case when x0.salida_en is null then null
                else greatest(0, round(extract(epoch from (x0.salida_en - x0.ingreso_en)) / 3600.0, 1)) end as horas,
           (x0.salida_en is null and not x0.cerrado) as en_taller,
           case when x0.salida_en is not null or x0.cerrado then null
                when not x0.con_diag then 'DIAGNOSTICO'
                when x0.requiere_repuestos and not x0.con_compras then 'COMPRAS'
                when x0.requiere_repuestos and x0.entrega_compras_fecha is null then 'ENTREGA_COMPRAS'
                when x0.requiere_repuestos and x0.entrega_jefe_fecha is null then 'ENTREGA_JEFE'
                else 'SALIDA' end as sigue,
           array_remove(array[
             case when x0.fecha_salida < x0.fecha then 'SALIDA_ANTES' end,
             case when x0.precio > 20000000 then 'PRECIO_RARO' end,
             case when x0.kilometraje > 2000000 then 'KM_RARO' end,
             case when not exists (select 1 from par where par.pl = x0.placa and par.ni = x0.movil) then 'NO_CUADRA_PARQUE' end,
             case when exists (select 1 from rep where rep.placa = x0.placa and rep.fecha = x0.fecha
                                  and rep.hora_ingreso is not distinct from x0.hora_ingreso) then 'REPETIDO' end,
             case when x0.etapa = 'GESTIONADO' and x0.requiere_repuestos and x0.orden_tm is null then 'SIN_ORDEN' end,
             case when x0.salida_en is null and not x0.cerrado and x0.fecha < v_hoy - 7 then 'SIN_SALIDA' end,
             case when p_cf and x0.etapa = 'PENDIENTE' and x0.cf_numero is null and x0.fecha >= v_cf_desde then 'SIN_CLOUDFLEET' end
           ], null) as alertas
      from x0
  ),
  f as (select * from x where p_etapa is null
          or (case when p_etapa = 'EN_TALLER' then en_taller
                   when p_etapa = 'CERRADO' then cerrado
                   else etapa = p_etapa end))
  select jsonb_build_object('ok', true,
    'hoy', v_hoy, 'cf_desde', case when p_cf then v_cf_desde end, 'con_cloudfleet', p_cf,
    'puede_anotar', (select public._bit_puede_anotar()),
    'sync', (select jsonb_build_object('pedido_en', pedido_en, 'procesado_en', procesado_en, 'resultado', resultado,
                                       'hace_min', round(extract(epoch from (now() - procesado_en)) / 60))
               from public.bitacora_taller_fuente where id = 1),
    'resumen', (select jsonb_build_object(
        'ingresos', count(*), 'buses', count(distinct movil),
        'en_taller', count(*) filter (where en_taller),
        'con_salida', count(*) filter (where salida_en is not null),
        'cerrados', count(*) filter (where cerrado),
        'anotados_erp', count(*) filter (where (erp - 'cierre') <> '{}'::jsonb),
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
        'salida', count(*) filter (where salida_en is not null)) from f),
    'por_anotar', (select coalesce(jsonb_object_agg(sigue, n), '{}'::jsonb)
                     from (select sigue, count(*) as n from f where sigue is not null group by 1) z),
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
    'catalogo', jsonb_build_object('proveedores', (
        select coalesce(jsonb_agg(jsonb_build_object('p', p, 'nit', nit) order by p), '[]'::jsonb)
          from (select max(proveedor) as p, max(nit_proveedor) as nit
                  from (select proveedor, nit_proveedor from public.bitacora_taller where proveedor is not null and en_hoja
                        union all
                        select proveedor, nit_proveedor from public.bitacora_gestion where proveedor is not null) z
                 group by upper(btrim(proveedor))) y)),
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
        'herramienta_req', requiere_herramienta, 'herramienta', descripcion_herramienta, 'estimada', fecha_estimada_salida,
        'fecha_salida', fecha_salida, 'hora_salida', hora_salida, 'salida_en', salida_en,
        'salida_fuente', salida_fuente, 'salida_obs', salida_obs, 'horas', horas, 'en_taller', en_taller, 'adjuntos', adjuntos,
        'cerrado', cerrado, 'cierre_motivo', cierre_motivo, 'erp', erp, 'sigue', sigue,
        'cf_numero', cf_numero, 'cf_estado', cf_estado, 'cf_tipo', cf_tipo, 'cf_motivo', cf_motivo,
        'alertas', alertas) order by fecha desc, hora_ingreso desc nulls last, key), '[]'::jsonb)
        from (select * from f order by fecha desc, hora_ingreso desc nulls last, key limit v_lim) z)
  ) into v_out;
  return v_out;
end $function$;

revoke all on function public.bitacora_tablero(date, date, text, text, text, boolean) from public, anon;
grant execute on function public.bitacora_tablero(date, date, text, text, text, boolean) to authenticated;

notify pgrst, 'reload schema';
