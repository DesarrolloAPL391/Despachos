-- 255: la colilla se casa con su pago del banco aunque el banco lo traiga hasta 4 DÍAS después (17/12/2026).
--
-- Pedido del usuario (17/12, «si hazlo»). Causa: sql/237 casa cada colilla con UNA consignación del banco del mismo valor
-- «el día de la colilla o el siguiente». Pero hay corresponsales que el banco reporta 2 o 3 días después de la fecha del
-- recibo (medido en las colillas con pago encontrado: 1, 1, 2, 3 y 3 días). Así, cuando llega el archivo del banco, la
-- colilla y su pago no se casan y la misma plata cuenta DOS veces (la colilla y la línea del banco): la cartera le muestra
-- al conductor que debe menos de lo real. Ahora la ventana es del día del recibo hasta 4 días después. Cada colilla sigue
-- tomando la consignación libre MÁS TEMPRANA (si el banco la trae el mismo día, esa).
-- NO_APARECE (la colilla que el banco no trae) ahora exige el archivo de ese banco del día de la colilla y uno de 4 días
-- después o más; antes de eso queda «por confirmar» (y cuenta como pago, como siempre).
--
-- Se cambian, sobre la definición VIVA (como sql/237), solo esas ventanas:
--   _cartera_movs (la cartera: Mis consignaciones, tablero, mora, puntualidad), colillas_listar (🧾 Colillas),
--   _colilla_reparto (el aviso al subir una colilla) y _cartera_pagos_viejos (sql/254: un pago que una colilla nueva
--   puede reclamar no es de un día viejo).
-- No se tocan _liq_cuenta ni la rama sin arranque de colillas_por_liquidacion: son del flujo viejo de colillas (v341).
-- Deshacer: el mismo bloque con los reemplazos al revés.

set lock_timeout = '4s';
do $do$
declare
  c record; d text; n int; nuevo text;
begin
  for c in
    select * from (values
      ('public._cartera_movs(date,text,jsonb)', 'rb.fecha between cx.fecha and cx.fecha + 1', 'rb.fecha between cx.fecha and cx.fecha + 4'),
      ('public._cartera_movs(date,text,jsonb)', 'where r.fecha = col.fecha + 1', 'where r.fecha >= col.fecha + 4'),
      ('public._cartera_movs(date,text,jsonb)', '(mismo valor, el día de la colilla o el siguiente)', '(mismo valor, del día de la colilla hasta 4 días después: sql/255)'),
      ('public._cartera_movs(date,text,jsonb)', 'extracto de ESE banco del día y del siguiente', 'extracto de ESE banco del día y de 4 días después o más (sql/255)'),
      ('public.colillas_listar(date,date)', 'rb.fecha between col.fecha and col.fecha + 1', 'rb.fecha between col.fecha and col.fecha + 4'),
      ('public.colillas_listar(date,date)', 'where r.fecha = c.fecha + 1', 'where r.fecha >= c.fecha + 4'),
      ('public._colilla_reparto(text,date,bigint,text)', 'r.fecha between p_fecha and p_fecha + 1', 'r.fecha between p_fecha and p_fecha + 4'),
      ('public._cartera_pagos_viejos(date)', 'b.fecha between c.fecha and c.fecha + 1', 'b.fecha between c.fecha and c.fecha + 4')
    ) as t(fn, viejo, nuevo_txt)
  loop
    d := pg_get_functiondef(c.fn::regprocedure);
    n := (length(d) - length(replace(d, c.viejo, ''))) / length(c.viejo);
    if n <> 1 then
      raise exception 'sql/255: en % el texto «%» aparece % veces (se esperaba 1)', c.fn, c.viejo, n;
    end if;
    nuevo := replace(d, c.viejo, c.nuevo_txt);
    execute nuevo;
  end loop;
end
$do$;
reset lock_timeout;
