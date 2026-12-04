-- ============================================================================
-- 218_vigilante_parado_ajuste.sql
-- Ajuste de sql/217 con lo visto en vivo el 28/11/2026 (13:10-13:20): un bus que frena un momento (semáforo, una
-- parada) deja un PARADO "candidato"; si arranca, ese candidato seguía vivo hasta 10 min sin verse y, mientras
-- tanto, si el bus se quedaba quieto DE VERDAD en otro sitio, ese caso no podía nacer (un solo caso vivo por bus y
-- viaje) → abría tarde y con menos minutos de los reales.
-- Ahora: el PARADO candidato se descarta en la misma pasada en que el bus se ve andando (> 3 km/h) o a más de 80 m
-- de donde se quedó quieto. Solo los CANDIDATOS: un caso ya ABIERTO se cierra como siempre (10 min sin verse).
-- Se inserta UN bloque en vigilante_ruta leyendo su definición (sin reescribirla).
-- DESHACER: quitar el bloque "-- 218:" de vigilante_ruta (mismo do, al revés).
-- ============================================================================
do $do$
declare
  d text; n int;
  ancla constant text := E'  select count(*) into v_borrados from b;\n';
  nuevo constant text := E'  select count(*) into v_borrados from b;\n'
    || E'  -- 218: el PARADO candidato que ya arrancó (o se movió más de 80 m) se descarta ya, para que no tape una parada real\n'
    || E'  with b2 as (\n'
    || E'    delete from public.vigilancia_casos c using _vop o\n'
    || E'     where c.estado = ''CANDIDATO'' and c.tipo = ''PARADO'' and c.movil = o.movil\n'
    || E'       and coalesce(c.regid, 0) = coalesce(o.regid, 0) and o.gps > now() - interval ''6 minutes'' and o.lat is not null\n'
    || E'       and (coalesce(o.vel, 0) > 3\n'
    || E'            or sqrt(power((o.lon - (c.evidencia->0->>''lon'')::float8) * 110659, 2)\n'
    || E'                  + power((o.lat - (c.evidencia->0->>''lat'')::float8) * 110540, 2)) > 80)\n'
    || E'    returning 1)\n'
    || E'  select v_borrados + count(*) into v_borrados from b2;\n';
begin
  d := pg_get_functiondef('public.vigilante_ruta(int, int, int, int, int, int, int, int, int, int)'::regprocedure);
  if position('-- 218:' in d) > 0 then raise notice 'vigilante_ruta ya tiene el ajuste 218'; return; end if;
  n := (length(d) - length(replace(d, ancla, ''))) / length(ancla);
  if n <> 1 then raise exception 'vigilante_ruta cambió: el ancla aparece % veces. No se aplica.', n; end if;
  execute replace(d, ancla, nuevo);
end $do$;
