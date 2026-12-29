-- =====================================================================================================
-- sql/292 · 👕 DOTACIÓN: buscar y escoger en los movimientos, y el Excel «tal cual como está la hoja»
-- =====================================================================================================
-- Pedido (29/12/2026): «tienes que organizar más para que la gente lo vea más organizado… que puedan descargar un
-- Excel todos los movimientos tal cual como está la hoja, que puedan buscar, puedan seleccionar, puedan buscar una
-- prenda… el código QR tiene que ser exacto con el ID que tiene».
--
-- Solo LECTURA: no cambia ni borra datos, no toca tablas ni permisos de nadie más.
--  1) dot_movimientos_lista: además de fechas, movimiento y buscador, ahora filtra por prenda, talla, periodo,
--     año del periodo, entrega/venta/obsequio, personal (conductor / administrativo) y referencia EXACTA (el texto
--     del QR, sin recortar espacios). Devuelve lo que entró y salió de TODO lo filtrado (antes la app sumaba solo
--     las filas que traía). Para el Excel trae las páginas en el orden de la hoja (p_orden 'asc' + p_despues = el último orden_hoja) y
--     la columna FIRMA como estaba en el Excel (la ruta de AppSheet); la firma dibujada en el ERP no viaja en la
--     lista (es una imagen): sale «FIRMADA EN EL ERP · acta #n».
--  2) dot_existencias: agrega GRUPO BENEFICIARIO y las opciones de los filtros de movimientos (prendas, tallas y
--     años que hay en el kardex).
-- Lo ven administración, Gestión Humana y GH y Comunicaciones (es_talento_humano), igual que en sql/291.
-- =====================================================================================================

-- ---------- 1) Movimientos con filtros ----------
-- El filtro va en una función aparte (solo la usa dot_movimientos_lista: nadie más la puede llamar)
create or replace function public.dot_mov_filtrar(
  p_desde date, p_hasta date, p_q text, p_tipo text, p_prenda text, p_talla text, p_periodo text, p_anio text,
  p_ev text, p_personal text, p_referencia text)
returns setof public.dot_movimientos
language sql stable set search_path = public as $fn$
  -- '(vacío)' en un filtro = las filas que en el Excel no tenían ese dato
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

drop function if exists public.dot_movimientos_lista(date, date, text, text);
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
  -- orden_hoja: el renglón del Excel (las filas del ERP van después, en el orden en que se registraron).
  -- En pantalla: lo más reciente primero por fecha.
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
           case when l.firma ~ '^data:' then 'FIRMADA EN EL ERP' || coalesce(' · acta #' || l.acta_id, '') else l.firma end)
         order by case when v_asc then l.orden_hoja end asc, case when not v_asc then l.fecha_mov end desc,
                  case when not v_asc then l.orden_hoja end desc), '[]'::jsonb)
    into v from l;
  return jsonb_build_object('ok', true, 'filas', v, 'total', v_n, 'entraron', v_ent, 'salieron', v_sal,
    'recortado', v_n > v_lim and p_despues is null and not v_asc, 'limite', v_lim,
    'hay_mas', v_asc and jsonb_array_length(v) = v_lim);
end $fn$;

-- ---------- 2) Existencias: + grupo beneficiario y las opciones de los filtros ----------
create or replace function public.dot_existencias()
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v jsonb; v_hoy date := public.dot_hoy();
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  with m as (
    select referencia,
           sum(cantidad)::int existencia,
           coalesce(sum(cantidad) filter (where cantidad > 0), 0)::int entradas,
           coalesce(-sum(cantidad) filter (where cantidad < 0), 0)::int salidas,
           max(coalesce(fecha_entrega, fecha_factura)) ultimo,
           count(*)::int movs
      from public.dot_movimientos where referencia is not null group by referencia),
  r as (select distinct on (referencia) * from public.dot_referencias where referencia is not null order by referencia, id),
  u as (select distinct on (referencia) referencia, prenda, talla, proveedor, factura, fecha_factura,
               valor_unitario, valor_iva, precio_total, grupo_beneficiario
          from public.dot_movimientos where referencia is not null order by referencia, id desc)
  select jsonb_agg(jsonb_build_object(
           'id', r.id, 'referencia', coalesce(r.referencia, m.referencia),
           'prenda', coalesce(r.prenda, u.prenda), 'talla', coalesce(r.talla, u.talla), 'sexo', r.sexo,
           'proveedor', coalesce(r.proveedor, u.proveedor), 'factura', coalesce(r.factura, u.factura),
           'fecha_factura', coalesce(r.fecha_factura, u.fecha_factura),
           'valor_unitario', coalesce(r.valor_unitario, u.valor_unitario),
           'valor_iva', coalesce(r.valor_iva, u.valor_iva),
           'total_valor', coalesce(r.total_valor, u.precio_total), 'estado', r.estado,
           'grupo_beneficiario', coalesce(r.grupo_beneficiario, u.grupo_beneficiario),
           'existencia', coalesce(m.existencia, 0), 'entradas', coalesce(m.entradas, 0), 'salidas', coalesce(m.salidas, 0),
           'ultimo', m.ultimo, 'movs', coalesce(m.movs, 0), 'en_catalogo', r.id is not null)
         order by coalesce(r.prenda, u.prenda), coalesce(r.talla, u.talla), coalesce(r.referencia, m.referencia))
    into v
    from r full join m on m.referencia = r.referencia
    left join u on u.referencia = coalesce(r.referencia, m.referencia);
  return jsonb_build_object('ok', true, 'filas', coalesce(v, '[]'::jsonb),
    'prendas', (select coalesce(jsonb_agg(nombre order by nombre), '[]'::jsonb) from public.dot_prendas where activo),
    'proveedores', (select coalesce(jsonb_agg(nombre order by nombre), '[]'::jsonb) from public.dot_proveedores where activo),
    'hoy', v_hoy, 'periodo', public.dot_periodo_de(v_hoy),
    'movimientos', (select count(*) from public.dot_movimientos),
    'actas', (select count(*) from public.dot_actas),
    'opciones_mov', jsonb_build_object(
      'prendas', (select coalesce(jsonb_agg(x order by x), '[]'::jsonb) from (select distinct prenda x from public.dot_movimientos where prenda is not null) a),
      'tallas', (select coalesce(jsonb_agg(x order by x), '[]'::jsonb) from (select distinct talla x from public.dot_movimientos where talla is not null) a),
      'anios', (select coalesce(jsonb_agg(x order by x desc), '[]'::jsonb) from (select distinct periodo_anio x from public.dot_movimientos where periodo_anio is not null) a)));
end $fn$;

-- ---------- permisos: como en sql/291 (nadie anónimo; la función revisa el rol por dentro) ----------
revoke all on function public.dot_movimientos_lista(date, date, text, text, text, text, text, text, text, text, text, text, bigint) from public, anon;
grant execute on function public.dot_movimientos_lista(date, date, text, text, text, text, text, text, text, text, text, text, bigint) to authenticated;
revoke all on function public.dot_existencias() from public, anon;
grant execute on function public.dot_existencias() to authenticated;
