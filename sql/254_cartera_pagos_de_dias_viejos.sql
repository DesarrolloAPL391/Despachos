-- 254: lo que se consignó DESPUÉS del arranque de la cartera para pagar un día de ANTES no cuenta como pago (17/12/2026).
--
-- Pedido del usuario (17/12, con pantallazo de «Mis consignaciones»): «aquí está haciendo las cuentas mal». A un conductor
-- el día 15/12 ($148.200) le salía «Faltan $11.400». Causa: la cartera arranca el 11/12 (liq_cartera_config.desde,
-- sql 14/12) y lo de antes no se cobra, pero el banco trae los pagos de los corresponsales días después: el conductor
-- consignó el 10/12 (para pagar el 10/12) y el 11/12 (para el 11/12), y las dos consignaciones llegaron en el archivo del
-- 13/12. Como el 13/12 es después del arranque, las dos contaron como pago; la del 10/12 pagaba un día que la cartera no
-- cobra, quedaba «de más» y tapaba por FIFO el 15/12. Medido: 1 caso probado por su colilla y 10 pagos de 6 conductores
-- ($824.600) cuyo valor es exactamente el de un día de la semana antes del arranque.
-- Decisión del usuario: «Automático + lista» (no cuentan; la oficina recibe un Excel con esos pagos para revisarlos).
--
-- Regla (solo mira la semana alrededor del arranque; si el arranque cambia, se mueve con él):
-- Un pago del banco de los 7 días después del arranque que NINGUNA colilla nueva reclama (misma cédula y valor, el día de
-- la colilla o el siguiente, como en sql/237) NO cuenta si:
--  1) «colilla»: una colilla con fecha del recibo ANTERIOR al arranque (de hasta 4 días antes) se casa con él (misma cédula
--     y valor, el banco lo trajo de 0 a 4 días después del recibo); o
--  2) «valor»: vale EXACTAMENTE lo de un día de la semana antes del arranque de ese conductor y NO lo de ningún día suyo de
--     la semana después; uno por cada día viejo así, menos los pagos de ese mismo valor que el banco ya trajo antes del
--     arranque (esos ya pagaron el día viejo).
-- La deuda de los días nuevos queda como es. El historial de liquidaciones y el banco no cambian: solo la cuenta.
-- Deshacer: la definición de _cartera_movs de sql/237 (quitar el CTE vj y su renglón en ban) y drop function
--           public._cartera_pagos_viejos(date).

-- @@ 1) los pagos que pagaron un día de antes del arranque (también sirve para el Excel de la oficina)
create or replace function public._cartera_pagos_viejos(p_desde date)
 returns table(id bigint, ced text, fecha date, valor bigint, motivo text, dia date)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with rb as (
    select b.id, b.fecha, b.valor, b.ced
      from public._recaudos_cartera(p_desde) b
     where b.valor > 0 and coalesce(b.ced, '') <> '' and b.fecha <= p_desde + 7
       -- si una colilla de después del arranque lo puede reclamar, es un pago nuevo
       and not exists (select 1 from public.liq_colillas c
                        where c.cedula = b.ced and c.valor = b.valor and c.fecha > p_desde
                          and b.fecha between c.fecha and c.fecha + 1)
  ),
  -- 1) la colilla lo prueba: el recibo es de antes del arranque y el banco lo trajo después
  colv as (
    select c.cedula as ced, c.id, c.fecha, c.valor, c.creado_en
      from public.liq_colillas c
     where c.fecha < p_desde and c.fecha >= p_desde - 4
  ),
  parv as (
    select pv.k, pv.bid
      from public._pareo_voraz((
        select coalesce(jsonb_agg(jsonb_build_array('v' || colv.id, rb.id) order by colv.fecha, colv.creado_en, colv.id, rb.fecha, rb.id), '[]'::jsonb)
          from colv join rb on rb.ced = colv.ced and rb.valor = colv.valor and rb.fecha between colv.fecha and colv.fecha + 4)) pv
  ),
  -- 2) sin colilla: vale lo de un día de la semana antes del arranque y no lo de un día de la semana después
  vie as (
    select l.conductor_cedula as ced, l.dinero as valor, count(*) as n, max(l.fecha) as dia
      from public.liquidaciones l
     where l.fecha between p_desde - 7 and p_desde - 1 and l.dinero > 0 and coalesce(l.conductor_cedula, '') <> ''
     group by 1, 2
  ),
  pre as (   -- pagos de ese valor que el banco ya trajo antes del arranque: esos ya pagaron el día viejo
    select r.ced, r.valor, count(*) as n
      from public._recaudos_cartera(p_desde - 8) r
     where r.fecha <= p_desde and r.valor > 0 and coalesce(r.ced, '') <> ''
     group by 1, 2
  ),
  z as (
    select rb.id, rb.ced, rb.fecha, rb.valor,
           row_number() over (partition by rb.ced, rb.valor order by rb.fecha, rb.id) as k
      from rb
     where not exists (select 1 from parv where parv.bid = rb.id)
       and not exists (select 1 from public.liquidaciones l
                        where l.conductor_cedula = rb.ced and l.dinero = rb.valor
                          and l.fecha between p_desde and p_desde + 7)
  )
  select rb.id, rb.ced, rb.fecha, rb.valor, 'colilla'::text, colv.fecha
    from parv join rb on rb.id = parv.bid join colv on 'v' || colv.id = parv.k
  union all
  select z.id, z.ced, z.fecha, z.valor, 'valor'::text, vie.dia
    from z join vie on vie.ced = z.ced and vie.valor = z.valor
    left join pre on pre.ced = z.ced and pre.valor = z.valor
   where z.k <= vie.n - coalesce(pre.n, 0)
$function$;
-- de uso interno (la llaman funciones del servidor): nadie desde la API
revoke all on function public._cartera_pagos_viejos(date) from public, anon, authenticated;

-- @@ 2) la cartera ya no los cuenta (la misma _cartera_movs de sql/237 + el CTE vj y su renglón en ban)
create or replace function public._cartera_movs(p_desde date, p_ced text default null::text, p_extra jsonb default null::jsonb)
 returns table(cedula text, clase text, ref text, fecha date, movil text, ruta text, valor bigint, estado text, ini bigint, fin bigint)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with x as (
    select (p_extra ->> 'fecha')::date as fecha, (p_extra ->> 'valor')::bigint as valor
     where p_ced is not null and p_extra is not null and (p_extra ->> 'valor') is not null
  ),
  cargos as (
    select l.conductor_cedula as ced, l.key as ref, l.fecha, l.movil, l.ruta, l.dinero as valor
      from public.liquidaciones l
     where l.fecha >= p_desde and l.dinero > 0 and coalesce(l.conductor_cedula, '') <> ''
       and (p_ced is null or l.conductor_cedula = p_ced)
  ),
  col as (
    select c.cedula as ced, c.id, c.fecha, c.movil, c.valor, c.banco, c.creado_en
      from public.liq_colillas c
     where c.fecha > p_desde and (p_ced is null or c.cedula = p_ced)
  ),
  -- Los depósitos del banco con la cédula a la que se le abonan (sql/203: quién consigna por quién)
  rb as (
    select b.id, b.fecha, b.valor, b.ced
      from public._recaudos_cartera(p_desde) b
     where b.valor > 0 and coalesce(b.ced, '') <> ''
  ),
  -- sql/237: cada colilla se casa con UNA consignación del banco (mismo valor, el día de la colilla o el siguiente)
  -- y cada consignación con UNA colilla. Primero las colillas ya enviadas, de la más vieja a la más nueva; la que
  -- se está revisando (x) al final, con lo que quede libre. Cada una toma la consignación libre más temprana.
  par as (
    select pv.k, pv.bid
      from public._pareo_voraz((
        select coalesce(jsonb_agg(jsonb_build_array(cx.k, rb.id) order by cx.o, cx.fecha, cx.t, cx.n, rb.fecha, rb.id), '[]'::jsonb)
          from (select 'c' || col.id as k, col.ced, col.fecha, col.valor, 0 as o, col.creado_en as t, col.id as n from col
                union all
                select 'nueva', p_ced, x.fecha, x.valor, 1, null, null from x) cx
          join rb on rb.ced = cx.ced and rb.valor = cx.valor and rb.fecha between cx.fecha and cx.fecha + 1)) pv
  ),
  -- sql/254: lo consignado después del arranque para pagar un día de antes (que la cartera no cobra)
  vj as materialized (
    select v.id from public._cartera_pagos_viejos(p_desde) v
  ),
  ban as (   -- consignaciones del extracto que NO son una colilla (enviada o la que se revisa)
    select rb.ced, rb.id, rb.fecha, rb.valor
      from rb
     where (p_ced is null or rb.ced = p_ced)
       and not exists (select 1 from par where par.bid = rb.id)
       and not exists (select 1 from vj where vj.id = rb.id)   -- sql/254
  ),
  abonos as (
    select col.ced, 'colilla'::text as clase, col.id::text as ref, col.fecha, col.movil, col.valor,
           case when exists (select 1 from par where par.k = 'c' || col.id) then 'CONFIRMADA'
                -- NO_APARECE solo si ya está el extracto de ESE banco del día y del siguiente
                when public._banco_clave(col.banco) is not null
                 and exists (select 1 from public.recaudos_banco r where r.fecha = col.fecha
                                and public._banco_clave(r.banco) = public._banco_clave(col.banco))
                 and exists (select 1 from public.recaudos_banco r where r.fecha = col.fecha + 1
                                and public._banco_clave(r.banco) = public._banco_clave(col.banco)) then 'NO_APARECE'
                else 'POR_CONFIRMAR' end as estado,
           col.creado_en as orden
      from col
    union all
    select ban.ced, 'banco', ban.id::text, ban.fecha, null, ban.valor, 'BANCO', ban.fecha::timestamptz from ban
    union all
    select p_ced, 'nueva', 'nueva', x.fecha, null, x.valor, 'NUEVA', 'infinity'::timestamptz from x
  )
  select ced, 'cargo', ref, fecha, movil, ruta, valor, null::text,
         sum(valor) over w - valor, sum(valor) over w
    from cargos
  window w as (partition by ced order by fecha, movil, ruta, ref rows unbounded preceding)
  union all
  select ced, clase, ref, fecha, movil, null, valor, estado,
         sum(valor) over w - valor, sum(valor) over w
    from abonos
  window w as (partition by ced order by fecha, orden, ref rows unbounded preceding)
$function$;
