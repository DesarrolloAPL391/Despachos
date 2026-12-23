-- 285: No todo lo que entra al patio va al taller: el vigilante dice A QUÉ ENTRA el carro.
--
-- Lo que pidió el usuario (23/12/2026):
--   «en este momento solo debe de quedar 5542 en portería para el ingreso de diagnóstico de taller»
--   «es para que a taller le quede solo ese carro en este momento que fue para taller, no todos van a taller, van a guardar
--   y así sucesivamente, o a capacitación, eso es importante».
--   Decisiones: (1) SOLO el vigilante abre el caso del taller: al marcar «Entra» escoge a qué entra y solo «🔧 Al taller»
--   abre el caso. (2) Los motivos: 🔧 Al taller, 🅿️ Guardar, 🎓 Capacitación, 📡 Sensores («pon sensores»).
--
-- Lo que se encontró: la hoja del taller (AppSheet) no dice a qué entra cada carro (todos «PENDIENTE DIAGNOSTICO», sin
-- relato), y desde sql/271 cada ingreso de la hoja abría un caso: el 23/12 a las 10 a. m. había 15 casos abiertos
-- (14 carros) y en el taller solo estaba el 5542. Ya se limpió (a mano, el 23/12, con el pedido del usuario): 13 casos de
-- la hoja sin nada anotado se cerraron como «no era para el taller» (salida->>'no_era_taller') y el 8189 (listo desde el
-- 22/12) como salida de administración; el registro de las 8:44 del 5542 quedó como su ENTRADA (caso 33).
--
-- Qué cambia:
--   1. Cada ENTRADA dice a qué entra (motivo): TALLER | GUARDAR | CAPACITACION | SENSORES. Solo TALLER abre (o junta) el
--      caso del taller. Las otras quedan como registro de portería y no le llegan al taller. Si el carro figuraba en el
--      taller de antes (más de 6 h) se cierra ese caso viejo igual que antes (con la confirmación del vigilante si no hay
--      cómo saber que salió). La app de la v438/v439 no manda el motivo: su ENTRADA sigue siendo al taller, como antes.
--   2. La SALIDA de un carro que no estaba en el taller dice a qué había entrado y desde cuándo.
--   3. La hoja del taller YA NO abre casos (taller_casos_config.hoja_crea = false): sus ingresos siguen en la 📒 Bitácora
--      y se pegan al caso del mismo carro (±6 h o el que esté abierto) si el vigilante lo mandó al taller.
--   4. porteria_datos trae 'patio': los carros que entraron a guardar, a capacitación o por sensores y no han salido
--      (3 días), y el GPS ya no los cuenta como «adentro sin estar en la bitácora».
--   5. Los Casos del taller no muestran los cerrados como «no era para el taller»; el mapa del taller dice a qué entró
--      cada carro que el GPS ve adentro.
--
-- Todo UPDATE/DELETE lleva WHERE (safeupdate, sql/282). Las funciones nuevas: solo authenticated (nunca anon).

-- ==== BLOQUE 1: columnas
set lock_timeout = '5s';
alter table public.porteria_ingresos add column if not exists motivo text;
do $do$ begin
  if not exists (select 1 from pg_constraint where conname = 'porteria_ingresos_motivo_check') then
    alter table public.porteria_ingresos add constraint porteria_ingresos_motivo_check
      check (motivo is null or (sentido = 'ENTRADA' and motivo in ('TALLER', 'GUARDAR', 'CAPACITACION', 'SENSORES')));
  end if;
end $do$;
comment on column public.porteria_ingresos.motivo is 'A qué entra el carro (sql/285): TALLER abre el caso del taller; GUARDAR, CAPACITACION y SENSORES no.';
-- las entradas de la v438/v439 abrían el caso del taller: eran al taller
update public.porteria_ingresos set motivo = 'TALLER' where sentido = 'ENTRADA' and motivo is null;

alter table public.taller_casos_config add column if not exists hoja_crea boolean not null default false;
comment on column public.taller_casos_config.hoja_crea is 'true = cada ingreso de la hoja del taller abre un caso (sql/271). false (sql/285) = solo se pega al caso que abrió el vigilante.';

-- ==== BLOQUE 2: registrar ENTRADA (con el motivo) o SALIDA
drop function if exists public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text, text, bigint, text, boolean);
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

  -- la foto: tiene que estar subida por esta misma cuenta, en su carpeta
  if coalesce(p_foto_path, '') = '' or split_part(p_foto_path, '/', 1) <> v_uid::text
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
  values (v_hoy, p_vehiculo_id, v_movil, v_cond, v_nombre, v_como, v_activo, v_ruta_id, p_ruta_sugerida_id, null, p_foto_path,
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
      -- no estaba en el taller: a qué había entrado (su último registro, si fue una entrada de los últimos 7 días)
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

-- ==== BLOQUE 3: lo que la pantalla muestra
-- el carro elegido: su último registro trae también a qué entró
create or replace function public._port_gps_info(p_movil text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare
  g jsonb := public._port_gps_bus(p_movil);
  v_z text := g->>'zona'; v_min int := nullif(g->>'min', '')::int;
  v_ps text := g->'paso'->>'sentido'; v_pe timestamptz := nullif(g->'paso'->>'en', '')::timestamptz;
  v_s text; v_por text; v_alerta text; t record; u record;
begin
  -- el caso abierto más viejo del carro (desde cuándo está en el taller) y cuántos hay
  select x.id, x.llegada_en, x.origen, x.etapa, x.n, x.listo into t
    from (select c.id, c.llegada_en, c.origen, public._tcaso_etapa(c) as etapa, count(*) over () as n, c.listo is not null as listo
            from public.taller_casos c where c.movil = btrim(p_movil) and c.salida_en is null
           order by c.llegada_en, c.id limit 1) x;
  -- el último registro de portería del carro (con sentido)
  select i.sentido, i.registrado_en, i.motivo into u from public.porteria_ingresos i
   where i.movil = btrim(p_movil) and i.anulado_en is null and i.sentido is not null
   order by i.registrado_en desc, i.id desc limit 1;

  if v_pe > now() - interval '30 minutes' and not exists (
       select 1 from public.porteria_ingresos i where i.movil = btrim(p_movil) and i.anulado_en is null
          and i.sentido = v_ps and i.registrado_en >= v_pe - interval '30 minutes') then
    v_s := v_ps; v_por := 'GPS';            -- el GPS lo acaba de ver pasar por la puerta y nadie lo ha registrado
  elsif v_z = 'ADENTRO' then v_s := 'SALIDA'; v_por := 'GPS';
  elsif v_z in ('PUERTA', 'AFUERA') and v_min <= 180 then v_s := 'ENTRADA'; v_por := 'GPS';
  elsif v_z = 'LEJOS' and v_min <= 30 then v_s := 'ENTRADA'; v_por := 'GPS'; v_alerta := 'LEJOS';
  elsif t.id is not null then v_s := 'SALIDA'; v_por := 'TALLER';
  elsif u.sentido = 'ENTRADA' then v_s := 'SALIDA'; v_por := 'PORTERIA';
  else v_s := 'ENTRADA'; v_por := null;
  end if;
  -- figura en el taller pero el GPS lo ve lejos hace poco: el caso se quedó abierto (salió sin registro)
  if v_alerta is null and t.id is not null and v_z in ('AFUERA', 'LEJOS') and v_min <= 30 then v_alerta := 'CASO_AFUERA'; end if;

  return jsonb_build_object('gps', g, 'sugerido', v_s, 'por', v_por, 'alerta', v_alerta,
    'taller', case when t.id is not null then jsonb_build_object('id', t.id, 'desde', t.llegada_en, 'origen', t.origen,
                'etapa', t.etapa, 'casos', t.n, 'listo', t.listo) end,
    'ult', case when u.sentido is not null then jsonb_build_object('sentido', u.sentido, 'en', u.registrado_en,
                'motivo', case when u.sentido = 'ENTRADA' then coalesce(u.motivo, 'TALLER') end) end);
end $function$;
revoke all on function public._port_gps_info(text) from public, anon, authenticated;

create or replace function public._porteria_registros(p_fecha date, p_completo boolean)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id, 'hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'), 'en', i.registrado_en,
           'movil', i.movil, 'conductor', i.conductor_nombre, 'ruta', ru.nombre, 'perfil_activo', i.perfil_activo,
           'identificado_por', i.identificado_por, 'vigilante', coalesce(i.vigilante_nombre, i.vigilante_email),
           'mio', i.vigilante_uid = auth.uid(),
           'anulado', i.anulado_en is not null, 'anulado_motivo', i.anulado_motivo,
           'resumen_estado', r.estado, 'viajes', r.viajes,
           'sentido', i.sentido, 'motivo', i.motivo, 'caso_id', i.caso_id, 'taller', i.taller,
           'gps_sug', i.gps->>'sugerido', 'gps_por', i.gps->>'por', 'gps_alerta', i.gps->>'alerta',
           'gps_zona', i.gps->'gps'->>'zona', 'gps_dist', i.gps->'gps'->'dist',
           'gps_paso', (select jsonb_build_object('sentido', p.sentido, 'en', p.en,
                                                  'hora', to_char(p.en at time zone 'America/Bogota', 'HH24:MI'))
                          from public.porteria_gps_pasos p
                         where p.movil = i.movil and p.en between i.registrado_en - interval '60 minutes' and i.registrado_en + interval '60 minutes'
                         order by (p.sentido = coalesce(i.sentido, 'SALIDA')) desc, abs(extract(epoch from p.en - i.registrado_en)) limit 1))
           || case when p_completo then jsonb_build_object(
                'foto_path', i.foto_path, 'lat', i.lat, 'lon', i.lon, 'precision_m', round(i.precision_m),
                'ruta_sugerida', rs.nombre, 'cambio_ruta', i.ruta_sugerida_id is distinct from i.ruta_id and i.sentido is distinct from 'ENTRADA',
                'resumen_id', i.resumen_id, 'anulado_por', i.anulado_por,
                'conductor_resumen', kr.nombre, 'cambio_conductor', r.conductor_id is distinct from i.conductor_id,
                'km', i.km, 'relato', i.relato, 'gps_min', i.gps->'gps'->'min')
              else '{}'::jsonb end
           order by i.registrado_en desc), '[]'::jsonb)
    from public.porteria_ingresos i
    left join public.rutas ru on ru.id = i.ruta_id
    left join public.rutas rs on rs.id = i.ruta_sugerida_id
    left join public.resumen r on r.id = i.resumen_id
    left join public.conductores kr on kr.id = r.conductor_id
   where i.fecha = p_fecha;
$function$;
revoke all on function public._porteria_registros(date, boolean) from public, anon, authenticated;

-- Los carros que entraron a guardar, a capacitación o por sensores y todavía no han salido (su último registro de los
-- últimos 3 días es esa entrada y no tienen caso abierto en el taller)
create or replace function public._porteria_patio()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('movil', x.movil, 'vehiculo_id', x.vehiculo_id, 'motivo', x.motivo,
           'desde', x.registrado_en, 'conductor', x.conductor_nombre, 'gps', public._port_gps_bus(x.movil)) order by x.registrado_en), '[]'::jsonb)
    from (select distinct on (i.movil) i.movil, i.vehiculo_id, i.sentido, i.motivo, i.registrado_en, i.conductor_nombre
            from public.porteria_ingresos i
           where i.anulado_en is null and i.sentido is not null and i.registrado_en > now() - interval '3 days'
           order by i.movil, i.registrado_en desc, i.id desc) x
   where x.sentido = 'ENTRADA' and coalesce(x.motivo, 'TALLER') <> 'TALLER'
     and not exists (select 1 from public.taller_casos c where c.movil = x.movil and c.salida_en is null);
$function$;
revoke all on function public._porteria_patio() from public, anon, authenticated;

create or replace function public.porteria_datos()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_patio jsonb;
  v_pm text[];
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  v_patio := public._porteria_patio();
  select coalesce(array_agg(p.v->>'movil'), '{}') into v_pm from jsonb_array_elements(v_patio) as p(v);
  return jsonb_build_object('ok', true, 'v', 285, 'hoy', v_hoy,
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
    -- 🅿️🎓📡 los que entraron a otra cosa y no han salido (sql/285)
    'patio', v_patio,
    -- 📍 lo que ve el GPS: cuántos adentro (y cuáles no están en la bitácora ni entraron a otra cosa) y los pasos de hoy sin registro
    'gps', (select jsonb_build_object('iniciado', (select iniciado_en from public.porteria_gps_config where id),
                     'adentro', count(distinct y.movil),
                     'sin_caso', coalesce(jsonb_agg(distinct jsonb_build_object('movil', y.movil, 'desde', y.desde)) filter (where not y.con_caso), '[]'::jsonb))
              from (select g.movil, g.desde,
                           exists (select 1 from public.taller_casos c where c.movil = g.movil and c.salida_en is null)
                             or g.movil = any(v_pm) as con_caso
                      from public.porteria_gps_estado g
                     where g.adentro and g.movil is not null and g.ult_gps > now() - interval '3 days'
                       and exists (select 1 from public.parque_automotor pa where btrim(pa.numero_interno) = g.movil and pa.estado = 'Activo')) y),
    'pasos', (select coalesce(jsonb_agg(p.v order by p.v->>'en' desc), '[]'::jsonb)
                from jsonb_array_elements(public._porteria_pasos(v_hoy)) as p(v) where p.v->'registro' = 'null'::jsonb));
end $function$;

-- ==== BLOQUE 4: la hoja del taller ya no abre casos: solo se pega al caso que abrió el vigilante (o el taller en el ERP)
create or replace function public._tcaso_desde_hoja()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_desde date; v_crea boolean; r record; v_ing timestamptz; v_id bigint;
  n_new int := 0; n_enl int := 0; n_act int := 0;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  select desde_hoja, hoja_crea into v_desde, v_crea from public.taller_casos_config where id;
  if v_desde is null then return jsonb_build_object('nuevos', 0, 'enlazados', 0, 'actualizados', 0); end if;
  perform pg_advisory_xact_lock(hashtext('taller_casos_desde_hoja'));

  update public.taller_casos c
     set movil = nullif(btrim(b.movil), ''), placa = nullif(btrim(b.placa), ''), conductor = nullif(btrim(b.conductor), ''),
         km = b.kilometraje, relato = b.version_conductor,
         llegada_en = (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota',
         fotos = case when jsonb_typeof(b.adjuntos->'fotos') = 'array' then jsonb_array_length(b.adjuntos->'fotos') else 0 end,
         actualizado_en = now()
    from public.bitacora_taller b
   where c.origen = 'HOJA' and b.key = c.bit_key and b.en_hoja
     and (c.movil, c.placa, c.conductor, c.km, c.relato, c.llegada_en) is distinct from
         (nullif(btrim(b.movil), ''), nullif(btrim(b.placa), ''), nullif(btrim(b.conductor), ''), b.kilometraje, b.version_conductor,
          (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota');
  get diagnostics n_act = row_count;

  -- sin crear casos, los ingresos que no se pegan a ninguno se vuelven a mirar: solo los de los últimos 2 días
  for r in select b.* from public.bitacora_taller b
            where b.en_hoja and b.fecha >= case when coalesce(v_crea, false) then v_desde else greatest(v_desde, v_hoy - 2) end
              and not exists (select 1 from public.taller_casos c where c.bit_key = b.key)
            order by b.fecha, b.hora_ingreso, b.key
            limit 500 loop
    v_ing := (r.fecha + coalesce(r.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota';
    v_id := null;
    select c.id into v_id from public.taller_casos c
     where c.origen in ('ERP', 'PORTERIA') and c.bit_key is null and c.movil = nullif(btrim(r.movil), '')
       and (abs(extract(epoch from c.llegada_en - v_ing)) <= 6 * 3600
            or (c.salida_en is null and c.llegada_en <= v_ing + interval '6 hours'))
     order by abs(extract(epoch from c.llegada_en - v_ing)), (c.salida_en is null) desc, c.id desc limit 1;
    if v_id is not null then
      update public.taller_casos set bit_key = r.key, actualizado_en = now() where id = v_id;
      n_enl := n_enl + 1;
    elsif coalesce(v_crea, false) then
      insert into public.taller_casos (origen, bit_key, movil, placa, conductor, km, relato, fotos, llegada_en, llegada)
      values ('HOJA', r.key, nullif(btrim(r.movil), ''), nullif(btrim(r.placa), ''), nullif(btrim(r.conductor), ''),
              r.kilometraje, r.version_conductor,
              case when jsonb_typeof(r.adjuntos->'fotos') = 'array' then jsonb_array_length(r.adjuntos->'fotos') else 0 end,
              v_ing, jsonb_build_object('nombre', 'Hoja del taller', 'en', r.registrado_en))
      on conflict (bit_key) do nothing;
      n_new := n_new + 1;
    end if;
  end loop;
  return jsonb_build_object('nuevos', n_new, 'enlazados', n_enl, 'actualizados', n_act);
end $function$;

-- Los Casos del taller: sin los que se cerraron como «no era para el taller» (entraron a guardar, a capacitación…)
create or replace function public.taller_casos_tablero(p_desde date DEFAULT NULL::date, p_hasta date DEFAULT NULL::date)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_d date := coalesce(p_desde, v_hoy - 6);
  v_h date := coalesce(p_hasta, v_hoy);
  v_sync jsonb; v_cfg public.taller_casos_config;
begin
  if not (select public._tcaso_puede()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para los casos del taller.');
  end if;
  if v_h < v_d or v_h - v_d > 400 then
    return jsonb_build_object('ok', false, 'error', 'Periodo inválido (máximo 400 días).');
  end if;
  v_sync := public._tcaso_desde_hoja();
  select * into v_cfg from public.taller_casos_config where id;
  return jsonb_build_object(
    'ok', true, 'hoy', v_hoy, 'desde', v_d, 'hasta', v_h, 'desde_hoja', v_cfg.desde_hoja, 'hoja_crea', v_cfg.hoja_crea,
    'sync', v_sync, 'puede', true,
    'hoja', (select jsonb_build_object('procesado_en', max(cargado_en)) from public.bitacora_taller),
    'casos', (select coalesce(jsonb_agg(public._tcaso_json(c) order by c.llegada_en desc, c.id desc), '[]'::jsonb)
                from public.taller_casos c
               where (c.salida_en is null or (c.salida_en at time zone 'America/Bogota')::date between v_d and v_h)
                 and (c.salida->>'no_era_taller') is distinct from 'true'),
    'catalogo', jsonb_build_object(
      'proveedores', (select coalesce(jsonb_agg(jsonb_build_object('p', p, 'nit', nit) order by p), '[]'::jsonb)
                        from (select max(upper(btrim(proveedor))) as p, max(nit) as nit
                                from (select proveedor, nit_proveedor as nit from public.bitacora_taller where proveedor is not null and en_hoja
                                      union all
                                      select proveedor, nit from public.taller_casos where proveedor is not null) z
                               group by upper(btrim(proveedor))) y),
      'mecanicos', (select coalesce(jsonb_agg(m order by m), '[]'::jsonb)
                      from (select distinct ot_mecanico as m from public.taller_casos where ot_mecanico is not null) z),
      'buses', (select coalesce(jsonb_agg(jsonb_build_array(numero_interno, placa) order by length(numero_interno), numero_interno), '[]'::jsonb)
                  from public.parque_automotor where numero_interno is not null and coalesce(estado, 'Activo') <> 'Desvinculado')));
end $function$;

-- ==== BLOQUE 5: el mapa del taller dice a qué entró cada carro que el GPS ve adentro (sql/284)
create or replace function public.taller_mapa()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_rol text;
  k public.porteria_gps_config;
  v jsonb;
begin
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'La sesión no está vigente.');
  end if;
  select p.rol into v_rol from public.perfiles p where p.id = auth.uid() and p.activo;
  if v_rol is null or v_rol in ('vigilante', 'lider') then
    return jsonb_build_object('ok', false, 'error', 'Sin permiso.');
  end if;
  select * into k from public.porteria_gps_config where id;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'El taller no tiene zona.');
  end if;
  v := jsonb_build_object('ok', true, 'lat', k.lat, 'lon', k.lon, 'r_adentro', k.r_adentro, 'r_afuera', k.r_afuera,
                          'iniciado', k.iniciado_en, 'ver', false);
  if v_rol not in ('admin', 'coordinador', 'taller') then
    return v;
  end if;
  return v || jsonb_build_object(
    'ver', true,
    -- lo que el GPS ve adentro (con margen en la puerta, sql/283), cuándo reportó por última vez y a qué entró según la
    -- portería (su último registro de los últimos 3 días, si fue una entrada; sql/285)
    'adentro', (select coalesce(jsonb_agg(jsonb_build_object('movil', e.movil, 'desde', e.desde, 'gps', e.ult_gps, 'dist', e.ult_dist,
                                                             'motivo', (select case when i.sentido = 'ENTRADA' then coalesce(i.motivo, 'TALLER') end
                                                                          from public.porteria_ingresos i
                                                                         where i.movil = e.movil and i.anulado_en is null and i.sentido is not null
                                                                           and i.registrado_en > now() - interval '3 days'
                                                                         order by i.registrado_en desc, i.id desc limit 1))
                                          order by e.desde nulls last, e.movil), '[]'::jsonb)
                  from public.porteria_gps_estado e where e.adentro),
    -- los carros con caso abierto en la bitácora: el caso más viejo de cada uno, su etapa y cuántos tiene
    'casos', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'movil', c.movil, 'desde', c.llegada_en,
                                                           'etapa', public._tcaso_etapa(c), 'casos', x.n)
                                        order by c.llegada_en), '[]'::jsonb)
                from public.taller_casos c
                join (select movil, count(*) n from public.taller_casos where salida_en is null group by movil) x on x.movil = c.movil
               where c.salida_en is null
                 and not exists (select 1 from public.taller_casos c2
                                  where c2.movil = c.movil and c2.salida_en is null
                                    and (c2.llegada_en, c2.id) < (c.llegada_en, c.id))),
    -- los últimos pasos por la puerta según el GPS (12 horas)
    'pasos', (select coalesce(jsonb_agg(jsonb_build_object('movil', p.movil, 'sentido', p.sentido, 'en', p.en) order by p.en desc), '[]'::jsonb)
                from (select s.movil, s.sentido, s.en from public.porteria_gps_pasos s
                       where s.en >= now() - interval '12 hours' order by s.en desc limit 10) p));
end
$function$;
revoke all on function public.taller_mapa() from public, anon;
grant execute on function public.taller_mapa() to authenticated;

notify pgrst, 'reload schema';

-- ==== COMPROBACIÓN (solo lee)
-- select motivo, count(*) from public.porteria_ingresos where sentido = 'ENTRADA' group by 1;
-- select hoja_crea from public.taller_casos_config;
-- select public._porteria_patio();
