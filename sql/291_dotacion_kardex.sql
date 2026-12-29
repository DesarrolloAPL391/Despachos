-- =====================================================================================================
-- sql/291 · 👕 DOTACIÓN: el Kardex de uniformes dentro del ERP
-- =====================================================================================================
-- Pedido (29/12/2026): «Le agregué un archivo que se llama KARDEX inventario base de datos. Esa base de datos es
-- para la entrega de uniformes para todos los conductores y personal administrativo de la compañía… Importa toda
-- la información, crea las tablas, deja toda la información tal cual como está y permite que se puedan hacer
-- salidas e ingresos.»
--
-- El libro viene de la app de AppSheet. Cada hoja queda en su tabla, fila por fila, con el número de la fila en
-- el Excel (fila_excel) y origen = 'EXCEL'. Lo que se registre en el ERP queda con origen = 'ERP'.
--   interm                → dot_referencias   cada prenda comprada (prenda + talla + factura + proveedor)
--   Copia de movimientos  → dot_movimientos   el kardex: INGRESO MERCANCIA suma, SALIDA MERCANCIA resta
--   FIRMAS SUPLEMENTARIAS → dot_actas         la constancia firmada de cada entrega
--   REGISTRO DE BONOS     → dot_bonos
--   PROVEDORES            → dot_proveedores
--   NOMENCLATURA          → dot_prendas
-- · La EXISTENCIA de una referencia es la suma de sus cantidades, como en el Excel.
-- · Las columnas llevan el nombre del Excel. Excepción: la columna «ESTADO» de movimientos trae el nombre de la
--   prenda y aquí se llama `prenda`; la «PRENDA» del final de esa hoja (el nombre de la entrega) es `prenda_entrega`.
-- · excel_texto: si una celda estaba escrita distinto a como queda en su columna (p. ej. «$ 45.000» en un valor),
--   aquí queda el texto original. nota_excel: los comentarios que tenían las celdas.
-- · Las firmas, adjuntos y soportes del Excel son RUTAS a imágenes guardadas en el Drive de AppSheet: quedan las
--   rutas. Lo que se entregue por el ERP lleva la firma dibujada en pantalla (PNG) en el acta.
-- · «Script QR» del Excel era una fórmula que armaba el código QR de la referencia (api.qrserver.com) y en el
--   archivo salía #NAME?: no se guarda; la app arma el mismo QR con la referencia.
-- · Nada se borra: un error se corrige con otro movimiento (como los «ajuste» del Excel).
-- · Lo ven y lo registran administración, Gestión Humana y GH y Comunicaciones (es_talento_humano). Las tablas
--   no se leen directo: todo va por estas funciones.
-- La carga de los datos del Excel la hace aparte scratchpad/kardex/importar.py (no va en este archivo).
-- =====================================================================================================

-- ---------- 1) Tablas ----------
create table if not exists public.dot_prendas (
  id          bigint generated always as identity primary key,
  nombre      text not null unique,
  activo      boolean not null default true,
  fila_excel  int,
  origen      text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en   timestamptz not null default now(),
  creado_por  text
);
comment on table public.dot_prendas is 'Dotación: nombres de prenda (hoja NOMENCLATURA del Kardex). sql/291';

create table if not exists public.dot_proveedores (
  id          bigint generated always as identity primary key,
  nombre      text not null unique,
  activo      boolean not null default true,
  fila_excel  int,
  origen      text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en   timestamptz not null default now(),
  creado_por  text
);
comment on table public.dot_proveedores is 'Dotación: proveedores (hoja PROVEDORES del Kardex). sql/291';

create table if not exists public.dot_referencias (
  id                  bigint generated always as identity primary key,
  prenda              text,
  referencia          text,          -- «ID_REFERENCIA PRENDA»: prenda + TALLA + talla + factura + proveedor
  talla               text,
  proveedor           text,
  grupo_beneficiario  text,
  factura             text,
  fecha_factura       date,
  valor_unitario      numeric,       -- sin IVA
  valor_iva           numeric,
  total_valor         numeric,       -- «TOTA VALOR»: valor unitario con IVA
  sexo                text,
  estado              text,
  nota_excel          text,
  excel_texto         jsonb,
  fila_excel          int,
  origen              text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en           timestamptz not null default now(),
  creado_por          text
);
create index if not exists dot_referencias_ref on public.dot_referencias (referencia);
comment on table public.dot_referencias is 'Dotación: cada prenda comprada (hoja interm del Kardex). La referencia puede repetirse (13 en el Excel). sql/291';

create table if not exists public.dot_actas (
  id                    bigint generated always as identity primary key,
  key_appsheet          text,          -- «KEY»
  nombre                text,          -- «NOMBRE PERSONA»
  estado                text,
  cedula                text,
  cargo                 text,          -- CONDUCTOR | ADMINISTRATIVO
  propietario           text,
  periodo               text,          -- «PERIODO ENTREGADO»
  total_prendas         int,           -- «TOTAL PRENDAS ESTREGADA»: negativo = salió
  descripcion           text,          -- «DESCRIPCION PRENDAS»
  correo_propietario    text,
  celular_propietario   text,
  copia_correo_persona  text,
  firma                 text,          -- «FIRMA ELECTRONICA»: ruta en AppSheet (Excel) o PNG data URI (ERP)
  fecha_hora            timestamptz,   -- «HORA Y FECHA» (hora de Colombia)
  encargado             text,
  adjunto               text,
  anio                  text,          -- «AÑO ESTREGADO»
  tipo                  text,          -- ERP: ENTREGA | VENTA | OBSEQUIO
  excel_texto           jsonb,
  fila_excel            int,
  origen                text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en             timestamptz not null default now(),
  creado_por            text
);
create index if not exists dot_actas_cedula on public.dot_actas (cedula);
create index if not exists dot_actas_fecha on public.dot_actas (fecha_hora);
comment on table public.dot_actas is 'Dotación: constancias firmadas de entrega (hoja FIRMAS SUPLEMENTARIAS del Kardex). sql/291';

create table if not exists public.dot_movimientos (
  id                    bigint generated always as identity primary key,
  consecutivo           text,          -- «RADICADO # n»: uno por fila
  prenda                text,          -- columna «ESTADO» del Excel (trae el nombre de la prenda)
  talla                 text,
  referencia            text,          -- «ID_REFERENCIA PRENDA»
  referencia_id         bigint references public.dot_referencias (id),
  factura               text,          -- «# FACTURA»
  fecha_factura         date,
  movimiento            text not null check (movimiento in ('INGRESO MERCANCIA', 'SALIDA MERCANCIA')),
  cantidad              int not null,  -- positivo entra, negativo sale
  valor_unitario        numeric,
  valor_iva             numeric,       -- «VALOR IVA INCLUIDO»: el IVA de una unidad
  precio_total          numeric,       -- una unidad con IVA
  proveedor             text,
  grupo_beneficiario    text,
  novedades             text,
  factura_adjunto       text,
  personal_entrega      text,          -- CONDUCTOR | ADMINISTRATIVO
  persona               text,
  cedula                text,
  centro_costos         text,
  propietario           text,
  correo_confirmacion   text,
  entrega_venta         text,          -- ENTREGA | VENTA | OBSEQUIO
  periodo               text,
  soporte_pago          text,
  fecha_entrega         date,
  encargado             text,          -- «ENCARGAD@»
  firma                 text,
  prenda_entrega        text,          -- la «PRENDA» del final de la hoja
  totales               int,
  periodo_anio          text,          -- «PERIODO AÑO»
  acta_id               bigint references public.dot_actas (id),
  nota_excel            text,
  excel_texto           jsonb,
  fila_excel            int,
  origen                text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en             timestamptz not null default now(),
  creado_por            text
);
create index if not exists dot_movimientos_ref on public.dot_movimientos (referencia);
create index if not exists dot_movimientos_cedula on public.dot_movimientos (cedula);
create index if not exists dot_movimientos_acta on public.dot_movimientos (acta_id);
create index if not exists dot_movimientos_fecha on public.dot_movimientos (fecha_entrega);
comment on table public.dot_movimientos is 'Dotación: el kardex de uniformes (hoja Copia de movimientos). Existencia = suma de cantidad por referencia. sql/291';

create table if not exists public.dot_bonos (
  id              bigint generated always as identity primary key,
  key_appsheet    text,
  empleado        text,
  valor           numeric,
  cedula          text,
  cargo           text,
  descripcion     text,          -- «DESCRIPCION DE BONO ENTREGADO»
  firma           text,
  fecha_recibido  date,
  excel_texto     jsonb,
  fila_excel      int,
  origen          text not null default 'ERP' check (origen in ('EXCEL', 'ERP')),
  creado_en       timestamptz not null default now(),
  creado_por      text
);
comment on table public.dot_bonos is 'Dotación: bonos entregados (hoja REGISTRO DE BONOS del Kardex). sql/291';

-- Nadie lee ni escribe las tablas directo: todo por las funciones de abajo.
do $$
declare t text;
begin
  foreach t in array array['dot_prendas', 'dot_proveedores', 'dot_referencias', 'dot_actas', 'dot_movimientos', 'dot_bonos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ---------- 2) Ayudas ----------
create or replace function public.dot_hoy() returns date
language sql stable set search_path = public as $fn$ select (now() at time zone 'America/Bogota')::date $fn$;

-- El periodo que se está entregando en una fecha, como se ha hecho: enero = diciembre del año anterior,
-- febrero a junio = abril, julio a octubre = agosto, noviembre y diciembre = diciembre.
create or replace function public.dot_periodo_de(p_dia date) returns jsonb
language sql immutable set search_path = public as $fn$
  select case
    when extract(month from p_dia) = 1 then jsonb_build_object('periodo', 'PERIODO 3 DICIEMBRE', 'anio', (extract(year from p_dia)::int - 1)::text)
    when extract(month from p_dia) <= 6 then jsonb_build_object('periodo', 'PERIODO 1 ABRIL', 'anio', extract(year from p_dia)::int::text)
    when extract(month from p_dia) <= 10 then jsonb_build_object('periodo', 'PERIODO 2 AGOSTO', 'anio', extract(year from p_dia)::int::text)
    else jsonb_build_object('periodo', 'PERIODO 3 DICIEMBRE', 'anio', extract(year from p_dia)::int::text)
  end
$fn$;

-- El siguiente «RADICADO # n» (uno por fila, como en el Excel). Se llama con el candado dot_kardex tomado.
create or replace function public.dot_radicado_max() returns int
language sql stable set search_path = public as $fn$
  select coalesce(max((substring(consecutivo from '^RADICADO # ?(\d+)'))::int), 0) from public.dot_movimientos
$fn$;

-- Los datos de una referencia: del catálogo, y si no está ahí (6 del Excel), de su último movimiento.
create or replace function public.dot_ref(p_referencia text)
returns table (id bigint, referencia text, prenda text, talla text, factura text, fecha_factura date, proveedor text,
               grupo_beneficiario text, valor_unitario numeric, valor_iva numeric, total_valor numeric, sexo text)
language sql stable set search_path = public as $fn$
  select * from (
    (select r.id, r.referencia, r.prenda, r.talla, r.factura, r.fecha_factura, r.proveedor, r.grupo_beneficiario,
            r.valor_unitario, r.valor_iva, r.total_valor, r.sexo
       from public.dot_referencias r where r.referencia = p_referencia order by r.id limit 1)
    union all
    (select null::bigint, m.referencia, m.prenda, m.talla, m.factura, m.fecha_factura, m.proveedor, m.grupo_beneficiario,
            m.valor_unitario, m.valor_iva, m.precio_total, null::text
       from public.dot_movimientos m where m.referencia = p_referencia order by m.id desc limit 1)
  ) s order by (s.id is null), s.id limit 1
$fn$;

do $$
declare f text;
begin
  foreach f in array array['public.dot_hoy()', 'public.dot_periodo_de(date)', 'public.dot_radicado_max()', 'public.dot_ref(text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

-- ---------- 3) Existencias: una fila por referencia ----------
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
               valor_unitario, valor_iva, precio_total
          from public.dot_movimientos where referencia is not null order by referencia, id desc)
  select jsonb_agg(jsonb_build_object(
           'id', r.id, 'referencia', coalesce(r.referencia, m.referencia),
           'prenda', coalesce(r.prenda, u.prenda), 'talla', coalesce(r.talla, u.talla), 'sexo', r.sexo,
           'proveedor', coalesce(r.proveedor, u.proveedor), 'factura', coalesce(r.factura, u.factura),
           'fecha_factura', coalesce(r.fecha_factura, u.fecha_factura),
           'valor_unitario', coalesce(r.valor_unitario, u.valor_unitario),
           'valor_iva', coalesce(r.valor_iva, u.valor_iva),
           'total_valor', coalesce(r.total_valor, u.precio_total), 'estado', r.estado,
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
    'actas', (select count(*) from public.dot_actas));
end $fn$;

-- ---------- 4) Movimientos (el kardex), con filtros ----------
create or replace function public.dot_movimientos_lista(p_desde date default null, p_hasta date default null,
  p_q text default null, p_tipo text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v jsonb; v_n int; v_q text := nullif(trim(coalesce(p_q, '')), ''); v_lim int := 5000;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  with f as (
    select m.* from public.dot_movimientos m
     where coalesce(m.fecha_entrega, m.fecha_factura, (m.creado_en at time zone 'America/Bogota')::date)
           between coalesce(p_desde, '1900-01-01'::date) and coalesce(p_hasta, '2999-12-31'::date)
       and (p_tipo is null or m.movimiento = p_tipo)
       and (v_q is null or concat_ws(' ', m.consecutivo, m.prenda, m.talla, m.referencia, m.factura, m.proveedor, m.persona,
              m.cedula, m.centro_costos, m.propietario, m.entrega_venta, m.periodo, m.periodo_anio, m.novedades, m.encargado,
              m.prenda_entrega, m.personal_entrega) ilike '%' || v_q || '%')),
  c as (select count(*)::int n from f),
  l as (select * from f order by id desc limit v_lim)
  select (select n from c), coalesce(jsonb_agg(to_jsonb(l) - 'firma' order by l.id desc), '[]'::jsonb) into v_n, v from l;
  return jsonb_build_object('ok', true, 'filas', v, 'total', v_n, 'recortado', v_n > v_lim, 'limite', v_lim);
end $fn$;

-- ---------- 5) El kardex de UNA referencia, con el saldo fila por fila ----------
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
           'encargado', encargado, 'origen', origen) order by id), '[]'::jsonb)
    into v
    from (select m.*, sum(cantidad) over (order by id)::int saldo
            from public.dot_movimientos m where m.referencia = p_referencia) x;
  return jsonb_build_object('ok', true, 'ref', to_jsonb(r), 'filas', v);
end $fn$;

-- ---------- 6) Actas de entrega ----------
create or replace function public.dot_actas_lista(p_desde date default null, p_hasta date default null, p_q text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v jsonb; v_n int; v_q text := nullif(trim(coalesce(p_q, '')), ''); v_lim int := 5000;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  with f as (
    select a.* from public.dot_actas a
     where coalesce((a.fecha_hora at time zone 'America/Bogota')::date, (a.creado_en at time zone 'America/Bogota')::date)
           between coalesce(p_desde, '1900-01-01'::date) and coalesce(p_hasta, '2999-12-31'::date)
       and (v_q is null or concat_ws(' ', a.nombre, a.cedula, a.cargo, a.propietario, a.periodo, a.anio, a.descripcion,
              a.encargado, a.tipo) ilike '%' || v_q || '%')),
  c as (select count(*)::int n from f),
  l as (select * from f order by fecha_hora desc nulls last, id desc limit v_lim)
  select (select n from c), coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'fecha_hora', fecha_hora, 'nombre', nombre, 'cedula', cedula, 'cargo', cargo, 'propietario', propietario,
           'periodo', periodo, 'anio', anio, 'total_prendas', total_prendas, 'descripcion', descripcion, 'encargado', encargado,
           'tipo', tipo, 'origen', origen, 'tiene_firma', firma is not null, 'firma_png', firma like 'data:image/%',
           'firma_ruta', case when firma not like 'data:%' then firma end, 'adjunto', adjunto,
           'correo_propietario', correo_propietario, 'celular_propietario', celular_propietario)
         order by fecha_hora desc nulls last, id desc), '[]'::jsonb)
    into v_n, v from l;
  return jsonb_build_object('ok', true, 'filas', v, 'total', v_n, 'recortado', v_n > v_lim, 'limite', v_lim);
end $fn$;

-- Una acta con su firma y sus prendas. Las del Excel no estaban enlazadas a los movimientos: se muestran las
-- salidas de esa cédula el mismo día (lo más probable), marcadas como tales.
create or replace function public.dot_acta(p_id bigint)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare a public.dot_actas%rowtype; v jsonb; v_enlazadas boolean := true;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  select * into a from public.dot_actas where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe esa acta.'); end if;
  select jsonb_agg(jsonb_build_object('consecutivo', consecutivo, 'prenda', prenda, 'talla', talla, 'referencia', referencia,
           'cantidad', cantidad, 'entrega_venta', entrega_venta, 'fecha', fecha_entrega) order by id)
    into v from public.dot_movimientos where acta_id = a.id;
  if v is null then
    v_enlazadas := false;
    select jsonb_agg(jsonb_build_object('consecutivo', consecutivo, 'prenda', prenda, 'talla', talla, 'referencia', referencia,
             'cantidad', cantidad, 'entrega_venta', entrega_venta, 'fecha', fecha_entrega) order by id)
      into v from public.dot_movimientos
     where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = regexp_replace(coalesce(a.cedula, ''), '\D', '', 'g')
       and a.cedula is not null
       and fecha_entrega = (a.fecha_hora at time zone 'America/Bogota')::date;
  end if;
  return jsonb_build_object('ok', true, 'acta', to_jsonb(a) - 'excel_texto', 'prendas', coalesce(v, '[]'::jsonb),
                            'enlazadas', v_enlazadas);
end $fn$;

-- ---------- 7) Bonos ----------
create or replace function public.dot_bonos_lista()
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana ven la dotación.');
  end if;
  return jsonb_build_object('ok', true, 'filas', (select coalesce(jsonb_agg(to_jsonb(b) order by b.fecha_recibido desc nulls last, b.id), '[]'::jsonb)
                                                     from public.dot_bonos b));
end $fn$;

-- ---------- 8) La persona que recibe: del Perfil, con lo que ya recibió ----------
create or replace function public.dot_persona(p_cedula text, p_periodo text default null, p_anio text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'); p record; v_per jsonb; v_hist jsonb;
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
  select jsonb_agg(jsonb_build_object('consecutivo', consecutivo, 'prenda', prenda, 'talla', talla, 'cantidad', -cantidad,
           'fecha', fecha_entrega, 'entrega_venta', entrega_venta) order by id)
    into v_per from public.dot_movimientos
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced and movimiento = 'SALIDA MERCANCIA'
     and periodo = p_periodo and periodo_anio = p_anio;
  select jsonb_agg(x order by x.id desc) into v_hist from (
    select id, consecutivo, prenda, talla, -cantidad cantidad, fecha_entrega fecha, entrega_venta, periodo, periodo_anio
      from public.dot_movimientos
     where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced and movimiento = 'SALIDA MERCANCIA'
     order by id desc limit 30) x;
  return jsonb_build_object('ok', true, 'persona', to_jsonb(p), 'en_periodo', coalesce(v_per, '[]'::jsonb),
                            'historial', coalesce(v_hist, '[]'::jsonb));
end $fn$;

-- ---------- 9) INGRESO de mercancía ----------
-- p: { tipo: 'COMPRA' | 'REINTEGRO', factura, fecha_factura, proveedor, novedades,
--      lineas: [ COMPRA: {prenda, talla, sexo, cantidad, valor_unitario, valor_iva?}  |  REINTEGRO: {referencia, cantidad} ] }
-- COMPRA crea la referencia como en el Excel: «PRENDA TALLA t FACTURA PROVEEDOR» (si ya existe, le suma).
-- REINTEGRO (devolución o ajuste) suma a una referencia que ya existe y pide el motivo.
create or replace function public.dot_ingresar(p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $fn$
declare
  v_correo text := coalesce(auth.jwt() ->> 'email', 'sistema');
  v_hoy date := public.dot_hoy();
  v_tipo text := upper(coalesce(p ->> 'tipo', 'COMPRA'));
  v_fact text; v_fecha date; v_prov text; v_nov text := nullif(trim(coalesce(p ->> 'novedades', '')), '');
  v_per jsonb := public.dot_periodo_de(public.dot_hoy());
  l jsonb; r record; v_cant int; v_prenda text; v_talla text; v_sexo text; v_vu numeric; v_iva numeric; v_refx text;
  v_rad int; v_ids jsonb := '[]'::jsonb; v_id bigint; v_unid int := 0;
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
           encargado, prenda_entrega, periodo_anio, origen, creado_por)
    values ('RADICADO # ' || v_rad, r.prenda, r.talla, r.referencia, r.id, r.factura, r.fecha_factura, 'INGRESO MERCANCIA',
           v_cant, r.valor_unitario, r.valor_iva, r.total_valor, r.proveedor, coalesce(r.grupo_beneficiario, 'APL'),
           case when v_tipo = 'REINTEGRO' then 'REINTEGRO / AJUSTE: ' || v_nov else v_nov end,
           v_per ->> 'periodo', v_hoy, v_correo, r.prenda, v_per ->> 'anio', 'ERP', v_correo)
    returning id into v_id;
    v_ids := v_ids || to_jsonb('RADICADO # ' || v_rad);
    v_unid := v_unid + v_cant;
  end loop;
  return jsonb_build_object('ok', true, 'radicados', v_ids, 'unidades', v_unid);
exception when sqlstate 'P0001' then
  return jsonb_build_object('ok', false, 'error', sqlerrm);
end $fn$;

-- ---------- 10) SALIDA: entrega, venta u obsequio a una persona, con su firma ----------
-- p: { cedula, tipo: 'ENTREGA' | 'VENTA' | 'OBSEQUIO', periodo, anio, novedades, firma (PNG data URI),
--      lineas: [{referencia, cantidad}] }
-- No deja sacar más de lo que hay. Crea el acta (con la firma) y una fila de SALIDA MERCANCIA por prenda.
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
  v_firma text := nullif(p ->> 'firma', '');
  per record; l record; r record; v_hay int; v_rad int; v_acta bigint; v_desc text[] := '{}'; v_total int := 0;
  v_ids jsonb := '[]'::jsonb;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana registran la dotación.');
  end if;
  if v_ced = '' then return jsonb_build_object('ok', false, 'error', 'Escribe la cédula de quien recibe.'); end if;
  select cedula, nombre, tipo, cargo, centro_costos, nombre_propietario into per
    from public.perfilsociodemografico where cedula = v_ced limit 1;
  if per.cedula is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el personal (Perfil sociodemográfico).');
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
  if v_firma is null or v_firma !~ '^data:image/png;base64,' then
    return jsonb_build_object('ok', false, 'error', 'Falta la firma de quien recibe.');
  end if;
  if length(v_firma) > 600000 then return jsonb_build_object('ok', false, 'error', 'La firma es demasiado grande.'); end if;
  if jsonb_typeof(p -> 'lineas') is distinct from 'array' or jsonb_array_length(p -> 'lineas') = 0 then
    return jsonb_build_object('ok', false, 'error', 'Agrega al menos una prenda.');
  end if;
  if jsonb_array_length(p -> 'lineas') > 60 then
    return jsonb_build_object('ok', false, 'error', 'Máximo 60 prendas por entrega.');
  end if;

  perform pg_advisory_xact_lock(hashtext('dot_kardex'));
  -- Primero se revisa que alcance (la misma referencia puede venir en dos líneas)
  if exists (select 1 from jsonb_array_elements(p -> 'lineas') e
              where coalesce(e.value ->> 'cantidad', '') !~ '^[0-9]{1,4}$' or nullif(e.value ->> 'referencia', '') is null) then
    return jsonb_build_object('ok', false, 'error', 'Revisa las prendas: a cada una le falta la referencia o la cantidad.');
  end if;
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

  insert into public.dot_actas (nombre, cedula, cargo, propietario, periodo, total_prendas, descripcion, firma, fecha_hora,
         encargado, anio, tipo, origen, creado_por)
  values (per.nombre, per.cedula, per.tipo, per.nombre_propietario, v_per, 0, '', v_firma, now(), v_correo, v_anio, v_tipo,
          'ERP', v_correo)
  returning id into v_acta;

  v_rad := public.dot_radicado_max();
  for l in select e.value ->> 'referencia' referencia, (e.value ->> 'cantidad')::int cantidad
             from jsonb_array_elements(p -> 'lineas') with ordinality e(value, n) order by e.n loop
    select * into r from public.dot_ref(l.referencia);
    v_rad := v_rad + 1;
    insert into public.dot_movimientos (consecutivo, prenda, talla, referencia, referencia_id, factura, fecha_factura, movimiento,
           cantidad, valor_unitario, valor_iva, precio_total, proveedor, grupo_beneficiario, novedades, personal_entrega, persona,
           cedula, centro_costos, propietario, entrega_venta, periodo, fecha_entrega, encargado, prenda_entrega, periodo_anio,
           acta_id, origen, creado_por)
    values ('RADICADO # ' || v_rad, r.prenda, r.talla, r.referencia, r.id, r.factura, r.fecha_factura, 'SALIDA MERCANCIA',
           -l.cantidad, r.valor_unitario, r.valor_iva, r.total_valor, r.proveedor, coalesce(r.grupo_beneficiario, 'APL'), v_nov,
           per.tipo, per.nombre, per.cedula, per.centro_costos, per.nombre_propietario, v_tipo, v_per, v_hoy, v_correo, r.prenda,
           v_anio, v_acta, 'ERP', v_correo);
    v_ids := v_ids || to_jsonb('RADICADO # ' || v_rad);
    v_total := v_total + l.cantidad;
    v_desc := v_desc || (l.cantidad || ' ' || lower(coalesce(r.prenda, '')) || ' talla ' || coalesce(r.talla, ''));
  end loop;
  update public.dot_actas set total_prendas = -v_total, descripcion = array_to_string(v_desc, ', ') where id = v_acta;

  return jsonb_build_object('ok', true, 'acta_id', v_acta, 'nombre', per.nombre, 'radicados', v_ids, 'unidades', v_total);
end $fn$;

-- ---------- 11) Permisos de las funciones: solo con sesión (y adentro, solo Talento humano) ----------
do $$
declare f text;
begin
  foreach f in array array[
    'public.dot_existencias()',
    'public.dot_movimientos_lista(date, date, text, text)',
    'public.dot_kardex(text)',
    'public.dot_actas_lista(date, date, text)',
    'public.dot_acta(bigint)',
    'public.dot_bonos_lista()',
    'public.dot_persona(text, text, text)',
    'public.dot_ingresar(jsonb)',
    'public.dot_entregar(jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
