-- 269: BITÁCORA DE TALLER — SOLO la hoja del taller, sin CloudFleet (21/12/2026).
--
-- El usuario (21/12): «la bitácora de taller no tiene nada que ver con CloudFleet». sql/261 juntaba cada llegada de la
-- hoja con la orden de CloudFleet del mismo bus (y tomaba de allá la salida) y sql/268 lo ampliaba a 7 días: las dos
-- cosas mezclaban datos que no son de la bitácora. Desde el 09/09/2026 la hoja solo trae la llegada (todo queda
-- «VEHICULO PENDIENTE DE REVISION»): eso se muestra tal cual, sin rellenarlo con CloudFleet.
--
-- bitacora_tablero recibe p_cf (opcional, por defecto true):
--   * p_cf = true (lo que llama la app publicada v423, sin el parámetro): EXACTAMENTE como sql/261;
--   * p_cf = false (la app local): no lee taller_ordenes; la salida es solo la de la hoja, sin alerta SIN_CLOUDFLEET
--     ni tipos «según CloudFleet».
-- Reemplaza la versión de sql/268 (p_dias), que solo usaba la app local y queda descartada.
-- Solo LEE (stable).

drop function if exists public.bitacora_tablero(date, date, text, text, text, int);
drop function if exists public.bitacora_tablero(date, date, text, text, text);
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
     where p_cf   -- sql/269: con p_cf = false la bitácora es SOLO la hoja (no tiene nada que ver con CloudFleet)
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
             case when p_cf and x0.etapa = 'PENDIENTE' and x0.cf_numero is null and x0.fecha >= v_cf_desde then 'SIN_CLOUDFLEET' end
           ], null) as alertas
      from x0
  ),
  f as (select * from x where p_etapa is null or (case when p_etapa = 'EN_TALLER' then en_taller else etapa = p_etapa end))
  select jsonb_build_object('ok', true,
    'hoy', v_hoy, 'cf_desde', case when p_cf then v_cf_desde end, 'con_cloudfleet', p_cf,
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

revoke all on function public.bitacora_tablero(date, date, text, text, text, boolean) from public, anon;
grant execute on function public.bitacora_tablero(date, date, text, text, text, boolean) to authenticated;
