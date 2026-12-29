-- =====================================================================================================
-- sql/293 · 👕 DOTACIÓN: la firma va aparte, no se entrega a inactivos y cada QR dice cuántas hay
-- =====================================================================================================
-- Pedido (29/12/2026), probando con una persona INACTIVA:
--  · «No debería permitirle gestionar a personas que están inactivas. Por ahora mi cédula… vamos a ponerla de
--    pruebas.»
--  · «No debemos de poner firma en cada una de las prendas porque hay un módulo de firma para que la aplicación
--    verifique que se le entregó a la persona de acuerdo a lo que vamos sacando del inventario.» Escogió «Firma
--    aparte»: la entrega solo saca las prendas del inventario y quedan PENDIENTES DE FIRMA; en ✍️ Por firmar la
--    persona ve lo que salió a su nombre y firma una vez (como FIRMAS SUPLEMENTARIAS en AppSheet).
--  · «Que al seleccionar o verificar con el código QR diga exactamente cuántas prendas hay.»
--
--  1) dot_cedulas_prueba: cédulas a las que se les deja entregar aunque figuren INACTIVAS (para probar). La tabla
--     queda vacía aquí: la cédula de pruebas se carga aparte (no va en el repositorio). Nadie la lee desde la app.
--  2) dot_movimientos.estado_firma: en las salidas del ERP, PENDIENTE → FIRMADA (con su acta) o ANULADA (no se
--     entregó: vuelve al inventario con un reintegro enlazado en anula_id). Las filas del Excel quedan en null.
--  3) dot_persona: dice si puede recibir (ACTIVO, o cédula de pruebas) y lo que tiene pendiente de firma.
--  4) dot_entregar: ya NO pide firma; no deja entregar a quien no está ACTIVO (salvo la cédula de pruebas); las
--     salidas quedan PENDIENTES DE FIRMA y sin acta.
--  5) dot_existencia_ref: la existencia EXACTA de una referencia en este momento (para el QR leído o escogido).
--  6) dot_pendientes_firma: quién tiene prendas sin firmar y cuáles.
--  7) dot_firmar: la persona firma UNA vez todo lo que salió a su nombre; la base compara que lo firmado sea
--     exactamente lo que está pendiente (si salió algo más mientras firmaba, no deja) y crea el acta.
--  8) dot_anular_salida: una prenda que salió pero no se entregó vuelve al inventario (reintegro con motivo).
--  9) dot_kardex y dot_movimientos_lista: muestran el estado de la firma (el Excel dice PENDIENTE DE FIRMA, ANULADA
--     o FIRMADA EN EL ERP · acta #n en la columna FIRMA).
-- Lo usan administración, Gestión Humana y GH y Comunicaciones (es_talento_humano), como sql/291 y sql/292.
-- =====================================================================================================
set local lock_timeout = '8s';

-- ---------- 1) Cédulas de prueba ----------
create table if not exists public.dot_cedulas_prueba (
  cedula     text primary key check (cedula ~ '^[0-9]{5,12}$'),
  nota       text,
  creado_en  timestamptz not null default now(),
  creado_por text
);
comment on table public.dot_cedulas_prueba is 'Dotación: cédulas a las que se les deja entregar aunque figuren inactivas (pruebas). sql/293';
alter table public.dot_cedulas_prueba enable row level security;
revoke all on public.dot_cedulas_prueba from public, anon, authenticated;

-- ---------- 2) Estado de la firma de cada salida del ERP ----------
alter table public.dot_movimientos add column if not exists estado_firma text;
alter table public.dot_movimientos add column if not exists anula_id bigint references public.dot_movimientos (id);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dot_movimientos_estado_firma_chk') then
    alter table public.dot_movimientos add constraint dot_movimientos_estado_firma_chk
      check (estado_firma is null or estado_firma in ('PENDIENTE', 'FIRMADA', 'ANULADA'));
  end if;
end $$;
create index if not exists dot_movimientos_pend on public.dot_movimientos (cedula) where estado_firma = 'PENDIENTE';
comment on column public.dot_movimientos.estado_firma is 'Salidas del ERP: PENDIENTE (salió del inventario, falta la firma), FIRMADA (con acta) o ANULADA (no se entregó). sql/293';

-- ¿Se le puede entregar? ACTIVO en el personal, o cédula de pruebas
create or replace function public.dot_puede_recibir(p_cedula text, p_estado text)
returns boolean
language sql stable security definer set search_path = public as $fn$
  select upper(trim(coalesce(p_estado, ''))) = 'ACTIVO'
      or exists (select 1 from public.dot_cedulas_prueba c where c.cedula = p_cedula)
$fn$;
revoke all on function public.dot_puede_recibir(text, text) from public, anon, authenticated;

-- Lo pendiente de firma de una cédula (para dot_persona, dot_pendientes_firma y dot_firmar)
create or replace function public.dot_pend_lineas(p_cedula text)
returns jsonb
language sql stable set search_path = public as $fn$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'consecutivo', consecutivo, 'prenda', prenda, 'talla', talla, 'referencia', referencia,
           'cantidad', -cantidad, 'fecha', fecha_entrega, 'entrega_venta', entrega_venta, 'periodo', periodo,
           'periodo_anio', periodo_anio, 'novedades', novedades, 'encargado', encargado, 'creado_en', creado_en)
         order by id), '[]'::jsonb)
    from public.dot_movimientos
   where estado_firma = 'PENDIENTE' and cedula = p_cedula
$fn$;
revoke all on function public.dot_pend_lineas(text) from public, anon, authenticated;

-- ---------- 3) La persona que recibe ----------
create or replace function public.dot_persona(p_cedula text, p_periodo text default null, p_anio text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'); p record; v_per jsonb; v_hist jsonb;
  v_prueba boolean; v_puede boolean;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  if v_ced = '' then return jsonb_build_object('ok', false, 'error', 'Escribe la cédula.'); end if;
  select cedula, nombre, tipo, cargo, area, estado, centro_costos, nombre_propietario, placa, sexo, fecha_ingreso, fecha_retiro
    into p from public.perfilsociodemografico where cedula = v_ced limit 1;
  if p.cedula is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el personal (Perfil sociodemográfico).');
  end if;
  v_prueba := exists (select 1 from public.dot_cedulas_prueba c where c.cedula = v_ced);
  v_puede := public.dot_puede_recibir(v_ced, p.estado);
  select jsonb_agg(jsonb_build_object('consecutivo', consecutivo, 'prenda', prenda, 'talla', talla, 'cantidad', -cantidad,
           'fecha', fecha_entrega, 'entrega_venta', entrega_venta, 'estado_firma', estado_firma) order by id)
    into v_per from public.dot_movimientos
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced and movimiento = 'SALIDA MERCANCIA'
     and coalesce(estado_firma, '') <> 'ANULADA'
     and periodo = p_periodo and periodo_anio = p_anio;
  select jsonb_agg(x order by x.id desc) into v_hist from (
    select id, consecutivo, prenda, talla, -cantidad cantidad, fecha_entrega fecha, entrega_venta, periodo, periodo_anio, estado_firma
      from public.dot_movimientos
     where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced and movimiento = 'SALIDA MERCANCIA'
     order by id desc limit 30) x;
  return jsonb_build_object('ok', true, 'persona', to_jsonb(p), 'en_periodo', coalesce(v_per, '[]'::jsonb),
                            'historial', coalesce(v_hist, '[]'::jsonb),
                            'puede_recibir', v_puede, 'prueba', v_prueba and upper(trim(coalesce(p.estado, ''))) <> 'ACTIVO',
                            'pendientes', public.dot_pend_lineas(v_ced));
end $fn$;

-- ---------- 4) SALIDA: entrega, venta u obsequio. Sale del inventario y queda PENDIENTE DE FIRMA ----------
-- p: { cedula, tipo: 'ENTREGA' | 'VENTA' | 'OBSEQUIO', periodo, anio, novedades, lineas: [{referencia, cantidad}] }
create or replace function public.dot_entregar(p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $fn$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_hoy date := public.dot_hoy();
  v_ced text := regexp_replace(coalesce(p ->> 'cedula', ''), '\D', '', 'g');
  v_tipo text := upper(coalesce(nullif(p ->> 'tipo', ''), 'ENTREGA'));
  v_per text := p ->> 'periodo';
  v_anio text := coalesce(nullif(p ->> 'anio', ''), extract(year from public.dot_hoy())::int::text);
  v_nov text := nullif(trim(coalesce(p ->> 'novedades', '')), '');
  per record; l record; r record; v_hay int; v_rad int; v_total int := 0; v_ids jsonb := '[]'::jsonb;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  if v_ced = '' then return jsonb_build_object('ok', false, 'error', 'Escribe la cédula de quien recibe.'); end if;
  select cedula, nombre, tipo, cargo, estado, centro_costos, nombre_propietario into per
    from public.perfilsociodemografico where cedula = v_ced limit 1;
  if per.cedula is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el personal (Perfil sociodemográfico).');
  end if;
  if not public.dot_puede_recibir(v_ced, per.estado) then
    return jsonb_build_object('ok', false, 'error', coalesce(per.nombre, 'Esa persona') || ' figura '
      || coalesce(nullif(upper(trim(per.estado)), ''), 'SIN ESTADO') || ' en el personal: no se le entrega dotación.');
  end if;
  if v_tipo not in ('ENTREGA', 'VENTA', 'OBSEQUIO') then
    return jsonb_build_object('ok', false, 'error', 'Elige si es entrega, venta u obsequio.');
  end if;
  if v_per is null or v_per not in ('PERIODO 1 ABRIL', 'PERIODO 2 AGOSTO', 'PERIODO 3 DICIEMBRE') then
    return jsonb_build_object('ok', false, 'error', 'Elige el periodo de la dotación.');
  end if;
  if v_anio !~ '^20[0-9]{2}$' then return jsonb_build_object('ok', false, 'error', 'Revisa el año del periodo.'); end if;
  if v_tipo = 'VENTA' and v_nov is null then
    return jsonb_build_object('ok', false, 'error', 'En una venta escribe cómo se paga (por ejemplo, descuento de nómina).');
  end if;
  if jsonb_typeof(p -> 'lineas') is distinct from 'array' or jsonb_array_length(p -> 'lineas') = 0 then
    return jsonb_build_object('ok', false, 'error', 'Agrega al menos una prenda.');
  end if;
  if jsonb_array_length(p -> 'lineas') > 60 then
    return jsonb_build_object('ok', false, 'error', 'Máximo 60 prendas por entrega.');
  end if;

  perform pg_advisory_xact_lock(hashtext('dot_kardex'));
  if exists (select 1 from jsonb_array_elements(p -> 'lineas') e
              where coalesce(e.value ->> 'cantidad', '') !~ '^[0-9]{1,4}$' or nullif(e.value ->> 'referencia', '') is null) then
    return jsonb_build_object('ok', false, 'error', 'Revisa las prendas: a cada una le falta la referencia o la cantidad.');
  end if;
  -- Que alcance (la misma referencia puede venir en dos líneas), con la existencia de este momento
  for l in select e.value ->> 'referencia' referencia, sum((e.value ->> 'cantidad')::int)::int cantidad
             from jsonb_array_elements(p -> 'lineas') e group by 1 loop
    if l.cantidad is null or l.cantidad <= 0 or l.cantidad > 500 then
      return jsonb_build_object('ok', false, 'error', 'Revisa las cantidades: deben ser números enteros mayores que cero.');
    end if;
    select * into r from public.dot_ref(l.referencia);
    if r.referencia is null then
      return jsonb_build_object('ok', false, 'error', 'No existe la referencia «' || coalesce(l.referencia, '') || '».');
    end if;
    select coalesce(sum(cantidad), 0)::int into v_hay from public.dot_movimientos where referencia = l.referencia;
    if v_hay < l.cantidad then
      return jsonb_build_object('ok', false, 'error', 'No alcanza: ' || coalesce(r.prenda, '') || ' talla ' || coalesce(r.talla, '')
        || ' — hay ' || v_hay || ' y se piden ' || l.cantidad || '.');
    end if;
  end loop;

  v_rad := public.dot_radicado_max();
  for l in select e.value ->> 'referencia' referencia, (e.value ->> 'cantidad')::int cantidad
             from jsonb_array_elements(p -> 'lineas') with ordinality e(value, n) order by e.n loop
    select * into r from public.dot_ref(l.referencia);
    v_rad := v_rad + 1;
    insert into public.dot_movimientos (consecutivo, prenda, talla, referencia, referencia_id, factura, fecha_factura, movimiento,
           cantidad, valor_unitario, valor_iva, precio_total, proveedor, grupo_beneficiario, novedades, personal_entrega, persona,
           cedula, centro_costos, propietario, entrega_venta, periodo, fecha_entrega, encargado, prenda_entrega, periodo_anio,
           estado_firma, origen, creado_por)
    values ('RADICADO # ' || v_rad, r.prenda, r.talla, r.referencia, r.id, r.factura, r.fecha_factura, 'SALIDA MERCANCIA',
           -l.cantidad, r.valor_unitario, r.valor_iva, r.total_valor, r.proveedor, coalesce(r.grupo_beneficiario, 'APL'), v_nov,
           per.tipo, per.nombre, per.cedula, per.centro_costos, per.nombre_propietario, v_tipo, v_per, v_hoy, v_correo, r.prenda,
           v_anio, 'PENDIENTE', 'ERP', v_correo);
    v_ids := v_ids || to_jsonb('RADICADO # ' || v_rad);
    v_total := v_total + l.cantidad;
  end loop;

  return jsonb_build_object('ok', true, 'nombre', per.nombre, 'cedula', per.cedula, 'radicados', v_ids, 'unidades', v_total,
    'pendientes', (select coalesce(-sum(cantidad), 0)::int from public.dot_movimientos where estado_firma = 'PENDIENTE' and cedula = per.cedula));
end $fn$;

-- ---------- 5) Cuántas hay EXACTAMENTE de una referencia (el texto del QR tal cual) ----------
create or replace function public.dot_existencia_ref(p_referencia text)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare r record; v jsonb;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  select * into r from public.dot_ref(p_referencia);
  if r.referencia is null then return jsonb_build_object('ok', false, 'error', 'Ese QR no es de ninguna referencia.'); end if;
  select jsonb_build_object(
           'existencia', coalesce(sum(cantidad), 0)::int,
           'entradas', coalesce(sum(cantidad) filter (where cantidad > 0), 0)::int,
           'salidas', coalesce(-sum(cantidad) filter (where cantidad < 0), 0)::int,
           'por_firmar', coalesce(-sum(cantidad) filter (where estado_firma = 'PENDIENTE'), 0)::int,
           'ultimo', max(coalesce(fecha_entrega, fecha_factura)))
    into v from public.dot_movimientos where referencia = p_referencia;
  return jsonb_build_object('ok', true, 'ref', to_jsonb(r), 'en', now()) || v;
end $fn$;

-- ---------- 6) Quién tiene prendas sin firmar ----------
create or replace function public.dot_pendientes_firma(p_cedula text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v jsonb; v_ced text := nullif(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'), '');
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  -- (el cargo y el estado se leen aparte: una cédula repetida en el personal no debe doblar las cantidades)
  select coalesce(jsonb_agg(x order by x.desde, x.cedula), '[]'::jsonb) into v from (
    select g.*, ps.cargo, ps.estado, public.dot_pend_lineas(g.cedula) detalle
      from (select m.cedula, max(m.persona) nombre, max(m.personal_entrega) tipo,
                   (-sum(m.cantidad))::int prendas, count(*)::int lineas, min(m.creado_en) desde, max(m.creado_en) hasta
              from public.dot_movimientos m
             where m.estado_firma = 'PENDIENTE' and (v_ced is null or m.cedula = v_ced)
             group by m.cedula) g
      left join lateral (select p.cargo, p.estado from public.perfilsociodemografico p where p.cedula = g.cedula limit 1) ps on true) x;
  return jsonb_build_object('ok', true, 'personas', v,
    'total_personas', jsonb_array_length(v),
    'total_prendas', (select coalesce(sum((e ->> 'prendas')::int), 0) from jsonb_array_elements(v) e));
end $fn$;

-- ---------- 7) Firmar el acta: una firma por todo lo que salió a su nombre ----------
-- p: { cedula, firma (PNG data URI), ids: [id de cada salida que la persona vio en la lista] }
create or replace function public.dot_firmar(p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $fn$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_ced text := regexp_replace(coalesce(p ->> 'cedula', ''), '\D', '', 'g');
  v_firma text := nullif(p ->> 'firma', '');
  v_ids bigint[]; v_pend bigint[]; per record; v_acta bigint; v_total int; v_desc text; v_per text; v_anio text; v_tipo text;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  if v_ced = '' then return jsonb_build_object('ok', false, 'error', 'Falta la cédula de quien firma.'); end if;
  if v_firma is null or v_firma !~ '^data:image/png;base64,' then
    return jsonb_build_object('ok', false, 'error', 'Falta la firma de quien recibe.');
  end if;
  if length(v_firma) > 600000 then return jsonb_build_object('ok', false, 'error', 'La firma es demasiado grande.'); end if;
  if jsonb_typeof(p -> 'ids') is distinct from 'array' or jsonb_array_length(p -> 'ids') = 0 then
    return jsonb_build_object('ok', false, 'error', 'No hay prendas para firmar.');
  end if;
  begin
    select array_agg(distinct (e)::bigint order by (e)::bigint) into v_ids from jsonb_array_elements_text(p -> 'ids') e;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'La lista de prendas no es válida.');
  end;

  perform pg_advisory_xact_lock(hashtext('dot_kardex'));
  select coalesce(array_agg(id order by id), '{}') into v_pend
    from public.dot_movimientos where estado_firma = 'PENDIENTE' and cedula = v_ced;
  if cardinality(v_pend) = 0 then
    return jsonb_build_object('ok', false, 'error', 'Esta persona no tiene prendas pendientes de firma.');
  end if;
  -- Lo firmado tiene que ser EXACTAMENTE lo que salió a su nombre y está pendiente
  if exists (select unnest(v_ids) except select unnest(v_pend)) then
    return jsonb_build_object('ok', false, 'error', 'Alguna prenda de la lista ya se firmó o se quitó: vuelve a abrir la lista.');
  end if;
  if exists (select unnest(v_pend) except select unnest(v_ids)) then
    return jsonb_build_object('ok', false, 'error', 'Salió otra prenda a su nombre mientras firmaba: vuelve a abrir la lista y que la vea.');
  end if;

  select max(m.persona) nombre, max(m.personal_entrega) tipo, max(m.propietario) propietario,
         (-sum(m.cantidad))::int total,
         string_agg(distinct m.periodo, ' / ') per, string_agg(distinct m.periodo_anio, ' / ') anio,
         string_agg(distinct m.entrega_venta, ' / ') tipo_ev
    into per from public.dot_movimientos m where m.id = any (v_ids);
  select string_agg(n || ' ' || lower(coalesce(prenda, '')) || ' talla ' || coalesce(talla, ''), ', ' order by prenda, talla)
    into v_desc
    from (select prenda, talla, (-sum(cantidad))::int n from public.dot_movimientos where id = any (v_ids) group by prenda, talla) s;

  insert into public.dot_actas (nombre, cedula, cargo, propietario, periodo, total_prendas, descripcion, firma, fecha_hora,
         encargado, anio, tipo, estado, origen, creado_por)
  values (per.nombre, v_ced, per.tipo, per.propietario, per.per, -per.total, v_desc, v_firma, now(), v_correo, per.anio,
          per.tipo_ev, 'FIRMADA', 'ERP', v_correo)
  returning id into v_acta;
  update public.dot_movimientos set acta_id = v_acta, estado_firma = 'FIRMADA' where id = any (v_ids);

  return jsonb_build_object('ok', true, 'acta_id', v_acta, 'nombre', per.nombre, 'unidades', per.total, 'descripcion', v_desc);
end $fn$;

-- ---------- 8) Salió pero no se entregó: vuelve al inventario ----------
-- p: { id (la salida pendiente), motivo }
create or replace function public.dot_anular_salida(p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $fn$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_id bigint; v_mot text := nullif(trim(coalesce(p ->> 'motivo', '')), ''); m record; v_rad int; v_per jsonb := public.dot_periodo_de(public.dot_hoy());
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  begin v_id := (p ->> 'id')::bigint; exception when others then v_id := null; end;
  if v_id is null then return jsonb_build_object('ok', false, 'error', 'Falta la prenda.'); end if;
  if v_mot is null then return jsonb_build_object('ok', false, 'error', 'Escribe por qué no se entregó: queda en el kardex.'); end if;
  perform pg_advisory_xact_lock(hashtext('dot_kardex'));
  select * into m from public.dot_movimientos where id = v_id for update;
  if m.id is null or m.estado_firma is distinct from 'PENDIENTE' then
    return jsonb_build_object('ok', false, 'error', 'Esa prenda ya no está pendiente de firma: vuelve a abrir la lista.');
  end if;
  v_rad := public.dot_radicado_max() + 1;
  insert into public.dot_movimientos (consecutivo, prenda, talla, referencia, referencia_id, factura, fecha_factura, movimiento,
         cantidad, valor_unitario, valor_iva, precio_total, proveedor, grupo_beneficiario, novedades, personal_entrega, persona,
         cedula, centro_costos, propietario, periodo, fecha_entrega, encargado, prenda_entrega, periodo_anio, anula_id,
         origen, creado_por)
  values ('RADICADO # ' || v_rad, m.prenda, m.talla, m.referencia, m.referencia_id, m.factura, m.fecha_factura, 'INGRESO MERCANCIA',
         -m.cantidad, m.valor_unitario, m.valor_iva, m.precio_total, m.proveedor, m.grupo_beneficiario,
         'ANULA ' || m.consecutivo || ' (no se entregó): ' || v_mot, m.personal_entrega, m.persona, m.cedula, m.centro_costos,
         m.propietario, v_per ->> 'periodo', public.dot_hoy(), v_correo, m.prenda, v_per ->> 'anio', m.id, 'ERP', v_correo);
  update public.dot_movimientos set estado_firma = 'ANULADA' where id = m.id;
  return jsonb_build_object('ok', true, 'radicado', 'RADICADO # ' || v_rad, 'cantidad', -m.cantidad);
end $fn$;

-- ---------- 9) Kardex y movimientos con el estado de la firma ----------
create or replace function public.dot_kardex(p_referencia text)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v jsonb; r record;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  select * into r from public.dot_ref(p_referencia);
  if r.referencia is null then return jsonb_build_object('ok', false, 'error', 'No existe esa referencia.'); end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'consecutivo', consecutivo, 'fecha', coalesce(fecha_entrega, fecha_factura), 'movimiento', movimiento,
           'cantidad', cantidad, 'saldo', saldo, 'persona', persona, 'cedula', cedula, 'entrega_venta', entrega_venta,
           'periodo', periodo, 'periodo_anio', periodo_anio, 'novedades', novedades, 'nota_excel', nota_excel,
           'encargado', encargado, 'origen', origen, 'estado_firma', estado_firma, 'acta_id', acta_id) order by id), '[]'::jsonb)
    into v
    from (select m.*, sum(cantidad) over (order by id)::int saldo
            from public.dot_movimientos m where m.referencia = p_referencia) x;
  return jsonb_build_object('ok', true, 'ref', to_jsonb(r), 'filas', v,
    'existencia', (select coalesce(sum(cantidad), 0)::int from public.dot_movimientos where referencia = p_referencia));
end $fn$;

-- El filtro de sql/292, otra vez (devuelve la fila completa, ahora con estado_firma y anula_id)
create or replace function public.dot_mov_filtrar(
  p_desde date, p_hasta date, p_q text, p_tipo text, p_prenda text, p_talla text, p_periodo text, p_anio text,
  p_ev text, p_personal text, p_referencia text)
returns setof public.dot_movimientos
language sql stable set search_path = public as $fn$
  select m.* from public.dot_movimientos m
   where coalesce(m.fecha_entrega, m.fecha_factura, (m.creado_en at time zone 'America/Bogota')::date)
         between coalesce(p_desde, '1900-01-01'::date) and coalesce(p_hasta, '2999-12-31'::date)
     and (p_tipo is null or m.movimiento = p_tipo)
     and (p_prenda is null or m.prenda = p_prenda or (p_prenda = '(vacío)' and m.prenda is null))
     and (p_talla is null or m.talla = p_talla or (p_talla = '(vacío)' and m.talla is null))
     and (p_periodo is null or m.periodo = p_periodo or (p_periodo = '(vacío)' and m.periodo is null))
     and (p_anio is null or m.periodo_anio = p_anio or (p_anio = '(vacío)' and m.periodo_anio is null))
     and (p_ev is null or m.entrega_venta = p_ev or (p_ev = '(vacío)' and m.entrega_venta is null))
     and (p_personal is null or m.personal_entrega = p_personal or (p_personal = '(vacío)' and m.personal_entrega is null))
     and (p_referencia is null or m.referencia = p_referencia)
     and (nullif(trim(coalesce(p_q, '')), '') is null
          or concat_ws(' ', m.consecutivo, m.prenda, m.talla, m.referencia, m.factura, m.proveedor, m.persona,
               m.cedula, m.centro_costos, m.propietario, m.entrega_venta, m.periodo, m.periodo_anio, m.novedades, m.encargado,
               m.prenda_entrega, m.personal_entrega) ilike '%' || trim(p_q) || '%')
$fn$;
revoke all on function public.dot_mov_filtrar(date, date, text, text, text, text, text, text, text, text, text) from public, anon, authenticated;

create or replace function public.dot_movimientos_lista(
  p_desde date default null, p_hasta date default null, p_q text default null, p_tipo text default null,
  p_prenda text default null, p_talla text default null, p_periodo text default null, p_anio text default null,
  p_ev text default null, p_personal text default null, p_referencia text default null,
  p_orden text default 'desc', p_despues bigint default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare
  v jsonb; v_n int; v_ent int; v_sal int; v_lim int := 5000;
  v_asc boolean := coalesce(p_orden, 'desc') = 'asc';
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  select count(*)::int, coalesce(sum(cantidad) filter (where cantidad > 0), 0)::int,
         coalesce(-sum(cantidad) filter (where cantidad < 0), 0)::int
    into v_n, v_ent, v_sal
    from public.dot_mov_filtrar(p_desde, p_hasta, p_q, p_tipo, p_prenda, p_talla, p_periodo, p_anio, p_ev, p_personal, p_referencia);
  with f as (
    select f.*, coalesce(f.fila_excel::bigint, 100000000 + f.id) orden_hoja,
           coalesce(f.fecha_entrega, f.fecha_factura, (f.creado_en at time zone 'America/Bogota')::date) fecha_mov
      from public.dot_mov_filtrar(p_desde, p_hasta, p_q, p_tipo, p_prenda, p_talla, p_periodo, p_anio, p_ev, p_personal, p_referencia) f),
  l as (
    select * from f
     where not v_asc or p_despues is null or f.orden_hoja > p_despues
     order by case when v_asc then f.orden_hoja end asc, case when not v_asc then f.fecha_mov end desc,
              case when not v_asc then f.orden_hoja end desc
     limit v_lim)
  select coalesce(jsonb_agg((to_jsonb(l) - 'firma') || jsonb_build_object('firma_txt',
           case l.estado_firma
             when 'PENDIENTE' then 'PENDIENTE DE FIRMA'
             when 'ANULADA' then 'ANULADA: NO SE ENTREGÓ'
             when 'FIRMADA' then 'FIRMADA EN EL ERP' || coalesce(' · acta #' || l.acta_id, '')
             else case when l.firma ~ '^data:' then 'FIRMADA EN EL ERP' || coalesce(' · acta #' || l.acta_id, '') else l.firma end
           end)
         order by case when v_asc then l.orden_hoja end asc, case when not v_asc then l.fecha_mov end desc,
                  case when not v_asc then l.orden_hoja end desc), '[]'::jsonb)
    into v from l;
  return jsonb_build_object('ok', true, 'filas', v, 'total', v_n, 'entraron', v_ent, 'salieron', v_sal,
    'recortado', v_n > v_lim and p_despues is null and not v_asc, 'limite', v_lim,
    'hay_mas', v_asc and jsonb_array_length(v) = v_lim);
end $fn$;

-- ---------- permisos: nadie anónimo; adentro cada función revisa el rol ----------
do $$
declare f text;
begin
  foreach f in array array[
    'public.dot_persona(text, text, text)',
    'public.dot_entregar(jsonb)',
    'public.dot_existencia_ref(text)',
    'public.dot_pendientes_firma(text)',
    'public.dot_firmar(jsonb)',
    'public.dot_anular_salida(jsonb)',
    'public.dot_kardex(text)',
    'public.dot_movimientos_lista(date, date, text, text, text, text, text, text, text, text, text, text, bigint)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
