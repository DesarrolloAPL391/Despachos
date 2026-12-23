-- 287: Portería: la ENTRADA ya no lleva la foto del conductor; la SALIDA (los carros del taller) sí.
--
-- Lo que pidió el usuario (23/12/2026, después de publicar la v441):
--   «quitar la foto del conductor en la entrada en portería, eso no debe de ir».
--
-- Qué cambia:
--   1. porteria_ingresos.foto_path ya no es obligatoria: solo la ENTRADA puede ir sin foto (check porteria_ingresos_foto_check).
--   2. porteria_registrar: la ENTRADA sin foto se registra. Si la manda (la app de la v441 y antes la piden en la entrada),
--      se revisa como siempre.
--   3. porteria_datos: 'v' 287 (la app sabe que la entrada ya no pide la foto).
--
-- Todo UPDATE/DELETE lleva WHERE (safeupdate, sql/282). Nada nuevo para anon.

-- ==== BLOQUE 1: la foto ya no es obligatoria en la ENTRADA
set lock_timeout = '5s';
alter table public.porteria_ingresos alter column foto_path drop not null;
do $do$ begin
  if not exists (select 1 from pg_constraint where conname = 'porteria_ingresos_foto_check') then
    alter table public.porteria_ingresos add constraint porteria_ingresos_foto_check
      check (foto_path is not null or coalesce(sentido, '') = 'ENTRADA');   -- coalesce: sin sentido (la app de antes) lleva foto
  end if;
end $do$;
comment on column public.porteria_ingresos.foto_path is 'Foto del conductor en el bucket porteria. La SALIDA la lleva; la ENTRADA no (sql/287).';

-- ==== BLOQUE 2: registrar (la ENTRADA sin foto)
create or replace function public.porteria_registrar(
  p_vehiculo_id bigint, p_cedula text, p_perfil_id bigint, p_ruta_id bigint, p_ruta_sugerida_id bigint, p_foto_path text,
  p_lat double precision default null, p_lon double precision default null, p_precision double precision default null,
  p_carnet text default null, p_sentido text default null, p_km bigint default null, p_relato text default null,
  p_confirmar boolean default false, p_motivo text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_vig text; v_movil text; v_placa text; v_ced text; v_como text;
  v_nombre text; v_activo boolean; v_cond bigint; v_ruta text; v_ruta_id bigint;
  v_dup record; v_ing bigint; k record;
  v_sent text; v_mot text; v_rel text; v_info jsonb; v_caso bigint; v_taller jsonb := null; v_firma jsonb;
  v_n int := 0; v_ult timestamptz; v_ev timestamptz; v_ev2 timestamptz; v_fuente text; v_desde timestamptz;
  v_sin boolean; v_etapa text; v_ids bigint[]; v_entro jsonb;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  -- la app de antes (v437) no manda el sentido: hace lo de siempre y no toca los casos del taller
  if p_sentido is not null then
    v_sent := upper(btrim(p_sentido));
    if v_sent not in ('ENTRADA', 'SALIDA') then
      return jsonb_build_object('ok', false, 'error', 'Elige si el carro entra o sale.');
    end if;
  end if;
  -- a qué entra (sql/285). La app de la v438/v439 no lo manda: su entrada era al taller.
  if v_sent = 'ENTRADA' then
    v_mot := coalesce(upper(btrim(nullif(p_motivo, ''))), 'TALLER');
    if v_mot not in ('TALLER', 'GUARDAR', 'CAPACITACION', 'SENSORES') then
      return jsonb_build_object('ok', false, 'error', 'Elige a qué entra el carro.');
    end if;
  end if;
  select nombre into v_vig from public.perfiles where id = v_uid;

  -- el carro: activo en el parque
  select btrim(v.numero), coalesce(nullif(btrim(pa.placa), ''), v.placa) into v_movil, v_placa
    from public.vehiculos v join public.parque_automotor pa on btrim(pa.numero_interno) = btrim(v.numero)
   where v.id = p_vehiculo_id and pa.estado = 'Activo'
   limit 1;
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

  -- la ruta: la pide la SALIDA (y los registros de antes); la ENTRADA no
  select id, nombre into v_ruta_id, v_ruta from public.rutas where id = p_ruta_id;
  if v_ruta is null and coalesce(v_sent, 'SALIDA') = 'SALIDA' then
    return jsonb_build_object('ok', false, 'error', 'Elige la ruta.');
  end if;

  if p_km is not null and (p_km < 1 or p_km > 2000000) then
    return jsonb_build_object('ok', false, 'error', 'Revisa el kilometraje.');
  end if;
  v_rel := nullif(regexp_replace(btrim(coalesce(p_relato, '')), '\s+', ' ', 'g'), '');
  if length(v_rel) > 1000 then
    return jsonb_build_object('ok', false, 'error', 'Lo que le pasa al carro es muy largo (máximo 1.000 letras).');
  end if;

  -- la foto del conductor: la lleva la SALIDA (y los registros de antes, sin sentido); la ENTRADA no (sql/287: «eso no debe
  -- de ir»). Si viene (la app de antes la manda también en la entrada), tiene que estar subida por esta misma cuenta, en su carpeta.
  if coalesce(p_foto_path, '') = '' then
    if v_sent is distinct from 'ENTRADA' then
      return jsonb_build_object('ok', false, 'error', 'Falta la foto del conductor.');
    end if;
  elsif split_part(p_foto_path, '/', 1) <> v_uid::text
     or not exists (select 1 from storage.objects o where o.bucket_id = 'porteria' and o.name = p_foto_path and o.owner = v_uid) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto del conductor.');
  end if;

  -- doble toque: el mismo carro con el mismo conductor y el mismo sentido hace menos de 10 min → ya quedó
  -- (si después de ese hay otro registro del carro —entró, salió y vuelve a entrar— no es repetido; sql/285)
  select i.id, i.taller, i.motivo, i.registrado_en into v_dup from public.porteria_ingresos i
   where i.vehiculo_id = p_vehiculo_id and i.fecha = v_hoy and i.anulado_en is null
     and coalesce(i.sentido, 'SALIDA') = coalesce(v_sent, 'SALIDA')
     and public._nom_cmp(i.conductor_nombre) = public._nom_cmp(v_nombre)
     and i.registrado_en > now() - interval '10 minutes'
     and not exists (select 1 from public.porteria_ingresos x
                      where x.vehiculo_id = i.vehiculo_id and x.anulado_en is null and (x.registrado_en, x.id) > (i.registrado_en, i.id))
   order by i.registrado_en desc limit 1;
  if v_dup.id is not null then
    -- la misma entrada con otro motivo: que anule la primera (si no, quedan dos entradas del mismo carro)
    if v_sent = 'ENTRADA' and coalesce(v_dup.motivo, 'TALLER') <> v_mot then
      return jsonb_build_object('ok', false, 'error',
        format('Ya registraste la entrada de este carro hace %s min con otro motivo. Si te equivocaste, anúlala en la lista de hoy y regístrala otra vez.',
               greatest(1, floor(extract(epoch from now() - v_dup.registrado_en) / 60))::int));
    end if;
    return jsonb_build_object('ok', true, 'repetido', true, 'id', v_dup.id, 'sentido', v_sent, 'motivo', v_dup.motivo,
                              'taller', v_dup.taller, 'movil', v_movil, 'conductor', v_nombre, 'ruta', v_ruta, 'perfil_activo', v_activo);
  end if;

  -- sql/286: solo los carros del taller llevan SALIDA. Los que entran a guardar, a capacitación o por sensores solo
  -- llevan la entrada (el usuario, 23/12: «esos tienen registro de entrada pero no salida»).
  if v_sent = 'SALIDA' and not public._port_es_taller(v_movil) then
    return jsonb_build_object('ok', false, 'no_taller', true, 'movil', v_movil,
      'error', format('El carro %s no está en el taller: la salida solo se registra para los carros que entraron «🔧 Al taller». '
                      'Los que entran a guardar, a capacitación o por sensores solo llevan la entrada.', v_movil));
  end if;

  if v_sent is not null then
    perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || v_movil));   -- = tport_llegada
    v_info := public._port_gps_info(v_movil);
    if v_sent = 'ENTRADA' then
      select max(c.llegada_en), count(*) into v_ult, v_n from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
      if v_n > 0 and v_ult < now() - interval '6 hours' then
        -- figuraba en el taller de antes: ¿hay cómo saber que salió? el GPS lo vio salir, o lo despacharon a una ruta
        select min(p.en) into v_ev from public.porteria_gps_pasos p
         where p.movil = v_movil and p.sentido = 'SALIDA' and p.en > v_ult;
        if v_ev is not null then v_fuente := 'GPS'; end if;
        select min(d.despachado_en) into v_ev2 from public.despachos d
         where d.vehiculo_id = p_vehiculo_id and d.fecha >= (v_ult at time zone 'America/Bogota')::date
           and d.despachado_en > v_ult and d.sonar_regid is not null and d.estado is null;
        if v_ev2 is not null and (v_ev is null or v_ev2 < v_ev) then v_ev := v_ev2; v_fuente := 'DESPACHO'; end if;
        if v_ev is null and not coalesce(p_confirmar, false) then
          select min(c.llegada_en) into v_desde from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
          return jsonb_build_object('ok', false, 'confirmar', true, 'movil', v_movil, 'desde', v_desde,
            'error', format('El carro %s figura en el taller desde el %s y no hay registro de que haya salido. '
                            'Si de verdad está entrando, confirma: ese caso se cierra como «salió sin registro»%s.',
                            v_movil, to_char(v_desde at time zone 'America/Bogota', 'DD/MM "a las" FMHH12:MI ')
                                     || case when extract(hour from v_desde at time zone 'America/Bogota') < 12 then 'a. m.' else 'p. m.' end,
                            case when v_mot = 'TALLER' then ' y se abre uno nuevo' else '' end));
        end if;
        v_fuente := coalesce(v_fuente, 'VIGILANTE');
      end if;
    end if;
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
                                        vigilante_uid, vigilante_email, vigilante_nombre, sentido, gps, km, relato, motivo)
  values (v_hoy, p_vehiculo_id, v_movil, v_cond, v_nombre, v_como, v_activo, v_ruta_id, p_ruta_sugerida_id, null, nullif(p_foto_path, ''),
          p_lat, p_lon, p_precision, v_uid, v_email, v_vig, v_sent, v_info, p_km, v_rel, v_mot)
  returning id into v_ing;

  if v_sent is not null then
    v_firma := public._tcaso_firma() || jsonb_build_object('vigilante', true, 'registro', v_ing, 'conductor_por', v_como);
  end if;

  if v_sent = 'ENTRADA' then
    if v_n > 0 and v_ult >= now() - interval '6 hours' then
      select c.id into v_caso from public.taller_casos c where c.movil = v_movil and c.salida_en is null
       order by c.llegada_en desc, c.id desc limit 1;
      if v_mot = 'TALLER' then
        -- es la misma llegada: la hoja o el taller ya lo tienen
        v_taller := jsonb_build_object('caso', v_caso, 'ya_estaba', true, 'desde', v_ult);
      else
        -- entra a otra cosa pero figura en el taller hace poco: el caso se queda (lo decide el taller) y se avisa
        v_taller := jsonb_build_object('motivo', v_mot, 'en_taller', true, 'caso', v_caso, 'desde', v_ult);
        v_caso := null;
      end if;
    else
      if v_n > 0 then
        update public.taller_casos c
           set salida_en = greatest(c.llegada_en, coalesce(v_ev, now())),
               salida = (v_firma - 'conductor_por') || jsonb_build_object('sin_registro', true, 'fuente', v_fuente,
                          'sin_gestion', c.listo is null, 'etapa', public._tcaso_etapa(c)),
               salida_obs = case v_fuente when 'GPS' then 'Salió sin registro de portería: el GPS lo vio salir.'
                                          when 'DESPACHO' then 'Salió sin registro de portería: lo despacharon a una ruta.'
                                          else 'Salió sin registro de portería: el vigilante registró que entró otra vez.' end,
               actualizado_en = now()
         where c.movil = v_movil and c.salida_en is null;
        get diagnostics v_n = row_count;
      end if;
      if v_mot = 'TALLER' then
        insert into public.taller_casos (origen, movil, placa, conductor, conductor_cedula, km, relato, fotos, llegada_en, llegada)
        values ('PORTERIA', v_movil, v_placa, v_nombre, v_ced, p_km, v_rel, 0, now(), v_firma)
        returning id into v_caso;
        v_taller := jsonb_build_object('caso', v_caso, 'nuevo', true, 'cerrados', v_n, 'fuente', v_fuente, 'salio_en', v_ev);
      else
        -- 🅿️🎓📡 no va al taller (sql/285): no abre caso
        v_taller := jsonb_build_object('motivo', v_mot, 'cerrados', v_n, 'fuente', v_fuente, 'salio_en', v_ev);
      end if;
    end if;
    update public.porteria_ingresos set caso_id = v_caso, taller = v_taller where id = v_ing;

  elsif v_sent = 'SALIDA' then
    -- sale: se cierran TODOS los casos abiertos del carro, aunque el taller no lo haya gestionado
    select min(c.llegada_en), count(*), bool_or(c.listo is null), array_agg(c.id order by c.llegada_en, c.id)
      into v_desde, v_n, v_sin, v_ids
      from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
    if v_n > 0 then
      select public._tcaso_etapa(c) into v_etapa from public.taller_casos c where c.id = v_ids[1];
      update public.taller_casos c
         set salida_en = now(), salida_conductor = v_nombre, salida_cedula = v_ced,
             salida_km = case when p_km is not null and p_km >= coalesce(c.km, 0) then p_km end,
             salida = v_firma || jsonb_build_object('sin_gestion', c.listo is null, 'etapa', public._tcaso_etapa(c)),
             actualizado_en = now()
       where c.movil = v_movil and c.salida_en is null;
      v_taller := jsonb_build_object('casos', v_n, 'ids', to_jsonb(v_ids), 'desde', v_desde, 'hasta', now(),
                                     'sin_gestion', v_sin, 'etapa', v_etapa);
      v_caso := v_ids[1];
    else
      -- ya no tenía el caso abierto (lo cerró el taller o administración hace poco): a qué había entrado y el GPS
      select case when x.sentido = 'ENTRADA' then jsonb_build_object('motivo', coalesce(x.motivo, 'TALLER'), 'en', x.registrado_en) end
        into v_entro
        from (select i.sentido, i.motivo, i.registrado_en from public.porteria_ingresos i
               where i.vehiculo_id = p_vehiculo_id and i.id <> v_ing and i.anulado_en is null and i.sentido is not null
                 and i.registrado_en > now() - interval '7 days'
               order by i.registrado_en desc, i.id desc limit 1) x;
      -- y lo que diga el GPS (desde cuándo lo veía adentro)
      v_taller := jsonb_build_object('casos', 0, 'entro', v_entro,
                                     'gps_desde', case when (v_info->'gps'->>'adentro')::boolean then v_info->'gps'->'desde' end);
    end if;
    update public.porteria_ingresos set caso_id = v_caso, taller = v_taller where id = v_ing;
  end if;

  return jsonb_build_object('ok', true, 'id', v_ing, 'sentido', v_sent, 'motivo', v_mot, 'movil', v_movil, 'conductor', v_nombre,
                            'ruta', v_ruta, 'perfil_activo', v_activo, 'identificado_por', v_como,
                            'taller', v_taller, 'gps', v_info);
end $function$;
revoke all on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text, text, bigint, text, boolean, text) from public, anon;
grant execute on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text, text, bigint, text, boolean, text) to authenticated;

-- ==== BLOQUE 3: la pantalla (v 287)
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
  return jsonb_build_object('ok', true, 'v', 287, 'hoy', v_hoy,
    'ahora', to_char(now() at time zone 'America/Bogota', 'HH24:MI'),
    -- los carros ACTIVOS del parque, con la ruta del parque (o la del último Resumen), su último registro de hoy
    -- y si están en el taller
    'buses', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', v.id, 'numero', btrim(v.numero), 'placa', coalesce(nullif(btrim(pa.placa), ''), v.placa),
                 'ruta_id', coalesce(pr.id, ult.ruta_id),
                 'ruta_de', case when pr.id is not null then 'PARQUE' when ult.ruta_id is not null then 'RESUMEN' end,
                 'ruta_parque', nullif(btrim(pa.ruta), ''),
                 'salio', (select jsonb_build_object('hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'),
                                                     'conductor', i.conductor_nombre, 'sentido', i.sentido, 'motivo', i.motivo)
                             from public.porteria_ingresos i
                            where i.vehiculo_id = v.id and i.fecha = v_hoy and i.anulado_en is null
                            order by i.registrado_en desc, i.id desc limit 1),
                 'en_taller', (select min(c.llegada_en) from public.taller_casos c where c.movil = btrim(v.numero) and c.salida_en is null))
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
    'hoy_registros', public._porteria_registros(v_hoy, false),
    -- 🔧 los carros que hay en el taller (sql/283)
    'taller', public._porteria_taller(),
    -- 📍 lo que ve el GPS: cuántos adentro, cuáles no tienen caso en el taller ni registro de entrada desde que el GPS los
    -- ve adentro (20 min de margen: el vigilante lo registra en la puerta, antes de que entre),
    -- y los pasos de hoy sin registro (las salidas solo de los que estaban en el taller; sql/286)
    'gps', (select jsonb_build_object('iniciado', (select iniciado_en from public.porteria_gps_config where id),
                     'adentro', count(distinct y.movil),
                     'sin_caso', coalesce(jsonb_agg(distinct jsonb_build_object('movil', y.movil, 'desde', y.desde)) filter (where not y.con_caso), '[]'::jsonb))
              from (select g.movil, g.desde,
                           exists (select 1 from public.taller_casos c where c.movil = g.movil and c.salida_en is null)
                             or exists (select 1 from public.porteria_ingresos i
                                         where i.movil = g.movil and i.anulado_en is null and i.sentido = 'ENTRADA'
                                           and i.registrado_en >= coalesce(g.desde, now() - interval '3 days') - interval '20 minutes') as con_caso
                      from public.porteria_gps_estado g
                     where g.adentro and g.movil is not null and g.ult_gps > now() - interval '3 days'
                       and exists (select 1 from public.parque_automotor pa where btrim(pa.numero_interno) = g.movil and pa.estado = 'Activo')) y),
    'pasos', (select coalesce(jsonb_agg(p.v order by p.v->>'en' desc), '[]'::jsonb)
                from jsonb_array_elements(public._porteria_pasos(v_hoy)) as p(v)
               where p.v->'registro' = 'null'::jsonb and (p.v->>'sentido' = 'ENTRADA' or (p.v->>'taller')::boolean)));
end $function$;

notify pgrst, 'reload schema';

-- ==== COMPROBACIÓN (solo lee)
-- select sentido, count(*) filter (where foto_path is null) sin_foto, count(*) from public.porteria_ingresos group by 1;
