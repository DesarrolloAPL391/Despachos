-- =====================================================================================================
-- sql/298 · 👕 DOTACIÓN: al entregar, cuánto hay de ESA PRENDA Y TALLA (todas sus facturas), contado en vivo
-- =====================================================================================================
-- Pedido (29/12/2026): «cuando se vaya a entregar una prenda, le diga el stock real que hay de esa prenda».
-- Hasta hoy, al leer el QR o escoger la prenda, la entrega decía cuántas hay de ESA referencia (la bolsa de una
-- factura). Pero la misma prenda y talla suele estar en varias facturas: de las 173 prendas y tallas con existencia,
-- 101 están repartidas en 2 a 7 facturas. Ahora dot_existencia_ref devuelve además «grupo»: el total en bodega de
-- la misma prenda y talla y cuánto hay en cada factura (la más vieja primero), contado en este momento.
-- Es la misma cuenta que la pestaña Existencias en «Lo que hay por prenda y talla»: la prenda y la talla como las
-- muestra la lista (las del catálogo; si la referencia no está en el catálogo, las de su último movimiento) y solo
-- las referencias con existencia mayor que cero.
-- Solo lectura. La entrega sigue sacando de la referencia (la factura) que se escoge o se lee con el QR; la app
-- usa la lista por factura para seguir con la siguiente factura cuando la primera no alcanza.
-- Sin cambios en tablas ni en permisos: la función conserva su nombre, sus argumentos y sus permisos (sql/293).
-- =====================================================================================================
set local lock_timeout = '8s';

create or replace function public.dot_existencia_ref(p_referencia text)
returns jsonb
language plpgsql stable security definer set search_path = public as $fn$
declare r record; v jsonb; g jsonb;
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

  -- La misma prenda y talla en todas sus facturas (como «Lo que hay por prenda y talla» de Existencias)
  with cat as (select distinct on (referencia) referencia, prenda, talla, factura, fecha_factura, proveedor
                 from public.dot_referencias where referencia is not null order by referencia, id),
  ult as (select distinct on (referencia) referencia, prenda, talla, factura, fecha_factura, proveedor
            from public.dot_movimientos where referencia is not null order by referencia, id desc),
  refs as (select coalesce(c.referencia, u.referencia) referencia, coalesce(c.prenda, u.prenda) prenda, coalesce(c.talla, u.talla) talla,
                  coalesce(c.factura, u.factura) factura, coalesce(c.fecha_factura, u.fecha_factura) fecha_factura,
                  coalesce(c.proveedor, u.proveedor) proveedor
             from cat c full join ult u on u.referencia = c.referencia),
  mias as (select * from refs where prenda is not distinct from r.prenda and talla is not distinct from r.talla),
  ex as (select m.referencia, sum(m.cantidad)::int existencia
           from public.dot_movimientos m where m.referencia in (select referencia from mias) group by m.referencia)
  select jsonb_build_object(
           'prenda', r.prenda, 'talla', r.talla,
           'existencia', coalesce(sum(e.existencia) filter (where e.existencia > 0), 0)::int,
           'facturas', coalesce(jsonb_agg(jsonb_build_object(
                         'referencia', x.referencia, 'factura', x.factura, 'fecha_factura', x.fecha_factura,
                         'proveedor', x.proveedor, 'existencia', e.existencia)
                       order by x.fecha_factura nulls last, x.factura, x.referencia)
                       filter (where e.existencia > 0), '[]'::jsonb))
    into g
    from mias x join ex e on e.referencia = x.referencia;

  return jsonb_build_object('ok', true, 'ref', to_jsonb(r), 'en', now(), 'grupo', g) || v;
end $fn$;
revoke all on function public.dot_existencia_ref(text) from public, anon;
grant execute on function public.dot_existencia_ref(text) to authenticated;
