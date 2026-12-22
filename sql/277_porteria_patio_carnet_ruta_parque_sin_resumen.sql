-- =============================================================================================================
-- 277 · 🚪 PORTERÍA DEL PATIO (vigilante): EL CARNET, LA RUTA DEL PARQUE Y SIN ABRIR EL RESUMEN     (22/12/2026)
-- Pedidos del usuario (22/12/2026), sobre la Portería del ERP que usa la cuenta de vigilante (sql/176):
--   «los conductores tienen carnet. Hay que poner por la cédula y por el escaneo del código QR del conductor»
--   «al escoger un carro debe de traer la ruta que tenga en el parque automotor, y que salga una lista de carros
--    en el caso de que no lea el QR»
--   «carro que registre en la portería no tiene que abrir en la hoja de resumen. Eso es para la 36i, pero todavía
--    no está en funcionamiento … después te diré cómo es»
-- • porteria_carnet(texto): busca al conductor por lo que trae el QR del carnet con _tport_por_carnet (sql/276:
--   cédula, código o nombre; si hay dos con ese nombre NO escoge y pide la cédula) y devuelve SOLO el nombre y si
--   está activo en Gestión Humana, como porteria_conductor. La cédula nunca llega a la pantalla.
-- • porteria_registrar recibe p_carnet (el texto leído) y la base lo vuelve a buscar. identificado_por = CARNET.
-- • porteria_registrar YA NO ABRE EL RESUMEN: solo guarda la salida (carro, conductor, ruta, foto, ubicación).
--   Tampoco frena si el carro ya tiene un Resumen abierto (ese lo maneja el despachador). Lo de la 36i queda para
--   cuando el usuario explique cómo es.
-- • porteria_datos: la ruta que se propone es la del PARQUE AUTOMOTOR; si el parque trae un grupo que no es una
--   ruta («130-130A-132-132A», «Integradas»), la del último Resumen del carro (30 días). Cada carro trae
--   ruta_de (PARQUE | RESUMEN), el texto del parque y si ya salió hoy por portería (en lugar del Resumen abierto).
-- Medido el 22/12: 332 carros activos, todos con ruta en el parque; 294 son una ruta de la lista y 38 un grupo.
-- porteria_anular no cambia: sin Resumen solo marca el registro anulado (el delete no encuentra nada).
-- Las funciones son las de sql/176 tal como están en la base, con esos cambios.
-- =============================================================================================================

set lock_timeout = '5s';

-- ---------------------------------------------------------------------------
-- 1) identificado_por admite CARNET
-- ---------------------------------------------------------------------------
alter table public.porteria_ingresos drop constraint porteria_ingresos_identificado_por_check;
alter table public.porteria_ingresos add constraint porteria_ingresos_identificado_por_check
  check (identificado_por = any (array['CEDULA'::text, 'LISTA'::text, 'CARNET'::text]));

-- ---------------------------------------------------------------------------
-- 2) Los datos de la pantalla: la ruta del parque automotor
-- ---------------------------------------------------------------------------
create or replace function public.porteria_datos()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  return jsonb_build_object('ok', true, 'hoy', v_hoy,
    'ahora', to_char(now() at time zone 'America/Bogota', 'HH24:MI'),
    -- los carros ACTIVOS del parque, con la ruta del parque (o la del último Resumen) y si ya salieron hoy por portería
    'buses', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', v.id, 'numero', btrim(v.numero), 'placa', coalesce(nullif(btrim(pa.placa), ''), v.placa),
                 'ruta_id', coalesce(pr.id, ult.ruta_id),
                 'ruta_de', case when pr.id is not null then 'PARQUE' when ult.ruta_id is not null then 'RESUMEN' end,
                 'ruta_parque', nullif(btrim(pa.ruta), ''),
                 'salio', (select jsonb_build_object('hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'),
                                                     'conductor', i.conductor_nombre)
                             from public.porteria_ingresos i
                            where i.vehiculo_id = v.id and i.fecha = v_hoy and i.anulado_en is null
                            order by i.registrado_en desc limit 1))
               order by btrim(v.numero)), '[]'::jsonb)
                from public.parque_automotor pa
                join public.vehiculos v on btrim(v.numero) = btrim(pa.numero_interno)
                left join lateral (select r.ruta_id from public.resumen r
                                    where r.vehiculo_id = v.id and r.fecha between v_hoy - 30 and v_hoy and r.ruta_id is not null
                                    order by r.fecha desc, r.created_at desc limit 1) ult on true
                -- hay rutas con el nombre repetido: una sola, o el carro sale dos veces en la lista
                left join lateral (select x.id from public.rutas x where lower(btrim(x.nombre)) = lower(btrim(pa.ruta))
                                    order by x.id limit 1) pr on true
               where pa.estado = 'Activo'),
    -- los conductores ACTIVOS de Gestión Humana, con el nombre de SONAR (el del Resumen). Sin cédula.
    'conductores', (select coalesce(jsonb_agg(jsonb_build_object('k', x.id, 'n', x.nombre) order by x.nombre), '[]'::jsonb)
                      from (select pf.id,
                                   coalesce((select btrim(c.nombre) from public.conductores_sonar c
                                              where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = regexp_replace(pf.cedula, '\D', '', 'g')
                                                and nullif(btrim(c.nombre), '') is not null
                                              order by (c.status = 'ENABLED') desc, c.sincronizado_en desc nulls last limit 1),
                                            btrim(pf.nombre)) nombre
                              from public.perfilsociodemografico pf
                             where pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR') x),
    'rutas', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre) order by nombre), '[]'::jsonb) from public.rutas),
    'hoy_registros', public._porteria_registros(v_hoy, false));
end $function$;

-- ---------------------------------------------------------------------------
-- 3) El conductor por el QR del carnet: solo el nombre
-- ---------------------------------------------------------------------------
create or replace function public.porteria_carnet(p_qr text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  t text := btrim(coalesce(p_qr, ''));
  c record; r record;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  if t = '' or length(t) > 300 then
    return jsonb_build_object('ok', false, 'no_esta', true, 'error', 'Ese código no es el carnet de un conductor. Búscalo por la cédula o en la lista.');
  end if;
  select * into c from public._tport_por_carnet(t);
  if c.o_varios then
    return jsonb_build_object('ok', false, 'varios', true, 'error', 'Hay más de un conductor con ese nombre. Búscalo por la cédula.');
  end if;
  if c.o_ced is not null then
    select * into r from public._porteria_por_cedula(c.o_ced);
  end if;
  if c.o_ced is null or r.nombre is null then
    return jsonb_build_object('ok', false, 'no_esta', true, 'error', 'No reconocimos ese carnet entre los conductores. Búscalo por la cédula o en la lista.');
  end if;
  return jsonb_build_object('ok', true, 'nombre', r.nombre, 'perfil_activo', r.perfil_activo);
end $function$;

-- ---------------------------------------------------------------------------
-- 4) Registrar la salida: con el carnet y SIN abrir el Resumen
-- ---------------------------------------------------------------------------
drop function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision);
create function public.porteria_registrar(p_vehiculo_id bigint, p_cedula text, p_perfil_id bigint, p_ruta_id bigint,
    p_ruta_sugerida_id bigint, p_foto_path text, p_lat double precision default null, p_lon double precision default null,
    p_precision double precision default null, p_carnet text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_vig text; v_movil text; v_ced text; v_como text;
  v_nombre text; v_activo boolean; v_cond bigint; v_ruta text;
  v_dup record; v_ing bigint; k record;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  select nombre into v_vig from public.perfiles where id = v_uid;

  -- el carro: activo en el parque
  select btrim(v.numero) into v_movil
    from public.vehiculos v join public.parque_automotor pa on btrim(pa.numero_interno) = btrim(v.numero)
   where v.id = p_vehiculo_id and pa.estado = 'Activo';
  if v_movil is null then
    return jsonb_build_object('ok', false, 'error', 'Ese carro no está activo en el parque automotor.');
  end if;

  -- el conductor: por el carnet (la base lo vuelve a buscar), por cédula o de la lista (id del perfil).
  -- La cédula nunca vuelve a la pantalla.
  if nullif(btrim(coalesce(p_carnet, '')), '') is not null then
    select * into k from public._tport_por_carnet(p_carnet);
    if k.o_varios or k.o_ced is null then
      return jsonb_build_object('ok', false, 'error', 'No se reconoció el carnet del conductor. Léelo otra vez o búscalo por la cédula.');
    end if;
    v_ced := k.o_ced; v_como := 'CARNET';
  elsif nullif(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'), '') is not null then
    v_ced := regexp_replace(p_cedula, '\D', '', 'g'); v_como := 'CEDULA';
  elsif p_perfil_id is not null then
    select regexp_replace(pf.cedula, '\D', '', 'g') into v_ced from public.perfilsociodemografico pf
     where pf.id = p_perfil_id and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR';
    v_como := 'LISTA';
  end if;
  if v_ced is null then
    return jsonb_build_object('ok', false, 'error', 'Falta el conductor: escanea el carnet, escribe la cédula o elígelo de la lista.');
  end if;
  select c.nombre, c.perfil_activo into v_nombre, v_activo from public._porteria_por_cedula(v_ced) c;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'No encontramos ese conductor entre los conductores.');
  end if;

  select nombre into v_ruta from public.rutas where id = p_ruta_id;
  if v_ruta is null then
    return jsonb_build_object('ok', false, 'error', 'Elige la ruta.');
  end if;

  -- la foto: tiene que estar subida por esta misma cuenta, en su carpeta
  if coalesce(p_foto_path, '') = '' or split_part(p_foto_path, '/', 1) <> v_uid::text
     or not exists (select 1 from storage.objects o where o.bucket_id = 'porteria' and o.name = p_foto_path and o.owner = v_uid) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto del conductor.');
  end if;

  -- doble toque: el mismo carro con el mismo conductor hace menos de 10 min → ya quedó
  select i.id into v_dup from public.porteria_ingresos i
   where i.vehiculo_id = p_vehiculo_id and i.fecha = v_hoy and i.anulado_en is null
     and public._nom_cmp(i.conductor_nombre) = public._nom_cmp(v_nombre)
     and i.registrado_en > now() - interval '10 minutes'
   order by i.registrado_en desc limit 1;
  if v_dup.id is not null then
    return jsonb_build_object('ok', true, 'repetido', true, 'id', v_dup.id,
                              'movil', v_movil, 'conductor', v_nombre, 'ruta', v_ruta, 'perfil_activo', v_activo);
  end if;

  -- el conductor en la tabla de conductores (por nombre de SONAR), como antes; el registro lo guarda
  select id into v_cond from public.conductores where public._nom_cmp(nombre) = public._nom_cmp(v_nombre) order by id limit 1;
  if v_cond is null then
    insert into public.conductores (nombre) values (v_nombre)
      on conflict (nombre) do update set nombre = excluded.nombre returning id into v_cond;
  end if;

  -- 22/12/2026: la portería YA NO abre el Resumen (el usuario: «no tiene que abrir en la hoja de resumen»).
  insert into public.porteria_ingresos (fecha, vehiculo_id, movil, conductor_id, conductor_nombre, identificado_por, perfil_activo,
                                        ruta_id, ruta_sugerida_id, resumen_id, foto_path, lat, lon, precision_m,
                                        vigilante_uid, vigilante_email, vigilante_nombre)
  values (v_hoy, p_vehiculo_id, v_movil, v_cond, v_nombre, v_como, v_activo, p_ruta_id, p_ruta_sugerida_id, null, p_foto_path,
          p_lat, p_lon, p_precision, v_uid, v_email, v_vig)
  returning id into v_ing;

  return jsonb_build_object('ok', true, 'id', v_ing, 'movil', v_movil, 'conductor', v_nombre,
                            'ruta', v_ruta, 'perfil_activo', v_activo, 'identificado_por', v_como);
end $function$;

-- ---------------------------------------------------------------------------
-- 5) Permisos: solo cuentas con sesión (por dentro, _porteria_ok = vigilante o admin con la sesión vigente)
-- ---------------------------------------------------------------------------
revoke all on function public.porteria_carnet(text) from public, anon;
grant execute on function public.porteria_carnet(text) to authenticated;
revoke all on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text) from public, anon;
grant execute on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text) to authenticated;
revoke all on function public.porteria_datos() from public, anon;
grant execute on function public.porteria_datos() to authenticated;

-- comprobación
select jsonb_build_object(
  'carnet_para_anon', has_function_privilege('anon', 'public.porteria_carnet(text)', 'execute'),
  'carnet_para_authenticated', has_function_privilege('authenticated', 'public.porteria_carnet(text)', 'execute'),
  'registrar_para_anon', has_function_privilege('anon', 'public.porteria_registrar(bigint,text,bigint,bigint,bigint,text,double precision,double precision,double precision,text)', 'execute'),
  'registrar_versiones', (select count(*) from pg_proc where proname = 'porteria_registrar'),
  'registrar_abre_resumen', (select prosrc ilike '%insert into public.resumen%' from pg_proc where proname = 'porteria_registrar'),
  'check_carnet', (select pg_get_constraintdef(oid) ilike '%CARNET%' from pg_constraint where conname = 'porteria_ingresos_identificado_por_check'),
  'buses_ruta_parque', (select count(*) from public.parque_automotor pa join public.vehiculos v on btrim(v.numero) = btrim(pa.numero_interno)
                         where pa.estado = 'Activo' and exists (select 1 from public.rutas x where lower(btrim(x.nombre)) = lower(btrim(pa.ruta))))
) as comprobacion;

notify pgrst, 'reload schema';
