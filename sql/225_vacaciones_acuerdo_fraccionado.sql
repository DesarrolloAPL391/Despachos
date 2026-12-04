-- ============================================================================================
-- 225) ✍️ ACUERDO PARA EL DISFRUTE FRACCIONADO DEL PERÍODO VACACIONAL (conductores)
--
-- Pedido (03/12/2026): las vacaciones de los conductores se organizan en bloques de 5 o 6 días y hay que
-- dejar constancia de que cada conductor conoce, comprende y acepta voluntariamente esa modalidad. Un
-- formato digital desde el menú del conductor del preoperacional, como ya están permisos y vacaciones.
-- Decisiones del usuario (03/12/2026):
--   * Al firmar NO se crean solas las solicitudes FO-GH-82: Gestión Humana las crea con un botón, una por
--     bloque, y siguen el flujo de siempre (área → GH → Gerencia → Nómina).
--   * El conductor también puede responder "No estoy de acuerdo", con motivo: queda registrado y GH reprograma.
--
-- CÓMO FUNCIONA
--   1) Gestión Humana arma el acuerdo de cada conductor (uno por uno o desde Excel): temporada, período y de
--      1 a 3 bloques (fecha de inicio + días hábiles). La base calcula el último día y el día de reintegro con
--      vacaciones_fechas (sin domingos ni festivos; el sábado cuenta para quien lo trabaja).
--   2) Lo PUBLICA. Solo se puede si todos los bloques están completos y no se cruzan. Desde ahí el conductor lo
--      ve en acuerdo-vacaciones.html (menú del preoperacional), con su cédula y su fecha de nacimiento.
--   3) El conductor lee el acuerdo, marca la declaración expresa y firma con el dedo, o dice que no (con motivo).
--      Queda la hora del SERVIDOR, la IP, el navegador, el texto EXACTO que se le mostró y una huella sha256 de
--      todo eso más la firma: si después alguien cambia algo, la huella deja de cuadrar (vac_acuerdo_verificar).
--      Si el acuerdo cambió mientras lo leía (versión distinta), la base no deja firmar: tiene que volver a leerlo.
--   4) Gestión Humana consulta, imprime o descarga la constancia y crea las solicitudes FO-GH-82; cada solicitud
--      queda ligada al acuerdo (vacaciones.acuerdo_id) y la ficha de la solicitud lo muestra.
--   Un acuerdo ya respondido NO se edita: se REPROGRAMA (se anula con motivo y nace uno nuevo en borrador,
--   ligado al anterior). Nada se borra.
--
-- El texto lo debe validar Gestión Humana: queda en vac_acuerdo_texto y se cambia desde la app sin tocar código.
-- Cada acuerdo firmado guarda su propia copia del texto, así que cambiarlo después no altera lo ya firmado.
-- ============================================================================================
set lock_timeout = '5s';

-- 1) El texto del acuerdo (una sola fila) ------------------------------------------------------------
--    {nombre} {cedula} {temporada} {periodo} se reemplazan con los datos de cada acuerdo. Entre la
--    introducción y lo de "después" va la tabla de los bloques.
create table if not exists public.vac_acuerdo_texto (
  id              int primary key default 1 check (id = 1),
  titulo          text not null,
  intro           text not null,
  despues         jsonb not null default '[]'::jsonb,
  casilla         text not null,
  boton           text not null,
  actualizado_en  timestamptz not null default now(),
  actualizado_por text
);
insert into public.vac_acuerdo_texto (id, titulo, intro, despues, casilla, boton, actualizado_por)
values (1,
  'ACUERDO PARA EL DISFRUTE FRACCIONADO DEL PERÍODO VACACIONAL',
  'Yo, {nombre}, identificado(a) con cédula de ciudadanía No. {cedula}, manifiesto que he sido informado(a) de la '
  || 'programación opcional propuesta para el disfrute de un período vacacional PARCIAL y que, de manera libre y '
  || 'voluntaria, estoy de acuerdo con que este se disfrute en las siguientes fechas:',
  jsonb_build_array(
    'Declaro que las fechas y los días indicados me fueron informados previamente, que comprendo la forma en que se '
    || 'distribuirá el disfrute de mis vacaciones y que acepto expresamente esta programación. Asimismo, entiendo que '
    || 'esta aceptación quedará registrada como soporte del proceso administrado por Gestión Humana.'),
  'Declaro que estoy de acuerdo con disfrutar mis vacaciones de forma fraccionada, en los bloques y en las fechas indicados arriba.',
  'Confirmar y firmar',
  'sql/225')
on conflict (id) do nothing;

-- 2) Los acuerdos -----------------------------------------------------------------------------------------
create table if not exists public.vac_acuerdos (
  id              bigserial primary key,
  -- Del perfil (se refrescan mientras no se haya respondido)
  cedula          text not null,
  nombre          text not null,
  cargo           text,
  codigo          text,
  vehiculo        text,
  -- Lo que se propone
  temporada       text not null,                       -- p. ej. "Diciembre 2026 – enero 2027"
  periodo         text,                                -- período (año de servicio) al que se abonan los días
  sabado_habil    boolean not null default true,
  bloques         jsonb not null default '[]'::jsonb,  -- [{n, inicio, dias, fin, regreso, festivos}] (lo calcula la base)
  nota            text,                                -- de Gestión Humana; el conductor no la ve
  estado          text not null default 'BORRADOR'
                  check (estado in ('BORRADOR', 'PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO', 'ANULADO')),
  publicado_en    timestamptz,
  publicado_por   text,
  visto_en        timestamptz,                         -- la primera vez que el conductor lo abrió (desde la última publicación o cambio)
  vistas          int not null default 0,
  -- La respuesta del conductor (evidencia)
  respuesta_en    timestamptz,                         -- hora del servidor, no la del celular
  motivo_no       text,
  texto           jsonb,                               -- el texto EXACTO que se le mostró, con los bloques
  huella          text,                                -- sha256 de lo firmado (ver _vaa_huella)
  ip              text,
  agente          text,
  -- Anulado / reprogramado
  anulado_en      timestamptz,
  anulado_por     text,
  anulado_motivo  text,
  reemplaza_a     bigint references public.vac_acuerdos (id),
  creado_en       timestamptz not null default now(),
  creado_por      text,
  actualizado_en  timestamptz not null default now()
);
create index if not exists vac_acuerdos_cedula_idx on public.vac_acuerdos (cedula, creado_en desc);
create index if not exists vac_acuerdos_estado_idx on public.vac_acuerdos (estado, creado_en desc);
-- Un solo acuerdo vivo por persona y temporada (los respondidos con "no" y los anulados no cuentan).
create unique index if not exists vac_acuerdos_vivo_uq on public.vac_acuerdos (cedula, lower(temporada))
  where estado in ('BORRADOR', 'PENDIENTE', 'ACEPTADO');
comment on table public.vac_acuerdos is
  'Acuerdos de vacaciones fraccionadas (sql/225): GH propone los bloques, el conductor acepta y firma (o no, con motivo) desde acuerdo-vacaciones.html.';

-- La firma va aparte (como perfil_firmas): una imagen por fila volvería pesada la lista.
create table if not exists public.vac_acuerdo_firmas (
  acuerdo_id  bigint primary key references public.vac_acuerdos (id),
  firma       text not null check (firma like 'data:image/png;base64,%' and length(firma) between 500 and 400000),
  creado_en   timestamptz not null default now()
);

-- Todo lo que le pasa a un acuerdo, con quién y cuándo.
create table if not exists public.vac_acuerdo_eventos (
  id          bigserial primary key,
  acuerdo_id  bigint not null references public.vac_acuerdos (id),
  evento      text not null,   -- CREADO, MODIFICADO, PUBLICADO, VISTO, ACEPTADO, NO_ACEPTADO, ANULADO, SOLICITUDES
  detalle     jsonb,
  por         text,            -- correo de quien lo hizo en la app, o 'CONDUCTOR'
  en          timestamptz not null default now()
);
create index if not exists vac_acuerdo_eventos_idx on public.vac_acuerdo_eventos (acuerdo_id, en);

-- Las solicitudes FO-GH-82 que salen de un acuerdo quedan ligadas a él.
alter table public.vacaciones
  add column if not exists acuerdo_id     bigint references public.vac_acuerdos (id),
  add column if not exists acuerdo_bloque int;

-- Permisos: solo Gestión Humana (y administración) lee; nadie escribe directo, todo pasa por las funciones.
alter table public.vac_acuerdo_texto   enable row level security;
alter table public.vac_acuerdos        enable row level security;
alter table public.vac_acuerdo_firmas  enable row level security;
alter table public.vac_acuerdo_eventos enable row level security;
revoke all on public.vac_acuerdo_texto, public.vac_acuerdos, public.vac_acuerdo_firmas, public.vac_acuerdo_eventos
  from public, anon, authenticated;
grant select on public.vac_acuerdo_texto, public.vac_acuerdos, public.vac_acuerdo_firmas, public.vac_acuerdo_eventos
  to authenticated;
revoke all on sequence public.vac_acuerdos_id_seq, public.vac_acuerdo_eventos_id_seq from public, anon, authenticated;

drop policy if exists vac_acuerdo_texto_ver on public.vac_acuerdo_texto;
create policy vac_acuerdo_texto_ver on public.vac_acuerdo_texto for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists vac_acuerdos_ver on public.vac_acuerdos;
create policy vac_acuerdos_ver on public.vac_acuerdos for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists vac_acuerdo_firmas_ver on public.vac_acuerdo_firmas;
create policy vac_acuerdo_firmas_ver on public.vac_acuerdo_firmas for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists vac_acuerdo_eventos_ver on public.vac_acuerdo_eventos;
create policy vac_acuerdo_eventos_ver on public.vac_acuerdo_eventos for select to authenticated using ((select public.es_talento_humano()));

-- 3) Piezas internas -----------------------------------------------------------------------------------------
create or replace function public._vaa_fecha(p text)
returns date language plpgsql immutable as $$
begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}' then return null; end if;
  return left(p, 10)::date;
exception when others then return null;
end $$;
revoke all on function public._vaa_fecha(text) from public, anon, authenticated;

-- Los bloques: de 1 a 3, cada uno con inicio y días hábiles (1 a 15). La base calcula el último día, el día
-- de reintegro y los festivos que caen dentro. Devuelve si está COMPLETO (se puede publicar y firmar), qué
-- falta, y alertas que no bloquean:
--   SIN_6_CONTINUOS: ningún bloque llega a 6 días hábiles (CST art. 190: al menos 6 días hábiles continuos al año).
--   MAS_15: suman más de 15 días hábiles.   INICIO_PASADO: algún bloque empieza hoy o antes.
create or replace function public._vaa_bloques(p_bloques jsonb, p_sabado boolean)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $$
declare
  e jsonb; v_out jsonb := '[]'::jsonb; v_faltan text[] := '{}'; v_al text[] := '{}';
  v_ini date; v_dias int; v_f jsonb; n int := 0; v_total int := 0; v_max int := 0;
  v_prev_fin date; v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if p_bloques is null or jsonb_typeof(p_bloques) <> 'array' or jsonb_array_length(p_bloques) = 0 then
    return jsonb_build_object('bloques', '[]'::jsonb, 'completo', false, 'total', 0,
      'faltan', to_jsonb(array['Agrega al menos un bloque.']), 'alertas', '[]'::jsonb);
  end if;
  if jsonb_array_length(p_bloques) > 3 then
    return jsonb_build_object('bloques', '[]'::jsonb, 'completo', false, 'total', 0,
      'faltan', to_jsonb(array['Son máximo 3 bloques.']), 'alertas', '[]'::jsonb);
  end if;
  for e in select x from jsonb_array_elements(p_bloques) x
           order by public._vaa_fecha(x ->> 'inicio') nulls last loop
    n := n + 1;
    v_ini := public._vaa_fecha(e ->> 'inicio');
    v_dias := case when coalesce(e ->> 'dias', '') ~ '^\s*\d{1,3}\s*$' then trim(e ->> 'dias')::int end;
    if v_ini is null then v_faltan := array_append(v_faltan, 'Bloque ' || n || ': falta la fecha de inicio.'); end if;
    if v_dias is null or v_dias not between 1 and 15 then
      v_faltan := array_append(v_faltan, 'Bloque ' || n || ': los días de disfrute van de 1 a 15.');
      v_dias := null;
    end if;
    if v_ini is not null and v_dias is not null then
      v_f := public.vacaciones_fechas(v_ini, v_dias, coalesce(p_sabado, true));
      if v_prev_fin is not null and v_ini <= v_prev_fin then
        v_faltan := array_append(v_faltan, 'El bloque ' || n || ' empieza antes de que termine el bloque ' || (n - 1) || '.');
      end if;
      if v_ini <= v_hoy and not ('INICIO_PASADO' = any (v_al)) then v_al := array_append(v_al, 'INICIO_PASADO'); end if;
      v_prev_fin := (v_f ->> 'fin')::date;
      v_total := v_total + v_dias;
      v_max := greatest(v_max, v_dias);
      v_out := v_out || jsonb_build_object('n', n, 'inicio', v_ini, 'dias', v_dias, 'fin', v_f -> 'fin',
                                           'regreso', v_f -> 'regreso', 'festivos', coalesce(v_f -> 'festivos', '[]'::jsonb));
    else
      v_out := v_out || jsonb_build_object('n', n, 'inicio', v_ini, 'dias', v_dias, 'fin', null, 'regreso', null,
                                           'festivos', '[]'::jsonb);
    end if;
  end loop;
  if v_total > 15 then v_al := array_append(v_al, 'MAS_15'); end if;
  if cardinality(v_faltan) = 0 and v_max < 6 then v_al := array_append(v_al, 'SIN_6_CONTINUOS'); end if;
  return jsonb_build_object('bloques', v_out, 'completo', cardinality(v_faltan) = 0, 'total', v_total,
                            'faltan', to_jsonb(v_faltan), 'alertas', to_jsonb(v_al));
end $$;
revoke all on function public._vaa_bloques(jsonb, boolean) from public, anon, authenticated;

-- ¿Le falta algo a algún bloque guardado? (para no dejar cerrar un acuerdo incompleto)
create or replace function public._vaa_incompleto(p_bloques jsonb)
returns boolean language sql immutable as $$
  select p_bloques is null or jsonb_typeof(p_bloques) <> 'array' or jsonb_array_length(p_bloques) = 0
      or exists (select 1 from jsonb_array_elements(p_bloques) b
                  where b ->> 'inicio' is null or b ->> 'fin' is null or b ->> 'regreso' is null
                     or coalesce(b ->> 'dias', '') !~ '^\d+$' or (b ->> 'dias')::int < 1);
$$;
revoke all on function public._vaa_incompleto(jsonb) from public, anon, authenticated;

create or replace function public._vaa_llenar(p_txt text, a public.vac_acuerdos)
returns text language sql stable as $$
  select replace(replace(replace(replace(coalesce(p_txt, ''),
           '{nombre}', coalesce(a.nombre, '')), '{cedula}', coalesce(a.cedula, '')),
           '{temporada}', coalesce(a.temporada, '')), '{periodo}', coalesce(a.periodo, ''));
$$;
revoke all on function public._vaa_llenar(text, public.vac_acuerdos) from public, anon, authenticated;

-- El acuerdo tal como lo ve el conductor: es exactamente lo que queda guardado si lo firma.
create or replace function public._vaa_texto(a public.vac_acuerdos)
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select jsonb_build_object(
    'titulo', t.titulo,
    'intro', public._vaa_llenar(t.intro, a),
    'bloques', a.bloques,
    'despues', (select coalesce(jsonb_agg(public._vaa_llenar(x, a) order by o), '[]'::jsonb)
                  from jsonb_array_elements_text(t.despues) with ordinality y(x, o)),
    'casilla', public._vaa_llenar(t.casilla, a),
    'boton', t.boton,
    'temporada', a.temporada, 'periodo', a.periodo, 'nombre', a.nombre, 'cedula', a.cedula)
  from public.vac_acuerdo_texto t where t.id = 1;
$$;
revoke all on function public._vaa_texto(public.vac_acuerdos) from public, anon, authenticated;

-- La huella de lo firmado: el acuerdo, la persona, el texto exacto, la decisión, la hora y la firma.
create or replace function public._vaa_huella(a public.vac_acuerdos, p_firma text)
returns text language sql immutable as $$
  select encode(sha256(convert_to(jsonb_build_object(
    'acuerdo', a.id, 'cedula', a.cedula, 'nombre', a.nombre, 'texto', a.texto,
    'decision', a.estado, 'motivo', a.motivo_no, 'ip', a.ip,
    'respuesta_en', to_char(a.respuesta_en at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'firma', case when p_firma is null then null else encode(sha256(convert_to(p_firma, 'UTF8')), 'hex') end
  )::text, 'UTF8')), 'hex');
$$;
revoke all on function public._vaa_huella(public.vac_acuerdos, text) from public, anon, authenticated;

create or replace function public._vaa_ip()
returns text language sql stable as $$
  select nullif(left(split_part(coalesce(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ',', 1), 60), '');
$$;
create or replace function public._vaa_agente()
returns text language sql stable as $$
  select nullif(left(coalesce(current_setting('request.headers', true)::json ->> 'user-agent', ''), 300), '');
$$;
revoke all on function public._vaa_ip() from public, anon, authenticated;
revoke all on function public._vaa_agente() from public, anon, authenticated;

create or replace function public._vaa_evento(p_id bigint, p_evento text, p_detalle jsonb, p_por text)
returns void language sql security definer set search_path to 'public' as $$
  insert into public.vac_acuerdo_eventos (acuerdo_id, evento, detalle, por) values (p_id, p_evento, p_detalle, p_por);
$$;
revoke all on function public._vaa_evento(bigint, text, jsonb, text) from public, anon, authenticated;

-- Crear o cambiar un acuerdo (lo usan la pantalla y el cargue desde Excel).
create or replace function public._vaa_guardar(
  p_id bigint, p_cedula text, p_temporada text, p_periodo text, p_bloques jsonb, p_nota text,
  p_publicar boolean, p_por text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_a public.vac_acuerdos; v_p jsonb; v_b jsonb; v_ced text; v_id bigint; v_otro bigint;
  v_temp text := nullif(left(trim(coalesce(p_temporada, '')), 80), '');
  v_per text := nullif(left(trim(coalesce(p_periodo, '')), 60), '');
  v_nota text := nullif(left(trim(coalesce(p_nota, '')), 400), '');
  v_pub boolean := coalesce(p_publicar, false);
  v_cambio boolean; v_era_borrador boolean;
begin
  if v_temp is null then
    return jsonb_build_object('ok', false, 'error', 'Escribe la temporada (p. ej. «Diciembre 2026 – enero 2027»).');
  end if;
  if p_id is not null then
    select * into v_a from public.vac_acuerdos where id = p_id for update;
    if not found then return jsonb_build_object('ok', false, 'error', 'No existe ese acuerdo.'); end if;
    if v_a.estado not in ('BORRADOR', 'PENDIENTE') then
      return jsonb_build_object('ok', false, 'error',
        'Este acuerdo ya fue respondido o está anulado: no se edita. Para cambiarlo, reprográmalo.');
    end if;
    v_ced := v_a.cedula;
  else
    v_ced := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
    select p.cedula into v_ced from public.perfilsociodemografico p
     where regexp_replace(p.cedula, '\D', '', 'g') = v_ced order by (p.estado = 'ACTIVO') desc limit 1;
  end if;
  v_p := public._vac_persona(v_ced);
  if v_p is null then return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el Perfil.'); end if;
  if v_p ->> 'estado' <> 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error', 'La persona aparece inactiva en el Perfil.');
  end if;
  v_b := public._vaa_bloques(p_bloques, coalesce((v_p ->> 'sabado_habil')::boolean, true));
  if v_pub and not (v_b ->> 'completo')::boolean then
    return jsonb_build_object('ok', false, 'faltan', v_b -> 'faltan', 'error',
      'No se puede publicar: ' || (select string_agg(x, ' ') from jsonb_array_elements_text(v_b -> 'faltan') x));
  end if;
  select a.id into v_otro from public.vac_acuerdos a
   where a.cedula = v_p ->> 'cedula' and lower(a.temporada) = lower(v_temp)
     and a.estado in ('BORRADOR', 'PENDIENTE', 'ACEPTADO') and a.id is distinct from p_id limit 1;
  if v_otro is not null then
    return jsonb_build_object('ok', false, 'id_otro', v_otro, 'error',
      'Esta persona ya tiene un acuerdo vivo de esa temporada (# ' || v_otro || ').');
  end if;

  if p_id is null then
    insert into public.vac_acuerdos (cedula, nombre, cargo, codigo, vehiculo, temporada, periodo, sabado_habil,
                                     bloques, nota, estado, publicado_en, publicado_por, creado_por)
    values (v_p ->> 'cedula', v_p ->> 'nombre', v_p ->> 'cargo', v_p ->> 'codigo', v_p ->> 'vehiculo', v_temp, v_per,
            coalesce((v_p ->> 'sabado_habil')::boolean, true), v_b -> 'bloques', v_nota,
            case when v_pub then 'PENDIENTE' else 'BORRADOR' end,
            case when v_pub then now() end, case when v_pub then p_por end, p_por)
    returning * into v_a;
    perform public._vaa_evento(v_a.id, 'CREADO',
      jsonb_build_object('temporada', v_temp, 'periodo', v_per, 'bloques', v_b -> 'bloques'), p_por);
    if v_pub then perform public._vaa_evento(v_a.id, 'PUBLICADO', null, p_por); end if;
  else
    -- Si cambia lo que el conductor ve, cuenta como no visto (tiene que volver a abrirlo).
    v_cambio := v_a.bloques is distinct from (v_b -> 'bloques') or v_a.temporada is distinct from v_temp
                or v_a.periodo is distinct from v_per;
    v_era_borrador := v_a.estado = 'BORRADOR';
    update public.vac_acuerdos
       set temporada = v_temp, periodo = v_per, bloques = v_b -> 'bloques', nota = v_nota,
           nombre = v_p ->> 'nombre', cargo = v_p ->> 'cargo', codigo = v_p ->> 'codigo', vehiculo = v_p ->> 'vehiculo',
           sabado_habil = coalesce((v_p ->> 'sabado_habil')::boolean, true),
           visto_en = case when v_cambio then null else visto_en end,
           estado = case when v_pub then 'PENDIENTE' else estado end,
           publicado_en = case when v_pub and publicado_en is null then now() else publicado_en end,
           publicado_por = case when v_pub and publicado_en is null then p_por else publicado_por end,
           actualizado_en = now()
     where id = p_id
    returning * into v_a;
    if v_cambio then
      perform public._vaa_evento(p_id, 'MODIFICADO', jsonb_build_object('temporada', v_temp, 'periodo', v_per,
        'bloques', v_b -> 'bloques'), p_por);
    end if;
    if v_pub and v_era_borrador then
      perform public._vaa_evento(p_id, 'PUBLICADO', null, p_por);
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_a.id, 'estado', v_a.estado, 'completo', v_b -> 'completo',
                            'faltan', v_b -> 'faltan', 'alertas', v_b -> 'alertas', 'bloques', v_b -> 'bloques');
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esta persona ya tiene un acuerdo vivo de esa temporada.');
end $$;
revoke all on function public._vaa_guardar(bigint, text, text, text, jsonb, text, boolean, text) from public, anon, authenticated;

-- ¿Hay solicitudes FO-GH-82 vivas que salieron de este acuerdo? (no se anula ni reprograma con ellas vivas)
create or replace function public._vaa_solicitudes_vivas(p_id bigint)
returns int[] language sql stable security definer set search_path to 'public' as $$
  select coalesce(array_agg(v.radicado order by v.radicado), '{}') from public.vacaciones v
   where v.acuerdo_id = p_id and v.estado not in ('ANULADO', 'NEGADO');
$$;
revoke all on function public._vaa_solicitudes_vivas(bigint) from public, anon, authenticated;

-- 4) Gestión Humana en la app -------------------------------------------------------------------------------
create or replace function public.vac_acuerdo_guardar(
  p_id bigint, p_cedula text, p_temporada text, p_periodo text, p_bloques jsonb, p_nota text,
  p_publicar boolean default false)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana arma los acuerdos de vacaciones.');
  end if;
  return public._vaa_guardar(p_id, p_cedula, p_temporada, p_periodo, p_bloques, p_nota, p_publicar,
                             lower(coalesce(auth.email(), '')));
end $$;
revoke all on function public.vac_acuerdo_guardar(bigint, text, text, text, jsonb, text, boolean) from public, anon;
grant execute on function public.vac_acuerdo_guardar(bigint, text, text, text, jsonb, text, boolean) to authenticated;

-- Cargue desde Excel: [{cedula, periodo?, bloques:[{inicio, dias}]}]. Crea borradores, o cambia el borrador o el
-- pendiente de esa temporada; a los que ya respondieron no los toca.
create or replace function public.vac_acuerdo_importar(p_temporada text, p_filas jsonb, p_publicar boolean default false)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  f jsonb; v_r jsonb; v_out jsonb := '[]'::jsonb; v_ced text; v_a public.vac_acuerdos;
  v_por text := lower(coalesce(auth.email(), '')); v_temp text := nullif(trim(coalesce(p_temporada, '')), '');
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana carga los acuerdos de vacaciones.');
  end if;
  if v_temp is null then return jsonb_build_object('ok', false, 'error', 'Escribe la temporada.'); end if;
  if p_filas is null or jsonb_typeof(p_filas) <> 'array' or jsonb_array_length(p_filas) = 0 then
    return jsonb_build_object('ok', false, 'error', 'El archivo no trae filas.');
  end if;
  if jsonb_array_length(p_filas) > 1500 then
    return jsonb_build_object('ok', false, 'error', 'Son demasiadas filas (máximo 1.500).');
  end if;
  for f in select x from jsonb_array_elements(p_filas) x loop
    v_ced := regexp_replace(coalesce(f ->> 'cedula', ''), '\D', '', 'g');
    begin
      select a.* into v_a from public.vac_acuerdos a
       where regexp_replace(a.cedula, '\D', '', 'g') = v_ced and lower(a.temporada) = lower(v_temp)
         and a.estado in ('BORRADOR', 'PENDIENTE', 'ACEPTADO') limit 1;
      if v_ced = '' then
        v_r := jsonb_build_object('ok', false, 'error', 'Fila sin cédula.');
      elsif v_a.id is not null and v_a.estado = 'ACEPTADO' then
        v_r := jsonb_build_object('ok', false, 'id', v_a.id, 'error', 'Ya aceptó el acuerdo de esa temporada: no se cambió (reprográmalo si hace falta).');
      else
        v_r := public._vaa_guardar(v_a.id, v_ced, v_temp, f ->> 'periodo', f -> 'bloques', null, p_publicar, v_por);
      end if;
    exception when others then
      v_r := jsonb_build_object('ok', false, 'error', 'No se pudo: ' || sqlerrm);
    end;
    v_out := v_out || (jsonb_build_object('cedula', v_ced, 'fila', f -> 'fila') || v_r);
    v_a := null;
  end loop;
  return jsonb_build_object('ok', true, 'filas', v_out,
    'creados_o_cambiados', (select count(*) from jsonb_array_elements(v_out) x where (x ->> 'ok')::boolean),
    'con_error', (select count(*) from jsonb_array_elements(v_out) x where not (x ->> 'ok')::boolean));
end $$;
revoke all on function public.vac_acuerdo_importar(text, jsonb, boolean) from public, anon;
grant execute on function public.vac_acuerdo_importar(text, jsonb, boolean) to authenticated;

-- Publicar varios borradores de una vez (solo los completos).
create or replace function public.vac_acuerdo_publicar(p_ids bigint[])
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_a public.vac_acuerdos; v_b jsonb; v_pub int := 0; v_inc bigint[] := '{}';
        v_por text := lower(coalesce(auth.email(), ''));
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana publica los acuerdos.');
  end if;
  for v_a in select * from public.vac_acuerdos where id = any (coalesce(p_ids, '{}')) and estado = 'BORRADOR' for update loop
    v_b := public._vaa_bloques(v_a.bloques, v_a.sabado_habil);
    if not (v_b ->> 'completo')::boolean then v_inc := array_append(v_inc, v_a.id); continue; end if;
    update public.vac_acuerdos set estado = 'PENDIENTE', bloques = v_b -> 'bloques', publicado_en = now(),
           publicado_por = v_por, visto_en = null, actualizado_en = now()
     where id = v_a.id;
    perform public._vaa_evento(v_a.id, 'PUBLICADO', null, v_por);
    v_pub := v_pub + 1;
  end loop;
  return jsonb_build_object('ok', true, 'publicados', v_pub, 'incompletos', to_jsonb(v_inc));
end $$;
revoke all on function public.vac_acuerdo_publicar(bigint[]) from public, anon;
grant execute on function public.vac_acuerdo_publicar(bigint[]) to authenticated;

create or replace function public.vac_acuerdo_anular(p_id bigint, p_motivo text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_m text := nullif(left(trim(coalesce(p_motivo, '')), 300), ''); v_viv int[];
        v_por text := lower(coalesce(auth.email(), ''));
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana anula un acuerdo.');
  end if;
  if v_m is null or length(v_m) < 5 then return jsonb_build_object('ok', false, 'error', 'Escribe el motivo.'); end if;
  v_viv := public._vaa_solicitudes_vivas(p_id);
  if cardinality(v_viv) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Primero anula en 🏖️ Vacaciones las solicitudes que salieron de este acuerdo (radicado # '
      || array_to_string(v_viv, ', # ') || ').');
  end if;
  update public.vac_acuerdos set estado = 'ANULADO', anulado_en = now(), anulado_por = v_por, anulado_motivo = v_m,
         actualizado_en = now()
   where id = p_id and estado <> 'ANULADO';
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe o ya estaba anulado.'); end if;
  perform public._vaa_evento(p_id, 'ANULADO', jsonb_build_object('motivo', v_m), v_por);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.vac_acuerdo_anular(bigint, text) from public, anon;
grant execute on function public.vac_acuerdo_anular(bigint, text) to authenticated;

-- Reprogramar: el acuerdo queda anulado (con su evidencia intacta) y nace uno nuevo en borrador con los
-- mismos datos, ligado al anterior, para cambiarle las fechas y volver a publicarlo.
create or replace function public.vac_acuerdo_reprogramar(p_id bigint, p_motivo text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_a public.vac_acuerdos; v_m text := nullif(left(trim(coalesce(p_motivo, '')), 300), ''); v_viv int[];
        v_por text := lower(coalesce(auth.email(), '')); v_nuevo bigint;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana reprograma un acuerdo.');
  end if;
  if v_m is null or length(v_m) < 5 then return jsonb_build_object('ok', false, 'error', 'Escribe el motivo.'); end if;
  select * into v_a from public.vac_acuerdos where id = p_id for update;
  if not found or v_a.estado not in ('PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO') then
    return jsonb_build_object('ok', false, 'error', 'Solo se reprograma un acuerdo publicado o respondido.');
  end if;
  v_viv := public._vaa_solicitudes_vivas(p_id);
  if cardinality(v_viv) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Primero anula en 🏖️ Vacaciones las solicitudes que salieron de este acuerdo (radicado # '
      || array_to_string(v_viv, ', # ') || ').');
  end if;
  update public.vac_acuerdos set estado = 'ANULADO', anulado_en = now(), anulado_por = v_por,
         anulado_motivo = 'Reprogramado: ' || v_m, actualizado_en = now()
   where id = p_id;
  insert into public.vac_acuerdos (cedula, nombre, cargo, codigo, vehiculo, temporada, periodo, sabado_habil, bloques,
                                   nota, estado, reemplaza_a, creado_por)
  values (v_a.cedula, v_a.nombre, v_a.cargo, v_a.codigo, v_a.vehiculo, v_a.temporada, v_a.periodo, v_a.sabado_habil,
          v_a.bloques, v_a.nota, 'BORRADOR', v_a.id, v_por)
  returning id into v_nuevo;
  perform public._vaa_evento(p_id, 'ANULADO', jsonb_build_object('motivo', 'Reprogramado: ' || v_m, 'nuevo', v_nuevo), v_por);
  perform public._vaa_evento(v_nuevo, 'CREADO', jsonb_build_object('reprograma', p_id, 'motivo', v_m, 'bloques', v_a.bloques), v_por);
  return jsonb_build_object('ok', true, 'id', v_nuevo);
end $$;
revoke all on function public.vac_acuerdo_reprogramar(bigint, text) from public, anon;
grant execute on function public.vac_acuerdo_reprogramar(bigint, text) to authenticated;

-- Crear las solicitudes FO-GH-82 de un acuerdo aceptado: una por bloque, solicitadas por la EMPRESA, que siguen
-- el flujo de siempre. Si una no se puede (p. ej. se cruza con otra solicitud), no se crea ninguna.
create or replace function public.vac_acuerdo_crear_solicitudes(p_id bigint, p_periodo text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_a public.vac_acuerdos; b jsonb; v_r jsonb; v_rad int[] := '{}'; v_ids bigint[] := '{}';
  v_por text := lower(coalesce(auth.email(), '')); v_per text; v_n int;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana crea las solicitudes.');
  end if;
  select * into v_a from public.vac_acuerdos where id = p_id for update;
  if not found or v_a.estado <> 'ACEPTADO' then
    return jsonb_build_object('ok', false, 'error', 'Solo se crean las solicitudes de un acuerdo ACEPTADO por el conductor.');
  end if;
  if cardinality(public._vaa_solicitudes_vivas(p_id)) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Las solicitudes de este acuerdo ya están creadas.');
  end if;
  v_per := coalesce(nullif(left(trim(coalesce(p_periodo, '')), 60), ''), v_a.periodo);
  if v_per is null then return jsonb_build_object('ok', false, 'error', 'Elige el período de vacaciones.'); end if;
  v_n := jsonb_array_length(v_a.bloques);
  begin
    for b in select x from jsonb_array_elements(v_a.bloques) x order by (x ->> 'n')::int loop
      v_r := public._vac_crear(v_a.cedula, v_per, (b ->> 'inicio')::date, (b ->> 'dias')::int, 0, null, 'EMPRESA',
               v_a.sabado_habil, null,
               'Acuerdo de vacaciones fraccionadas # ' || v_a.id || ' · bloque ' || (b ->> 'n') || ' de ' || v_n
               || ' · aceptado por el conductor el ' || to_char(v_a.respuesta_en at time zone 'America/Bogota', 'DD/MM/YYYY HH24:MI'),
               'APP', v_por);
      if not coalesce((v_r ->> 'ok')::boolean, false) then
        raise exception 'Bloque %: %', b ->> 'n', coalesce(v_r ->> 'error', 'no se pudo crear');
      end if;
      update public.vacaciones set acuerdo_id = v_a.id, acuerdo_bloque = (b ->> 'n')::int where id = (v_r ->> 'id')::bigint;
      v_rad := array_append(v_rad, (v_r ->> 'radicado')::int);
      v_ids := array_append(v_ids, (v_r ->> 'id')::bigint);
    end loop;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'No se creó ninguna solicitud. ' || sqlerrm);
  end;
  -- "Menos de 8 días" y "período repetido" son lo esperado en un acuerdo fraccionado firmado: no se marcan,
  -- salvo que el período ya tuviera otra solicitud que NO salió de este acuerdo.
  update public.vacaciones v
     set alertas = array_remove(case when exists (select 1 from public.vacaciones o
                                                   where o.cedula = v.cedula and o.periodo = v.periodo
                                                     and o.estado not in ('ANULADO', 'NEGADO')
                                                     and o.acuerdo_id is distinct from v_a.id)
                                     then v.alertas else array_remove(v.alertas, 'PERIODO_REPETIDO') end, 'MENOS_8')
   where v.id = any (v_ids);
  update public.vac_acuerdos set periodo = v_per, actualizado_en = now() where id = p_id;
  perform public._vaa_evento(p_id, 'SOLICITUDES', jsonb_build_object('radicados', to_jsonb(v_rad), 'periodo', v_per), v_por);
  return jsonb_build_object('ok', true, 'radicados', to_jsonb(v_rad));
end $$;
revoke all on function public.vac_acuerdo_crear_solicitudes(bigint, text) from public, anon;
grant execute on function public.vac_acuerdo_crear_solicitudes(bigint, text) to authenticated;

create or replace function public.vac_acuerdo_texto_guardar(
  p_titulo text, p_intro text, p_despues jsonb, p_casilla text, p_boton text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana cambia el texto del acuerdo.');
  end if;
  if coalesce(trim(p_titulo), '') = '' or coalesce(trim(p_intro), '') = '' or coalesce(trim(p_casilla), '') = ''
     or coalesce(trim(p_boton), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Faltan partes del texto.');
  end if;
  if position('{nombre}' in p_intro) = 0 or position('{cedula}' in p_intro) = 0 then
    return jsonb_build_object('ok', false, 'error', 'La introducción debe llevar {nombre} y {cedula}.');
  end if;
  if p_despues is null or jsonb_typeof(p_despues) <> 'array' then
    return jsonb_build_object('ok', false, 'error', 'Los párrafos finales no son válidos.');
  end if;
  update public.vac_acuerdo_texto
     set titulo = left(trim(p_titulo), 200), intro = left(trim(p_intro), 3000),
         despues = (select coalesce(jsonb_agg(left(trim(x), 3000) order by o), '[]'::jsonb)
                      from jsonb_array_elements_text(p_despues) with ordinality y(x, o) where trim(x) <> ''),
         casilla = left(trim(p_casilla), 600), boton = left(trim(p_boton), 60),
         actualizado_en = now(), actualizado_por = lower(coalesce(auth.email(), ''))
   where id = 1;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.vac_acuerdo_texto_guardar(text, text, jsonb, text, text) from public, anon;
grant execute on function public.vac_acuerdo_texto_guardar(text, text, jsonb, text, text) to authenticated;

-- ¿La evidencia sigue íntegra? Recalcula la huella con lo guardado y la compara.
create or replace function public.vac_acuerdo_verificar(p_id bigint)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $$
declare v_a public.vac_acuerdos; v_f text;
begin
  if not public.es_talento_humano() then return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana.'); end if;
  select * into v_a from public.vac_acuerdos where id = p_id;
  if not found or v_a.respuesta_en is null then
    return jsonb_build_object('ok', false, 'error', 'Ese acuerdo no tiene respuesta del conductor.');
  end if;
  select firma into v_f from public.vac_acuerdo_firmas where acuerdo_id = p_id;
  -- La huella se calculó con la decisión ya puesta; si después se anuló, se verifica con la decisión original.
  if v_a.estado = 'ANULADO' then v_a.estado := case when v_f is not null then 'ACEPTADO' else 'NO_ACEPTADO' end; end if;
  return jsonb_build_object('ok', true, 'integro', public._vaa_huella(v_a, v_f) = v_a.huella,
                            'codigo', upper(left(v_a.huella, 12)));
end $$;
revoke all on function public.vac_acuerdo_verificar(bigint) from public, anon;
grant execute on function public.vac_acuerdo_verificar(bigint) to authenticated;

-- Lo que necesita el menú de Gestión Humana: el contador es lo que le toca hacer.
create or replace function public.vac_acuerdo_estado()
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select case when not public.es_talento_humano() then jsonb_build_object('ok', false)
    else (select jsonb_build_object('ok', true,
      'borradores', count(*) filter (where a.estado = 'BORRADOR'),
      'pendientes', count(*) filter (where a.estado = 'PENDIENTE'),
      'no_aceptados', count(*) filter (where a.estado = 'NO_ACEPTADO'),
      'sin_solicitud', count(*) filter (where a.estado = 'ACEPTADO'
                                          and not exists (select 1 from public.vacaciones v where v.acuerdo_id = a.id
                                                             and v.estado not in ('ANULADO', 'NEGADO'))))
      from public.vac_acuerdos a)
  end;
$$;
revoke all on function public.vac_acuerdo_estado() from public, anon;
grant execute on function public.vac_acuerdo_estado() to authenticated;

-- 5) El conductor (link público, desde el menú del preoperacional) ------------------------------------------
-- ¿Tiene acuerdos? Solo cuántos: lo usa el menú para mostrar el botón. No dice nombres ni fechas.
create or replace function public.vac_acuerdo_hay(p_cedula text)
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select jsonb_build_object('ok', true,
    'pendientes', count(*) filter (where a.estado = 'PENDIENTE'),
    'total', count(*) filter (where a.estado in ('PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO')))
  from public.vac_acuerdos a
  where length(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g')) >= 5
    and a.cedula = (select p.cedula from public.perfilsociodemografico p
                     where regexp_replace(p.cedula, '\D', '', 'g') = regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g')
                       and p.estado = 'ACTIVO' limit 1);
$$;
revoke all on function public.vac_acuerdo_hay(text) from public;
grant execute on function public.vac_acuerdo_hay(text) to anon, authenticated;

-- Identificarse (cédula + fecha de nacimiento, con el mismo freno de vacaciones.html) y traer sus acuerdos.
-- Abrirlo queda registrado (VISTO): es parte de la evidencia de que se le informó.
create or replace function public.vac_acuerdo_identificar(p_cedula text, p_fecha_nacimiento date)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_id jsonb := public._vac_identificar(p_cedula, p_fecha_nacimiento); v_p jsonb; v_a public.vac_acuerdos;
        v_pend jsonb := '[]'::jsonb; v_txt jsonb; v_ip text := public._vaa_ip();
begin
  if not (v_id ->> 'ok')::boolean then return v_id; end if;
  v_p := public._vac_persona(v_id ->> 'cedula');
  if v_p ->> 'estado' <> 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error', 'Tu registro aparece inactivo. Comunícate con Gestión Humana.');
  end if;
  for v_a in select * from public.vac_acuerdos where cedula = v_id ->> 'cedula' and estado = 'PENDIENTE'
             order by publicado_en, id for update loop
    if v_a.visto_en is null then
      perform public._vaa_evento(v_a.id, 'VISTO', jsonb_build_object('ip', v_ip), 'CONDUCTOR');
    end if;
    update public.vac_acuerdos set visto_en = coalesce(visto_en, now()), vistas = vistas + 1 where id = v_a.id;
    v_txt := public._vaa_texto(v_a);
    v_pend := v_pend || jsonb_build_object('id', v_a.id, 'temporada', v_a.temporada, 'periodo', v_a.periodo,
      'publicado_en', v_a.publicado_en, 'texto', v_txt, 'version', md5(v_txt::text),
      'completo', not public._vaa_incompleto(v_a.bloques));
  end loop;
  return jsonb_build_object('ok', true,
    'nombre', initcap(lower(coalesce(nullif(array_to_string(
                (regexp_split_to_array(trim(v_p ->> 'nombre'), '\s+'))[3:], ' '), ''), v_p ->> 'nombre'))),
    'cargo', v_p ->> 'cargo', 'vehiculo', v_p ->> 'vehiculo',
    'pendientes', v_pend,
    'respondidos', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', a.id, 'temporada', a.temporada, 'bloques', a.bloques, 'estado', a.estado, 'respuesta_en', a.respuesta_en,
        'codigo', upper(left(a.huella, 12)), 'reprogramado', a.estado = 'ANULADO') order by a.respuesta_en desc), '[]'::jsonb)
      from (select * from public.vac_acuerdos
             where cedula = v_id ->> 'cedula' and respuesta_en is not null
             order by respuesta_en desc limit 6) a));
end $$;
revoke all on function public.vac_acuerdo_identificar(text, date) from public;
grant execute on function public.vac_acuerdo_identificar(text, date) to anon, authenticated;

-- Responder: acepta (declaración + firma) o no (motivo). Vuelve a pedir la identidad y la VERSIÓN del texto que
-- se le mostró: si Gestión Humana lo cambió mientras lo leía, no deja firmar y le pide leerlo otra vez.
create or replace function public.vac_acuerdo_responder(
  p_cedula text, p_fecha_nacimiento date, p_id bigint, p_version text, p_acepta boolean,
  p_firma text default null, p_motivo text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_id jsonb := public._vac_identificar(p_cedula, p_fecha_nacimiento); v_p jsonb; v_a public.vac_acuerdos;
  v_txt jsonb; v_m text := nullif(left(trim(coalesce(p_motivo, '')), 500), ''); v_h text; v_en timestamptz := now();
begin
  if not (v_id ->> 'ok')::boolean then return v_id; end if;
  v_p := public._vac_persona(v_id ->> 'cedula');
  if v_p ->> 'estado' <> 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error', 'Tu registro aparece inactivo. Comunícate con Gestión Humana.');
  end if;
  select * into v_a from public.vac_acuerdos where id = p_id and cedula = v_id ->> 'cedula' for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No encontramos ese acuerdo.'); end if;
  if v_a.estado <> 'PENDIENTE' then
    return jsonb_build_object('ok', false, 'error', case v_a.estado
      when 'ACEPTADO' then 'Este acuerdo ya lo aceptaste.'
      when 'NO_ACEPTADO' then 'Ya respondiste que no estás de acuerdo con este acuerdo.'
      else 'Gestión Humana cambió este acuerdo. Vuelve a entrar para ver el actual.' end);
  end if;
  -- No se cierra un acuerdo al que le falte información de algún bloque.
  if public._vaa_incompleto(v_a.bloques) then
    return jsonb_build_object('ok', false, 'error', 'Al acuerdo le falta información de algún bloque. Avísale a Gestión Humana.');
  end if;
  v_txt := public._vaa_texto(v_a);
  if p_version is distinct from md5(v_txt::text) then
    return jsonb_build_object('ok', false, 'cambio', true,
      'error', 'El acuerdo cambió mientras lo leías. Lo volvimos a cargar: léelo otra vez antes de responder.');
  end if;
  if p_acepta is null then return jsonb_build_object('ok', false, 'error', 'Elige si estás de acuerdo o no.'); end if;
  if p_acepta then
    if p_firma is null or p_firma not like 'data:image/png;base64,%' or length(p_firma) < 500 then
      return jsonb_build_object('ok', false, 'error', 'Firma con el dedo dentro del recuadro.');
    end if;
    if length(p_firma) > 400000 then
      return jsonb_build_object('ok', false, 'error', 'La firma quedó muy pesada. Bórrala y firma otra vez.');
    end if;
  elsif v_m is null or length(v_m) < 5 then
    return jsonb_build_object('ok', false, 'error', 'Cuéntanos por qué no estás de acuerdo.');
  end if;

  update public.vac_acuerdos
     set estado = case when p_acepta then 'ACEPTADO' else 'NO_ACEPTADO' end,
         respuesta_en = v_en, motivo_no = case when p_acepta then null else v_m end,
         texto = v_txt, ip = public._vaa_ip(), agente = public._vaa_agente(),
         visto_en = coalesce(visto_en, v_en), actualizado_en = v_en
   where id = p_id
  returning * into v_a;
  if p_acepta then insert into public.vac_acuerdo_firmas (acuerdo_id, firma) values (p_id, p_firma); end if;
  v_h := public._vaa_huella(v_a, case when p_acepta then p_firma end);
  update public.vac_acuerdos set huella = v_h where id = p_id;
  perform public._vaa_evento(p_id, v_a.estado, jsonb_build_object('ip', v_a.ip, 'huella', v_h), 'CONDUCTOR');
  return jsonb_build_object('ok', true, 'estado', v_a.estado, 'respuesta_en', v_en, 'codigo', upper(left(v_h, 12)));
end $$;
revoke all on function public.vac_acuerdo_responder(text, date, bigint, text, boolean, text, text) from public;
grant execute on function public.vac_acuerdo_responder(text, date, bigint, text, boolean, text, text) to anon, authenticated;
