-- sql/256 · Liquidaciones: lo que se borra de la hoja se borra de la base (17/12/2026)
--
-- Hasta ahora la carga de la hoja solo agregaba y corregía: una fila borrada en la hoja se quedaba
-- en la base (el 17/12 había 22, todas de antes del 11/12; salían en el historial de Liquidaciones).
-- Ahora liquidaciones_procesar quita de la base las KEY que ya no vienen en la hoja y guarda una copia
-- en liquidaciones_borradas (con la petición de la descarga) para poder devolverlas.
-- Frenos: la descarga debe traer al menos el 95 % de las filas que hay en la base y no se quitan más
-- de 300 de una vez; si no, no se borra nada y el resultado trae 'sin_quitar' y 'nota_borrado'.
-- Ninguna tabla tiene llave foránea hacia liquidaciones (las fotos van por bus y día).
--
-- Deshacer: devolver lo borrado con
--   insert into public.liquidaciones (key, fecha, ruta, viajes, movil, conductor, conductor_cedula, unidades,
--     descontar, total_liquidar, liquidar, dinero, punto, propietario, creado_en, actualizado_en)
--   select ... from public.liquidaciones_borradas where ... on conflict (key) do nothing;
-- y volver a crear liquidaciones_procesar sin el bloque «sql/256» (la versión de sql/231).

create table if not exists public.liquidaciones_borradas (
  id               bigint generated always as identity primary key,
  key              text not null,
  fecha            date,
  ruta             text,
  viajes           integer,
  movil            text,
  conductor        text,
  conductor_cedula text,
  unidades         integer,
  descontar        integer,
  total_liquidar   integer,
  liquidar         integer,
  dinero           bigint,
  punto            text,
  propietario      text,
  cuadra           boolean,
  creado_en        timestamptz,
  actualizado_en   timestamptz,
  peticion         bigint,
  borrada_en       timestamptz not null default now()
);
create index if not exists liq_borradas_key_idx on public.liquidaciones_borradas (key);

alter table public.liquidaciones_borradas enable row level security;
revoke all on public.liquidaciones_borradas from public, anon, authenticated;
grant select on public.liquidaciones_borradas to authenticated;
drop policy if exists liq_borradas_admin_lee on public.liquidaciones_borradas;
create policy liq_borradas_admin_lee on public.liquidaciones_borradas
  for select to authenticated using ((select public.es_admin()));

CREATE OR REPLACE FUNCTION public.liquidaciones_procesar()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'net'
AS $function$
declare
  v_req bigint; v_hecho bigint; v_st int; v_err text; v_txt text;
  v_leidas int := 0; v_malas int := 0; v_antes int; v_toc int := 0; v_nuevas int;
  v_desde date; v_hasta date; v_out jsonb;
  v_sobran int := 0; v_borradas int := 0; v_frenado boolean := false;   -- sql/256
begin
  if not (select public.es_liq_ve()) and session_user not in ('postgres', 'supabase_admin') then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;

  select request_id, procesado_id into v_req, v_hecho
    from public.liquidaciones_fuente where id = 1;

  if v_req is null then
    return jsonb_build_object('ok', false, 'error', 'No hay ninguna descarga pedida.');
  end if;
  if v_req is not distinct from v_hecho then
    return jsonb_build_object('ok', true, 'sin_cambios', true,
                              'nota', 'Esa descarga ya se habia procesado.');
  end if;

  select status_code, error_msg, content into v_st, v_err, v_txt
    from net._http_response where id = v_req;

  if not found then
    return jsonb_build_object('ok', true, 'esperando', true,
                              'nota', 'La hoja todavia se esta descargando.');
  end if;
  if coalesce(v_st, 0) <> 200 then
    return jsonb_build_object('ok', false,
      'error', 'La hoja respondio ' || coalesce(v_st::text, 'sin codigo') ||
               coalesce(' - ' || v_err, ''));
  end if;

  -- Parseo por conjuntos: 1 segundo para 29.000 filas. Se comprobo que todas las lineas traen
  -- 12 comas y que no hay comas dentro de los campos, por eso partir por coma es seguro.
  drop table if exists _liq;
  create temp table _liq on commit drop as
  with lineas as (
    select row_number() over () as nro, btrim(l, E'\r') as l
      from regexp_split_to_table(coalesce(v_txt, ''), E'\n') as l
  ),
  campos as (
    select string_to_array(l, ',') as c from lineas where nro > 1 and btrim(l) <> ''
  )
  select btrim(c[1])                      as key,
         public._f_cl(btrim(c[2]))        as fecha,
         upper(btrim(c[3]))               as ruta,     -- la hoja mezcla 133I y 133i
         nullif(btrim(c[4]), '')::int     as viajes,
         btrim(c[5])                      as movil,
         btrim(c[6])                      as conductor,
         nullif(btrim(c[7]), '')::int     as unidades,
         nullif(btrim(c[8]), '')::int     as descontar,
         nullif(btrim(c[9]), '')::int     as total_liquidar,
         nullif(btrim(c[10]), '')::int    as liquidar,
         nullif(btrim(c[11]), '')::bigint as dinero,
         btrim(coalesce(c[12], ''))       as punto,
         btrim(coalesce(c[13], ''))       as propietario
    from campos
   where coalesce(btrim(c[1]), '') <> ''
     and array_length(c, 1) >= 11;

  select count(*) into v_leidas from _liq;
  select count(*) into v_malas  from _liq where fecha is null;

  -- La hoja trae 1 KEY repetida: con el duplicado dentro, el "on conflict" falla entero.
  delete from _liq a using _liq b where a.key = b.key and a.ctid < b.ctid;

  select min(fecha), max(fecha) into v_desde, v_hasta from _liq where fecha is not null;
  select count(*) into v_antes from public.liquidaciones;

  with per as (
    select distinct on (public._nom_cmp(nombre))
           public._nom_cmp(nombre) as k, cedula
      from public.perfilsociodemografico
     where coalesce(btrim(nombre), '') <> ''
     order by public._nom_cmp(nombre), (estado = 'ACTIVO') desc, cedula
  ),
  -- sql/231: si el nombre no está igual, las mismas palabras en otro orden ("apellido nombre"),
  -- siempre que en el Perfil haya UNA sola persona con esas palabras.
  per2 as (
    select public._nom_palabras(nombre) as k, min(cedula) as cedula
      from public.perfilsociodemografico
     where coalesce(btrim(nombre), '') <> ''
     group by public._nom_palabras(nombre)
    having count(distinct cedula) = 1
  ),
  up as (
    insert into public.liquidaciones as l
      (key, fecha, ruta, viajes, movil, conductor, conductor_cedula,
       unidades, descontar, total_liquidar, liquidar, dinero, punto, propietario)
    select t.key, t.fecha, t.ruta, t.viajes, t.movil, t.conductor, coalesce(p.cedula, p2.cedula),
           t.unidades, t.descontar, t.total_liquidar, t.liquidar, t.dinero,
           nullif(t.punto, ''), nullif(t.propietario, '')
      from _liq t
      left join per p on p.k = public._nom_cmp(t.conductor)
      left join per2 p2 on p.k is null and p2.k = public._nom_palabras(t.conductor)
     where t.fecha is not null
    on conflict (key) do update set
      fecha = excluded.fecha, ruta = excluded.ruta, viajes = excluded.viajes,
      movil = excluded.movil, conductor = excluded.conductor,
      conductor_cedula = excluded.conductor_cedula,
      unidades = excluded.unidades, descontar = excluded.descontar,
      total_liquidar = excluded.total_liquidar, liquidar = excluded.liquidar,
      dinero = excluded.dinero, punto = excluded.punto, propietario = excluded.propietario,
      actualizado_en = now()
    where l.fecha is distinct from excluded.fecha
       or l.ruta is distinct from excluded.ruta
       or l.viajes is distinct from excluded.viajes
       or l.movil is distinct from excluded.movil
       or l.conductor is distinct from excluded.conductor
       or l.conductor_cedula is distinct from excluded.conductor_cedula
       or l.unidades is distinct from excluded.unidades
       or l.descontar is distinct from excluded.descontar
       or l.total_liquidar is distinct from excluded.total_liquidar
       or l.liquidar is distinct from excluded.liquidar
       or l.dinero is distinct from excluded.dinero
       or l.punto is distinct from excluded.punto
    returning 1
  ) select count(*) into v_toc from up;

  v_nuevas := (select count(*) from public.liquidaciones) - v_antes;

  -- sql/256: lo que ya NO está en la hoja se quita de la base (la hoja manda: "lo que viene de la
  -- hoja es lo que se tiene que cobrar"). Se guarda una copia en liquidaciones_borradas para poder
  -- devolverlo. Se cuenta contra TODAS las KEY de la hoja, también las de fecha mala, para no quitar
  -- una fila solo porque ese día la fecha vino mal escrita.
  -- Frenos, por si Google entrega la hoja a medias o alguien la vacía por error: la descarga tiene
  -- que traer al menos el 95 % de lo que hay en la base y no se quitan más de 300 filas de una vez.
  -- Si se frena no se borra nada y el resultado lo dice ('sin_quitar').
  select count(*) into v_sobran
    from public.liquidaciones l
   where not exists (select 1 from _liq t where t.key = l.key);

  if v_sobran > 0 then
    if v_leidas < v_antes * 0.95 or v_sobran > 300 then
      v_frenado := true;
    else
      with b as (
        delete from public.liquidaciones l
         where not exists (select 1 from _liq t where t.key = l.key)
        returning l.*
      )
      insert into public.liquidaciones_borradas
        (key, fecha, ruta, viajes, movil, conductor, conductor_cedula, unidades, descontar,
         total_liquidar, liquidar, dinero, punto, propietario, cuadra, creado_en, actualizado_en, peticion)
      select key, fecha, ruta, viajes, movil, conductor, conductor_cedula, unidades, descontar,
             total_liquidar, liquidar, dinero, punto, propietario, cuadra, creado_en, actualizado_en, v_req
        from b;
      get diagnostics v_borradas = row_count;
    end if;
  end if;

  v_out := jsonb_build_object('ok', true,
    'leidas', v_leidas, 'sin_fecha', v_malas,
    'nuevas', v_nuevas, 'actualizadas', greatest(0, v_toc - v_nuevas),
    'borradas', v_borradas,
    'desde', v_desde, 'hasta', v_hasta,
    'total', (select count(*) from public.liquidaciones),
    'sin_cedula', (select count(*) from public.liquidaciones where conductor_cedula is null),
    'no_cuadran', (select count(*) from public.liquidaciones where cuadra is false));
  if v_frenado then
    v_out := v_out || jsonb_build_object('sin_quitar', v_sobran,
      'nota_borrado', 'Hay ' || v_sobran || ' filas en la base que no vinieron en la hoja; no se quitaron porque '
        || case when v_leidas < v_antes * 0.95 then 'la descarga trajo menos del 95 % de las filas' else 'son más de 300 de una vez' end
        || '. Revisar la hoja.');
  end if;

  update public.liquidaciones_fuente
     set procesado_id = v_req, procesado_en = now(), resultado = v_out
   where id = 1;

  return v_out;
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $function$;
