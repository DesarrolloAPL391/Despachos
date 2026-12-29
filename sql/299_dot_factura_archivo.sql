-- =====================================================================================================
-- sql/299 · 👕 DOTACIÓN: el ARCHIVO de la factura (PDF o foto), uno por factura, y cada salida lo lleva
-- =====================================================================================================
-- Pedido (29/12/2026): «deja juntar la factura, pero solamente una factura de acuerdo a la cantidad de prendas…
-- cuando ya se vaya a entregar esa prenda de esa factura, traiga la factura directamente». El número de la factura
-- ya iba con cada referencia y cada salida (sql/291); el archivo no se guardaba (en el Excel la columna FACTURA
-- ADJUNTO está vacía en todas las filas). Ahora:
--   · El archivo se guarda UNA vez por factura: número + proveedor (tabla dot_facturas_archivo). Sirve para todas las
--     prendas de esa factura.
--   · Se sube al hacer el ingreso por compra (opcional) o después, desde el kardex, también para lo que ya está en
--     bodega (dot_factura_adjuntar).
--   · Cada ingreso y cada salida del ERP guarda en factura_adjunto el archivo de su factura. Las filas que vinieron del
--     Excel no se tocan.
--   · Los archivos van al bucket privado «dotacion» (f/<uuid>.pdf|jpg|png|webp, hasta 10 MB). Solo Talento humano
--     (administración y Gestión Humana) los sube y los ve, igual que el resto de la dotación.
-- Sin borrar nada. dot_ingresar y dot_entregar quedan iguales a como están en la base (sql/291-293) salvo el archivo.
-- =====================================================================================================
set local lock_timeout = '8s';

-- ---- 1) La llave de la factura: número y proveedor sin importar mayúsculas ni espacios ----
create or replace function public._dot_fkey(t text)
returns text language sql immutable set search_path = public as
$$ select upper(btrim(regexp_replace(coalesce(t, ''), '\s+', ' ', 'g'))) $$;
revoke all on function public._dot_fkey(text) from public, anon, authenticated;

-- ---- 2) Un archivo por factura ----
create table if not exists public.dot_facturas_archivo (
  factura    text not null,             -- _dot_fkey(número de la factura)
  proveedor  text not null,             -- _dot_fkey(proveedor)
  archivo    text not null,             -- ruta en el bucket «dotacion»
  nombre     text,                      -- nombre del archivo como lo subieron
  subido_por text,
  subido_en  timestamptz not null default now(),
  primary key (factura, proveedor)
);
alter table public.dot_facturas_archivo enable row level security;   -- sin políticas: solo por las funciones
revoke all on public.dot_facturas_archivo from public, anon, authenticated;

create or replace function public._dot_archivo_de(p_factura text, p_proveedor text)
returns text language sql stable set search_path = public as
$$ select a.archivo from public.dot_facturas_archivo a
    where a.factura = public._dot_fkey(p_factura) and a.proveedor = public._dot_fkey(p_proveedor)
      and public._dot_fkey(p_factura) <> '' $$;
revoke all on function public._dot_archivo_de(text, text) from public, anon, authenticated;

-- ---- 3) El bucket privado y quién sube y ve ----
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dotacion', 'dotacion', false, 10485760, array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists dot_fact_ins on storage.objects;
create policy dot_fact_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'dotacion' and (select public.es_talento_humano()) and name ~ '^f/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|png|webp)$');
drop policy if exists dot_fact_sel on storage.objects;
create policy dot_fact_sel on storage.objects for select to authenticated
  using (bucket_id = 'dotacion' and (select public.es_talento_humano()));

-- El archivo que mandan existe en el bucket y tiene la forma de ruta de la app
create or replace function public._dot_archivo_ok(p_archivo text)
returns boolean language sql stable security definer set search_path = public as
$$ select coalesce(p_archivo, '') ~ '^f/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|png|webp)$'
      and exists (select 1 from storage.objects o where o.bucket_id = 'dotacion' and o.name = p_archivo) $$;
revoke all on function public._dot_archivo_ok(text) from public, anon, authenticated;

-- ---- 4) La lista de facturas con archivo (la app la carga con las existencias) ----
create or replace function public.dot_facturas_archivos()
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  return jsonb_build_object('ok', true, 'filas', coalesce((select jsonb_agg(jsonb_build_object(
      'factura', factura, 'proveedor', proveedor, 'archivo', archivo, 'nombre', nombre, 'subido_por', subido_por,
      'subido_en', subido_en) order by factura, proveedor) from public.dot_facturas_archivo), '[]'::jsonb));
end $fn$;
revoke all on function public.dot_facturas_archivos() from public, anon;
grant execute on function public.dot_facturas_archivos() to authenticated;

-- ---- 5) Subir (o cambiar) el archivo de una factura que ya existe: también la que ya está en bodega ----
create or replace function public.dot_factura_adjuntar(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_fact text := public._dot_fkey(p ->> 'factura');
  v_prov text := public._dot_fkey(p ->> 'proveedor');
  v_arch text := nullif(trim(coalesce(p ->> 'archivo', '')), '');
  v_antes text; v_n int := 0;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  if v_fact = '' then return jsonb_build_object('ok', false, 'error', 'Esa prenda no tiene número de factura: no se le puede subir el archivo.'); end if;
  if not exists (select 1 from public.dot_referencias where public._dot_fkey(factura) = v_fact and public._dot_fkey(proveedor) = v_prov)
     and not exists (select 1 from public.dot_movimientos where public._dot_fkey(factura) = v_fact and public._dot_fkey(proveedor) = v_prov) then
    return jsonb_build_object('ok', false, 'error', 'No hay ninguna prenda con esa factura y ese proveedor.');
  end if;
  if not public._dot_archivo_ok(v_arch) then
    return jsonb_build_object('ok', false, 'error', 'El archivo de la factura no se subió bien: vuelve a escogerlo.');
  end if;
  select archivo into v_antes from public.dot_facturas_archivo where factura = v_fact and proveedor = v_prov;
  insert into public.dot_facturas_archivo (factura, proveedor, archivo, nombre, subido_por)
  values (v_fact, v_prov, v_arch, left(nullif(trim(coalesce(p ->> 'archivo_nombre', '')), ''), 200), v_correo)
  on conflict (factura, proveedor) do update
    set archivo = excluded.archivo, nombre = excluded.nombre, subido_por = excluded.subido_por, subido_en = now();
  -- los movimientos del ERP de esa factura que todavía no lo tenían (los del Excel no se tocan)
  update public.dot_movimientos set factura_adjunto = v_arch
   where origen = 'ERP' and factura_adjunto is null
     and public._dot_fkey(factura) = v_fact and public._dot_fkey(proveedor) = v_prov;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'factura', v_fact, 'proveedor', v_prov, 'archivo', v_arch, 'cambiado', v_antes is not null,
    'movimientos', v_n);
end $fn$;
revoke all on function public.dot_factura_adjuntar(jsonb) from public, anon;
grant execute on function public.dot_factura_adjuntar(jsonb) to authenticated;

-- ---- 6) Las dos funciones de siempre, con el archivo (el resto igual a como están en la base) ----
CREATE OR REPLACE FUNCTION public.dot_ingresar(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_hoy date := public.dot_hoy();
  v_tipo text := upper(coalesce(p ->> 'tipo', 'COMPRA'));
  v_fact text; v_fecha date; v_prov text; v_nov text := nullif(trim(coalesce(p ->> 'novedades', '')), '');
  v_per jsonb := public.dot_periodo_de(public.dot_hoy());
  l jsonb; r record; v_cant int; v_prenda text; v_talla text; v_sexo text; v_vu numeric; v_iva numeric; v_refx text;
  v_rad int; v_ids jsonb := '[]'::jsonb; v_id bigint; v_unid int := 0;
  v_arch text := nullif(trim(coalesce(p ->> 'archivo', '')), '');   -- sql/299: el archivo de la factura (opcional)
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  if jsonb_typeof(p -> 'lineas') is distinct from 'array' or jsonb_array_length(p -> 'lineas') = 0 then
    return jsonb_build_object('ok', false, 'error', 'Agrega al menos una prenda.');
  end if;
  if jsonb_array_length(p -> 'lineas') > 100 then
    return jsonb_build_object('ok', false, 'error', 'Máximo 100 líneas por ingreso.');
  end if;
  if v_tipo = 'COMPRA' then
    v_fact := upper(nullif(trim(coalesce(p ->> 'factura', '')), ''));
    v_prov := upper(nullif(trim(coalesce(p ->> 'proveedor', '')), ''));
    begin v_fecha := nullif(p ->> 'fecha_factura', '')::date; exception when others then v_fecha := null; end;
    if v_fact is null then return jsonb_build_object('ok', false, 'error', 'Escribe el número de la factura.'); end if;
    if v_prov is null then return jsonb_build_object('ok', false, 'error', 'Escribe el proveedor.'); end if;
    if v_fecha is null then return jsonb_build_object('ok', false, 'error', 'Escribe la fecha de la factura.'); end if;
    if v_fecha > v_hoy then return jsonb_build_object('ok', false, 'error', 'La fecha de la factura no puede ser futura.'); end if;
    if v_arch is not null and not public._dot_archivo_ok(v_arch) then
      return jsonb_build_object('ok', false, 'error', 'El archivo de la factura no se subió bien: vuelve a escogerlo.');
    end if;
  elsif v_tipo = 'REINTEGRO' then
    if v_nov is null then
      return jsonb_build_object('ok', false, 'error', 'Escribe el motivo del reintegro o del ajuste: queda en el kardex.');
    end if;
  else
    return jsonb_build_object('ok', false, 'error', 'Tipo de ingreso no válido.');
  end if;

  perform pg_advisory_xact_lock(hashtext('dot_kardex'));
  v_rad := public.dot_radicado_max();
  if v_tipo = 'COMPRA' then
    insert into public.dot_proveedores (nombre, origen, creado_por) values (v_prov, 'ERP', v_correo) on conflict (nombre) do nothing;
    -- sql/299: el archivo queda con la factura (número + proveedor): sirve para todas sus prendas y sus salidas
    if v_arch is not null then
      insert into public.dot_facturas_archivo (factura, proveedor, archivo, nombre, subido_por)
      values (public._dot_fkey(v_fact), public._dot_fkey(v_prov), v_arch, left(nullif(trim(coalesce(p ->> 'archivo_nombre', '')), ''), 200), v_correo)
      on conflict (factura, proveedor) do update
        set archivo = excluded.archivo, nombre = excluded.nombre, subido_por = excluded.subido_por, subido_en = now();
    end if;
  end if;

  for l in select value from jsonb_array_elements(p -> 'lineas') loop
    begin v_cant := (l ->> 'cantidad')::int; exception when others then v_cant := null; end;
    if v_cant is null or v_cant <= 0 or v_cant > 5000 then
      raise exception 'Revisa las cantidades: deben ser números enteros mayores que cero.' using errcode = 'P0001';
    end if;
    if v_tipo = 'REINTEGRO' then
      select * into r from public.dot_ref(l ->> 'referencia');
      if r.referencia is null then
        raise exception 'No existe la referencia «%».', coalesce(l ->> 'referencia', '') using errcode = 'P0001';
      end if;
    else
      v_prenda := upper(nullif(trim(coalesce(l ->> 'prenda', '')), ''));
      v_talla := upper(nullif(trim(coalesce(l ->> 'talla', '')), ''));
      v_sexo := upper(nullif(trim(coalesce(l ->> 'sexo', '')), ''));
      begin
        v_vu := (l ->> 'valor_unitario')::numeric;
        v_iva := coalesce(nullif(l ->> 'valor_iva', '')::numeric, round(v_vu * 0.19, 2));
      exception when others then v_vu := null; end;
      if v_prenda is null or v_talla is null then
        raise exception 'A cada prenda le falta el nombre o la talla.' using errcode = 'P0001';
      end if;
      if v_vu is null or v_vu < 0 or v_iva < 0 then
        raise exception 'Revisa el valor unitario de %.', v_prenda using errcode = 'P0001';
      end if;
      v_refx := v_prenda || ' TALLA ' || v_talla || ' ' || v_fact || ' ' || v_prov;
      select * into r from public.dot_ref(v_refx);
      if r.referencia is null then
        insert into public.dot_referencias (prenda, referencia, talla, proveedor, grupo_beneficiario, factura, fecha_factura,
               valor_unitario, valor_iva, total_valor, sexo, estado, origen, creado_por)
        values (v_prenda, v_refx, v_talla, v_prov, 'APL', v_fact, v_fecha, v_vu, v_iva, v_vu + v_iva, v_sexo, 'ACTIVO', 'ERP', v_correo);
        insert into public.dot_prendas (nombre, origen, creado_por) values (v_prenda, 'ERP', v_correo) on conflict (nombre) do nothing;
        select * into r from public.dot_ref(v_refx);
      end if;
    end if;
    v_rad := v_rad + 1;
    insert into public.dot_movimientos (consecutivo, prenda, talla, referencia, referencia_id, factura, fecha_factura, movimiento,
           cantidad, valor_unitario, valor_iva, precio_total, proveedor, grupo_beneficiario, novedades, periodo, fecha_entrega,
           encargado, prenda_entrega, periodo_anio, origen, creado_por, factura_adjunto)
    values ('RADICADO # ' || v_rad, r.prenda, r.talla, r.referencia, r.id, r.factura, r.fecha_factura, 'INGRESO MERCANCIA',
           v_cant, r.valor_unitario, r.valor_iva, r.total_valor, r.proveedor, coalesce(r.grupo_beneficiario, 'APL'),
           case when v_tipo = 'REINTEGRO' then 'REINTEGRO / AJUSTE: ' || v_nov else v_nov end,
           v_per ->> 'periodo', v_hoy, v_correo, r.prenda, v_per ->> 'anio', 'ERP', v_correo, public._dot_archivo_de(r.factura, r.proveedor))
    returning id into v_id;
    v_ids := v_ids || to_jsonb('RADICADO # ' || v_rad);
    v_unid := v_unid + v_cant;
  end loop;
  return jsonb_build_object('ok', true, 'radicados', v_ids, 'unidades', v_unid);
exception when sqlstate 'P0001' then
  return jsonb_build_object('ok', false, 'error', sqlerrm);
end $function$;
revoke all on function public.dot_ingresar(jsonb) from public, anon;
grant execute on function public.dot_ingresar(jsonb) to authenticated;

CREATE OR REPLACE FUNCTION public.dot_entregar(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
           estado_firma, origen, creado_por, factura_adjunto)
    values ('RADICADO # ' || v_rad, r.prenda, r.talla, r.referencia, r.id, r.factura, r.fecha_factura, 'SALIDA MERCANCIA',
           -l.cantidad, r.valor_unitario, r.valor_iva, r.total_valor, r.proveedor, coalesce(r.grupo_beneficiario, 'APL'), v_nov,
           per.tipo, per.nombre, per.cedula, per.centro_costos, per.nombre_propietario, v_tipo, v_per, v_hoy, v_correo, r.prenda,
           v_anio, 'PENDIENTE', 'ERP', v_correo, public._dot_archivo_de(r.factura, r.proveedor));
    v_ids := v_ids || to_jsonb('RADICADO # ' || v_rad);
    v_total := v_total + l.cantidad;
  end loop;

  return jsonb_build_object('ok', true, 'nombre', per.nombre, 'cedula', per.cedula, 'radicados', v_ids, 'unidades', v_total,
    'pendientes', (select coalesce(-sum(cantidad), 0)::int from public.dot_movimientos where estado_firma = 'PENDIENTE' and cedula = per.cedula));
end $function$;
revoke all on function public.dot_entregar(jsonb) from public, anon;
grant execute on function public.dot_entregar(jsonb) to authenticated;
