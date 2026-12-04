-- =====================================================================================================
-- sql/229 — 📢 VACANTES + LINK DE CANDIDATOS QUE SE NIEGA SOLO + LOS 3 FILTROS DE GH (selección, parte 2)
-- =====================================================================================================
-- Pedido de Gestión Humana (03/12/2026): que el link de candidatos alimente solo los indicadores de hojas de vida.
-- Decisiones del usuario:
--   · Link para CONDUCTORES siempre (convocatoria permanente) y ADMINISTRATIVOS solo cuando GH abre una vacante
--     (cargo, requisitos, cupos, fecha de cierre).
--   · Quien no cumple los requisitos mínimos SÍ queda inscrito, pero NEGADO SOLO con el motivo (cuenta como hoja
--     de vida recibida; GH puede reabrirlo).
--   · Las etapas del tablero son los 3 FILTROS del libro de GH → resultado:
--       1er filtro · GH ............ 📄 Documentos y 🗣️ Entrevista
--       2º  filtro · Junta/Gerencia  ✔️ Aprobación (Gerencia, Junta si aplica, afiliado)   ← etapa NUEVA
--       3er filtro · exámenes ...... 🚌 Manejo (solo conductores) y 🩺 Médicos
--       resultado .................. ✍️ Por contratar / ✅ Contratado = «Aprobado»
--
-- Qué hace:
--   1) gh_vacantes: convocatorias con requisitos que se revisan solos (licencias, licencia vigente, experiencia,
--      edad, estudios) + texto libre. La permanente de conductores se crea aquí y no se cierra.
--   2) aspirantes: vacante, tipo, cargo, área, motivo_estado (palabra de la lista HV_ESTADO), auto_negado y
--      recibida (fecha real en que llegó, para las que GH registra a mano). Etapa nueva APROBACION.
--   3) Cada aspirante tiene SU fila en gh_hojas_vida (aspirante_id) y los 3 filtros se llenan solos con cada
--      paso del proceso → los indicadores de hojas de vida salen sin digitar. Esa fila solo se cambia desde el
--      proceso (el registro manual de 🎯 Indicadores la muestra pero no la deja editar ni borrar).
--   4) aspirante_inscribir (link público): elige vacante (sin vacante = conductores, así sigue sirviendo el link
--      publicado), licencia obligatoria solo para conductores, revisa los requisitos y, si no cumple, lo niega solo.
--   5) aspirante_registrar: GH registra la hoja de vida que llegó por papel, WhatsApp, correo o referido.
--   6) aspirante_decidir / guardar_evaluacion / reabrir / contratar con el orden nuevo y el tipo de cargo.
--   7) gh_crono_datos: las inscripciones del portal ya no se cuentan dos veces (ahora están en gh_hojas_vida).
--
-- Seguridad:
--   · gh_vacantes: solo Talento humano la lee; se escribe solo con los RPC. El link anónimo ve solo las vacantes
--     ABIERTAS y solo sus datos públicos (gh_vacantes_publicas, sin nada de personas).
--   · Funciones internas sin EXECUTE para anon ni authenticated.
--
-- Deshacer (en este orden):
--   drop trigger if exists aspirante_hv_sync_trg on public.aspirantes;
--   drop trigger if exists gh_hv_antes_trg on public.gh_hojas_vida;
--   create trigger gh_hv_antes_trg before insert or update on public.gh_hojas_vida for each row execute function public.gh_hv_antes();
--   -- y volver a correr: gh_hv_antes (sql/220), aspirante_antes_guardar / guardar_evaluacion / decidir / reabrir /
--   -- contratar (sql/77), aspirante_inscribir (sql/150), aspirante_contratado_hv (sql/152), gh_crono_datos (sql/221)
--   drop function if exists public.aspirante_hv_sync(), public.aspirante_registrar(jsonb), public._asp_negar_solo(bigint, text),
--     public._asp_hv_filtros(text, text, text), public._asp_orden(text), public._vac_cumple(jsonb, text, date, int, date, text, boolean),
--     public._vac_lista(text[]), public._vac_para_inscribir(text), public.gh_vacante_guardar(bigint, jsonb),
--     public.gh_vacante_estado(bigint, boolean, text), public.gh_vacantes_publicas();
--   alter table public.gh_hojas_vida drop column if exists aspirante_id;
--   alter table public.aspirantes drop constraint if exists aspirantes_etapa_check;
--   alter table public.aspirantes add constraint aspirantes_etapa_check check (etapa in ('DOCUMENTOS','ENTREVISTA','MANEJO','MEDICOS','POR_CONTRATAR','CONTRATADO','DESCARTADO'));
--   alter table public.aspirantes drop column if exists vacante_id, drop column if exists tipo, drop column if exists cargo,
--     drop column if exists area, drop column if exists motivo_estado, drop column if exists auto_negado, drop column if exists recibida;
--   drop table if exists public.gh_vacantes;
--   delete from public.gh_listas where lista = 'HV_ESTADO' and valor in ('No cumple el perfil del cargo',
--     'No pasó la entrevista o las psicotécnicas', 'Antecedentes o multas pendientes', 'Visita domiciliaria no favorable',
--     'No asistió o no responde');
-- =====================================================================================================
set lock_timeout = '8s';

-- ---------------------------------------------------------------------------------------------------
-- 1) VACANTES
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_vacantes (
  id               bigint generated always as identity primary key,
  tipo             text not null check (tipo in ('CONDUCTOR', 'ADMINISTRATIVO')),
  cargo            text not null check (length(btrim(cargo)) between 3 and 80),
  area             text check (length(area) <= 60),
  descripcion      text check (length(descripcion) <= 2000),
  -- Lo que se revisa solo: {licencias:[C1,C2,C3], licencia_vigente:true, experiencia_min:2, edad_min:21,
  --                         edad_max:60, escolaridad_min:'BACHILLER'}
  requisitos       jsonb not null default '{}'::jsonb check (jsonb_typeof(requisitos) = 'object'),
  requisitos_texto text check (length(requisitos_texto) <= 2000),   -- lo que el candidato lee (no se revisa solo)
  cupos            int check (cupos between 1 and 500),               -- vacío = sin límite
  estado           text not null default 'ABIERTA' check (estado in ('ABIERTA', 'CERRADA')),
  permanente       boolean not null default false,                    -- la de conductores: no se cierra
  cierra_en        date,                                              -- último día para inscribirse
  motivo_cierre    text check (length(motivo_cierre) <= 300),
  creado_por       text,
  creado_en        timestamptz not null default now(),
  actualizado_por  text,
  actualizado_en   timestamptz,
  cerrada_por      text,
  cerrada_en       timestamptz
);
create unique index if not exists gh_vacantes_permanente_uq on public.gh_vacantes (tipo) where permanente;

alter table public.gh_vacantes enable row level security;
drop policy if exists gh_vac_sel on public.gh_vacantes;
create policy gh_vac_sel on public.gh_vacantes for select to authenticated using ((select public.es_talento_humano()));
revoke all on public.gh_vacantes from public, anon, authenticated;
grant select on public.gh_vacantes to authenticated;

-- La convocatoria permanente de conductores (GH ajusta los requisitos desde 📢 Vacantes)
insert into public.gh_vacantes (tipo, cargo, area, descripcion, requisitos, requisitos_texto, permanente, creado_por)
select 'CONDUCTOR', 'CONDUCTOR', 'OPERATIVA',
       'Conducción de buses, busetas y microbuses en las rutas de Autobuses El Poblado.',
       '{"licencias": ["C1", "C2", "C3"], "licencia_vigente": true}'::jsonb,
       'Licencia de conducción de servicio público vigente: C2 o C3 para bus y buseta (C1 solo microbús).',
       true, 'sql/229'
 where not exists (select 1 from public.gh_vacantes where permanente and tipo = 'CONDUCTOR');

-- ---------------------------------------------------------------------------------------------------
-- 2) ASPIRANTES: vacante, tipo de cargo, motivo con la palabra de GH y etapa nueva APROBACION
-- ---------------------------------------------------------------------------------------------------
alter table public.aspirantes
  add column if not exists vacante_id    bigint references public.gh_vacantes(id) on delete set null,
  add column if not exists tipo          text not null default 'CONDUCTOR',
  add column if not exists cargo         text,
  add column if not exists area          text,
  add column if not exists motivo_estado text,                      -- valor de gh_listas HV_ESTADO (descartados)
  add column if not exists auto_negado   boolean not null default false,
  add column if not exists recibida      date;                      -- las que GH registra a mano: cuándo llegó
alter table public.aspirantes drop constraint if exists aspirantes_tipo_check;
alter table public.aspirantes add constraint aspirantes_tipo_check check (tipo in ('CONDUCTOR', 'ADMINISTRATIVO'));
alter table public.aspirantes drop constraint if exists aspirantes_etapa_check;
alter table public.aspirantes add constraint aspirantes_etapa_check
  check (etapa in ('DOCUMENTOS', 'ENTREVISTA', 'APROBACION', 'MANEJO', 'MEDICOS', 'POR_CONTRATAR', 'CONTRATADO', 'DESCARTADO'));
create index if not exists aspirantes_vacante_idx on public.aspirantes (vacante_id, etapa);

-- Cada hoja de vida del proceso apunta a su aspirante (si se elimina el aspirante, se va su hoja de vida)
alter table public.gh_hojas_vida
  add column if not exists aspirante_id bigint unique references public.aspirantes(id) on delete cascade;

-- Palabras nuevas de GH para los motivos (la lista se puede ampliar sin tocar código)
insert into public.gh_listas (lista, valor, grupo, orden) values
  ('HV_ESTADO', 'No cumple el perfil del cargo', 'NEGADA_GH', 18),
  ('HV_ESTADO', 'No pasó la entrevista o las psicotécnicas', 'NEGADA_GH', 19),
  ('HV_ESTADO', 'Antecedentes o multas pendientes', 'NEGADA_GH', 20),
  ('HV_ESTADO', 'Visita domiciliaria no favorable', 'NEGADA_GH', 21),
  ('HV_ESTADO', 'No asistió o no responde', 'RENUNCIO', 22)
on conflict (lista, valor) do nothing;

-- ---------------------------------------------------------------------------------------------------
-- 3) AYUDANTES (internos)
-- ---------------------------------------------------------------------------------------------------
-- "C1, C2 o C3"
create or replace function public._vac_lista(p text[]) returns text
language sql immutable as $$
  select case when coalesce(cardinality(p), 0) <= 1 then coalesce(p[1], '')
              else array_to_string(p[1:cardinality(p) - 1], ', ') || ' o ' || p[cardinality(p)] end
$$;

-- ¿Cumple los requisitos de la vacante? null = cumple; si no, el porqué (en palabras para el candidato).
-- p_estricto (link): un dato que falta cuenta como que no cumple. GH (a mano): solo se revisa lo que trae.
create or replace function public._vac_cumple(p_req jsonb, p_cat text, p_venc date, p_exp int, p_fn date, p_esc text,
                                              p_estricto boolean default true) returns text
language plpgsql stable set search_path = public as $$
declare
  v_hoy  date := (now() at time zone 'America/Bogota')::date;
  v_esc  text[] := array['PRIMARIA INCOMPLETA', 'PRIMARIA', 'SECUNDARIA INCOMPLETA', 'BACHILLER', 'TÉCNICO', 'TECNÓLOGO',
                         'PROFESIONAL', 'POSGRADO'];
  v_lic  text[];
  v_m    text[] := '{}';
  v_min  int;
  v_max  int;
  v_edad int;
  v_e    text;
begin
  p_req := coalesce(p_req, '{}'::jsonb);
  -- Licencia
  if jsonb_typeof(p_req -> 'licencias') = 'array' and jsonb_array_length(p_req -> 'licencias') > 0 then
    select array_agg(x order by x) into v_lic from jsonb_array_elements_text(p_req -> 'licencias') x;
    if nullif(btrim(coalesce(p_cat, '')), '') is null then
      if p_estricto then v_m := v_m || format('Para este cargo se pide licencia %s.', _vac_lista(v_lic)); end if;
    elsif not (upper(btrim(p_cat)) = any (v_lic)) then
      v_m := v_m || format('La licencia %s no sirve para este cargo: se pide %s.', upper(btrim(p_cat)), _vac_lista(v_lic));
    end if;
  end if;
  if coalesce(p_req ->> 'licencia_vigente', '') = 'true' and p_venc is not null and p_venc < v_hoy then
    v_m := v_m || format('La licencia está vencida desde el %s.', to_char(p_venc, 'DD/MM/YYYY'));
  end if;
  -- Experiencia
  v_min := nullif(p_req ->> 'experiencia_min', '')::int;
  if coalesce(v_min, 0) > 0 then
    if p_exp is null then
      if p_estricto then v_m := v_m || format('Para este cargo se piden al menos %s años de experiencia.', v_min); end if;
    elsif p_exp < v_min then
      v_m := v_m || format('Para este cargo se piden al menos %s años de experiencia (tiene %s).', v_min, p_exp);
    end if;
  end if;
  -- Edad
  v_min := nullif(p_req ->> 'edad_min', '')::int;
  v_max := nullif(p_req ->> 'edad_max', '')::int;
  if p_fn is not null and (v_min is not null or v_max is not null) then
    v_edad := extract(year from age(v_hoy, p_fn))::int;
    if (v_min is not null and v_edad < v_min) or (v_max is not null and v_edad > v_max) then
      v_m := v_m || case when v_min is not null and v_max is not null then format('Para este cargo la edad va de %s a %s años.', v_min, v_max)
                         when v_min is not null then format('Para este cargo se pide tener al menos %s años.', v_min)
                         else format('Para este cargo la edad máxima es %s años.', v_max) end;
    end if;
  end if;
  -- Estudios
  v_e := nullif(upper(btrim(coalesce(p_req ->> 'escolaridad_min', ''))), '');
  if v_e is not null and array_position(v_esc, v_e) is not null then
    if nullif(btrim(coalesce(p_esc, '')), '') is null then
      if p_estricto then v_m := v_m || format('Para este cargo se pide como mínimo: %s.', v_e); end if;
    elsif coalesce(array_position(v_esc, upper(btrim(p_esc))), 0) < array_position(v_esc, v_e) then
      v_m := v_m || format('Para este cargo se pide como mínimo: %s.', v_e);
    end if;
  end if;
  return case when cardinality(v_m) = 0 then null else array_to_string(v_m, ' ') end;
end $$;

-- Etapas en orden según el tipo de cargo (los administrativos no hacen prueba de manejo)
create or replace function public._asp_orden(p_tipo text) returns text[]
language sql immutable as $$
  select case when p_tipo = 'ADMINISTRATIVO'
              then array['DOCUMENTOS', 'ENTREVISTA', 'APROBACION', 'MEDICOS', 'POR_CONTRATAR']
              else array['DOCUMENTOS', 'ENTREVISTA', 'APROBACION', 'MANEJO', 'MEDICOS', 'POR_CONTRATAR'] end
$$;

-- Etapa del proceso → los 3 filtros y el resultado del libro de GH
--   Documentos/Entrevista = 1er filtro · Aprobación = 2º · Manejo/Médicos = 3er · Por contratar/Contratado = resultado
--   Descartado: los filtros de antes quedan «Aprobado» y el de la etapa donde se cayó lleva el motivo (y el resultado).
create or replace function public._asp_hv_filtros(p_etapa text, p_descarte text, p_estado text,
                                                  out f1 text, out f2 text, out f3 text, out res text)
language plpgsql immutable as $$
declare
  e   text := case when p_etapa = 'DESCARTADO' then coalesce(p_descarte, 'DOCUMENTOS') else p_etapa end;
  n   int;
  mot text := coalesce(nullif(btrim(coalesce(p_estado, '')), ''), 'No aprobado');
begin
  n := case e when 'DOCUMENTOS' then 1 when 'ENTREVISTA' then 1 when 'APROBACION' then 2
              when 'MANEJO' then 3 when 'MEDICOS' then 3 else 4 end;
  if n > 1 then f1 := 'Aprobado'; end if;
  if n > 2 then f2 := 'Aprobado'; end if;
  if n > 3 then f3 := 'Aprobado'; end if;
  if p_etapa = 'DESCARTADO' then
    if n = 1 then f1 := mot; elsif n = 2 then f2 := mot; elsif n = 3 then f3 := mot; end if;
    res := mot;
  elsif n = 4 then
    res := 'Aprobado';
  end if;
end $$;

-- La vacante para una inscripción del link: la que eligió o, sin vacante, la permanente de conductores
create or replace function public._vac_para_inscribir(p_vid text) returns public.gh_vacantes
language plpgsql stable security definer set search_path = public as $$
declare
  v     public.gh_vacantes;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_id  text := btrim(coalesce(p_vid, ''));
begin
  if v_id = '' then
    select * into v from gh_vacantes where permanente and tipo = 'CONDUCTOR';
    if v.id is null or v.estado <> 'ABIERTA' then
      raise exception 'En este momento no hay convocatoria abierta para conductores.';
    end if;
    return v;
  end if;
  if v_id !~ '^\d{1,12}$' then raise exception 'La vacante no es válida.'; end if;
  select * into v from gh_vacantes where id = v_id::bigint;
  if v.id is null then raise exception 'La vacante no es válida.'; end if;
  if v.estado <> 'ABIERTA' or (v.cierra_en is not null and v.cierra_en < v_hoy)
     or (v.cupos is not null and (select count(*) from aspirantes a where a.vacante_id = v.id and a.etapa = 'CONTRATADO') >= v.cupos) then
    raise exception 'Esa convocatoria ya cerró. Revisa las vacantes abiertas.';
  end if;
  return v;
end $$;

-- Queda NEGADO SOLO (no cumple el perfil): pasa a descartado en la etapa 1 con la palabra de GH y el porqué
create or replace function public._asp_negar_solo(p_id bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('app.aspirante_rpc', 'on', true);
  update aspirantes
     set etapa = 'DESCARTADO', etapa_descarte = 'DOCUMENTOS', motivo_estado = 'No cumple el perfil del cargo',
         motivo_descarte = left('No cumple el perfil: ' || p_motivo, 500), auto_negado = true
   where id = p_id;
  perform set_config('app.aspirante_rpc', 'off', true);
  insert into aspirante_historial (aspirante_id, accion, de_etapa, a_etapa, detalle, por)
  values (p_id, 'DESCARTO', 'DOCUMENTOS', 'DESCARTADO', left('Negado solo al inscribirse: ' || p_motivo, 500), 'sistema');
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 4) TRIGGERS
-- ---------------------------------------------------------------------------------------------------
-- 4a) Aspirantes (sql/77 + vacante): normaliza, sella y protege el orden del proceso
create or replace function public.aspirante_antes_guardar()
returns trigger language plpgsql set search_path to 'public' as $$
declare
  v_rpc boolean := coalesce(current_setting('app.aspirante_rpc', true), '') = 'on';
  v     public.gh_vacantes;
begin
  new.cedula := regexp_replace(coalesce(new.cedula, ''), '\D', '', 'g');
  if new.cedula = '' then raise exception 'La cédula es obligatoria.'; end if;
  new.nombre := upper(btrim(regexp_replace(coalesce(new.nombre, ''), '\s+', ' ', 'g')));
  new.actualizado_en := now();
  new.actualizado_por := coalesce(nullif(auth.jwt() ->> 'email', ''), new.actualizado_por);
  if tg_op = 'INSERT' then
    -- toda inscripción arranca en la etapa 1 (el orden lo llevan los RPC)
    new.etapa := 'DOCUMENTOS'; new.etapa_desde := now(); new.evaluaciones := '{}'::jsonb;
    new.perfil_id := null; new.contratado_en := null; new.motivo_descarte := null; new.etapa_descarte := null;
    new.motivo_estado := null; new.auto_negado := false;
    -- el cargo sale de la vacante (sin vacante: la convocatoria permanente de conductores)
    if new.vacante_id is null then
      select id into new.vacante_id from gh_vacantes where permanente and tipo = 'CONDUCTOR';
    end if;
    select * into v from gh_vacantes where id = new.vacante_id;
    if v.id is not null then new.tipo := v.tipo; new.cargo := v.cargo; new.area := v.area; end if;
    new.tipo := coalesce(new.tipo, 'CONDUCTOR');
    if new.recibida is not null and new.recibida > (now() at time zone 'America/Bogota')::date then
      raise exception 'La fecha en que llegó la hoja de vida no puede ser futura.';
    end if;
  else
    if new.etapa is distinct from old.etapa then
      -- la etapa solo cambia con los botones del proceso (dejan historial)
      if not v_rpc then
        raise exception 'La etapa se cambia con los botones del proceso (Aprobar / Descartar / Reabrir / Contratar).';
      end if;
      new.etapa_desde := now();
    end if;
    if not v_rpc and (new.motivo_estado is distinct from old.motivo_estado or new.auto_negado is distinct from old.auto_negado
        or new.vacante_id is distinct from old.vacante_id or new.tipo is distinct from old.tipo
        or new.cargo is distinct from old.cargo or new.area is distinct from old.area or new.recibida is distinct from old.recibida) then
      raise exception 'Ese dato se cambia con los botones del proceso.';
    end if;
  end if;
  return new;
end $$;

-- 4b) La hoja de vida del aspirante (gh_hojas_vida) sigue sola al proceso; cupos llenos → la vacante se cierra sola
create or replace function public.aspirante_hv_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  f       record;
  v_fecha date;
  v_obs   text;
begin
  if tg_op = 'UPDATE' and new.etapa is not distinct from old.etapa and new.etapa_descarte is not distinct from old.etapa_descarte
     and new.motivo_estado is not distinct from old.motivo_estado and new.motivo_descarte is not distinct from old.motivo_descarte
     and new.nombre is not distinct from old.nombre and new.cedula is not distinct from old.cedula
     and new.tipo is not distinct from old.tipo and new.cargo is not distinct from old.cargo
     and new.recibida is not distinct from old.recibida then
    return null;
  end if;
  select * into f from _asp_hv_filtros(new.etapa, new.etapa_descarte, new.motivo_estado);
  v_fecha := coalesce(new.recibida, (new.creado_en at time zone 'America/Bogota')::date);
  v_obs := case when new.etapa = 'DESCARTADO' then left(new.motivo_descarte, 500) end;
  perform set_config('app.asp_hv', 'on', true);
  update gh_hojas_vida
     set fecha_recibida = v_fecha, fecha_exacta = true, cedula = new.cedula, nombre = new.nombre, tipo = new.tipo,
         cargo = new.cargo, filtro1 = f.f1, filtro2 = f.f2, filtro3 = f.f3, resultado = f.res, observacion = v_obs
   where aspirante_id = new.id;
  if not found then
    insert into gh_hojas_vida (fecha_recibida, fecha_exacta, cedula, nombre, tipo, cargo, filtro1, filtro2, filtro3,
                               resultado, observacion, origen, creado_por, aspirante_id)
    values (v_fecha, true, new.cedula, new.nombre, new.tipo, new.cargo, f.f1, f.f2, f.f3, f.res, v_obs,
            case when new.origen = 'LINK' then 'LINK' else 'SELECCION' end,
            case when new.origen = 'LINK' then 'link de candidatos' else 'seleccion' end, new.id);
  end if;
  perform set_config('app.asp_hv', 'off', true);

  if tg_op = 'UPDATE' and new.etapa = 'CONTRATADO' and old.etapa <> 'CONTRATADO' and new.vacante_id is not null then
    update gh_vacantes v
       set estado = 'CERRADA', cerrada_en = now(), cerrada_por = 'sistema', motivo_cierre = 'Se llenaron los cupos'
     where v.id = new.vacante_id and v.estado = 'ABIERTA' and not v.permanente and v.cupos is not null
       and (select count(*) from aspirantes a where a.vacante_id = v.id and a.etapa = 'CONTRATADO') >= v.cupos;
  end if;
  return null;
end $$;
drop trigger if exists aspirante_hv_sync_trg on public.aspirantes;
create trigger aspirante_hv_sync_trg after insert or update on public.aspirantes
  for each row execute function public.aspirante_hv_sync();

-- 4c) gh_hojas_vida (sql/220 + guarda): la hoja de vida de un aspirante solo la cambia el proceso
create or replace function public.gh_hv_antes() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v      text;
  v_sync boolean := coalesce(current_setting('app.asp_hv', true), '') = 'on';
begin
  if tg_op = 'DELETE' then
    -- se deja borrar cuando se elimina el aspirante (cascada: el aspirante ya no está)
    if old.aspirante_id is not null and not v_sync and exists (select 1 from aspirantes where id = old.aspirante_id) then
      raise exception 'Esta hoja de vida va por el proceso de selección: se quita eliminando al aspirante en 🧑‍✈️ Aspirantes.';
    end if;
    return old;
  end if;
  if not v_sync then
    if tg_op = 'INSERT' and new.aspirante_id is not null then
      raise exception 'Las hojas de vida del proceso de selección se crean solas.';
    end if;
    if tg_op = 'UPDATE' then
      if old.aspirante_id is not null then
        raise exception 'Esta hoja de vida va por el proceso de selección: se cambia en 🧑‍✈️ Aspirantes.';
      end if;
      new.aspirante_id := old.aspirante_id;
    end if;
  end if;
  new.cedula := nullif(regexp_replace(coalesce(new.cedula, ''), '\D', '', 'g'), '');
  new.nombre := upper(btrim(regexp_replace(coalesce(new.nombre, ''), '\s+', ' ', 'g')));
  if new.nombre = '' then raise exception 'Falta el nombre de la persona.'; end if;
  if new.fecha_recibida is null then raise exception 'Falta la fecha en que llegó la hoja de vida.'; end if;
  if new.fecha_recibida > current_date + 1 then raise exception 'La fecha de la hoja de vida no puede ser futura.'; end if;
  new.filtro1 := nullif(btrim(new.filtro1), ''); new.filtro2 := nullif(btrim(new.filtro2), '');
  new.filtro3 := nullif(btrim(new.filtro3), ''); new.resultado := nullif(btrim(new.resultado), '');
  foreach v in array array[new.filtro1, new.filtro2, new.filtro3, new.resultado] loop
    if not _gh_en_lista('HV_ESTADO', v) then raise exception 'Estado de hoja de vida no válido: %', v; end if;
  end loop;
  if tg_op = 'INSERT' then
    new.creado_por := coalesce(auth.jwt() ->> 'email', new.creado_por);
    new.creado_en := now();
  else
    new.creado_por := old.creado_por; new.creado_en := old.creado_en; new.origen := old.origen;
    new.texto_original := old.texto_original;
    new.actualizado_por := auth.jwt() ->> 'email'; new.actualizado_en := now();
  end if;
  return new;
end $$;
drop trigger if exists gh_hv_antes_trg on public.gh_hojas_vida;
create trigger gh_hv_antes_trg before insert or update or delete on public.gh_hojas_vida
  for each row execute function public.gh_hv_antes();

-- 4d) Al contratar (sql/152): el área de la selección es la del cargo (antes siempre OPERATIVA)
create or replace function public.aspirante_contratado_hv()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare
  v_doc   jsonb := coalesce(new.evaluaciones -> 'DOCUMENTOS', '{}'::jsonb);
  v_chk   jsonb := coalesce(new.evaluaciones -> 'DOCUMENTOS' -> 'checks', '{}'::jsonb);
  v_fecha text  := nullif(left(coalesce(new.evaluaciones -> 'DOCUMENTOS' ->> 'en', ''), 10), '');
  v_ced   text;
  v_vid   bigint;
  v_sel   jsonb;
  v_res   text;
  v_fre   text;
  v_rev   text;
  e       text;
begin
  if new.etapa <> 'CONTRATADO' or old.etapa = 'CONTRATADO' or new.perfil_id is null then return null; end if;
  select cedula into v_ced from perfilsociodemografico where id = new.perfil_id;
  if v_ced is null then return null; end if;

  update perfilsociodemografico p set
    recomendado_por   = coalesce(p.recomendado_por, nullif(btrim(new.datos ->> 'referido_por'), '')),
    vinculado_antes   = coalesce(p.vinculado_antes, nullif(btrim(new.datos ->> 'trabajo_antes_apl'), '')),
    experiencia_anios = coalesce(p.experiencia_anios, new.experiencia_anios),
    empleos = case when jsonb_array_length(p.empleos) = 0 and coalesce(new.datos ->> 'ref_empresa', '') <> ''
                   then jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
                     'empresa', new.datos ->> 'ref_empresa', 'cargo', new.datos ->> 'ref_cargo',
                     'jefe', new.datos ->> 'ref_nombre_jefe', 'telefono', new.datos ->> 'ref_telefono_jefe',
                     'fecha_ingreso', new.datos ->> 'ref_fecha_ingreso', 'fecha_retiro', new.datos ->> 'ref_fecha_retiro',
                     'motivo_retiro', new.datos ->> 'ref_motivo_retiro')))
                   else p.empleos end
  where p.id = new.perfil_id;

  if coalesce(new.datos ->> 'declaracion_firma', '') like 'data:image/png;base64,%' then
    insert into perfil_firmas (cedula, firma, firmado_en, origen)
    values (v_ced, new.datos ->> 'declaracion_firma', new.creado_en, 'ASPIRANTE')
    on conflict (cedula) do nothing;
  end if;
  if coalesce(new.datos ->> 'foto_colaborador', '') like 'data:image/jpeg;base64,%' then
    insert into perfil_fotos (cedula, foto, tomada_en, origen)
    values (v_ced, new.datos ->> 'foto_colaborador', new.creado_en, 'ASPIRANTE')
    on conflict (cedula) do nothing;
  end if;
  -- Cédula: las fotos (no PDF) que subió como documento "cedula"; el lector las nombra frente/reverso
  select x ->> 'path' into v_fre
    from jsonb_array_elements(coalesce(new.adjuntos -> 'cedula', '[]'::jsonb)) with ordinality t(x, n)
   where x ->> 'path' ~* '\.(jpe?g|png|webp)$'
   order by (x ->> 'nombre') ilike '%reverso%', n limit 1;
  select x ->> 'path' into v_rev
    from jsonb_array_elements(coalesce(new.adjuntos -> 'cedula', '[]'::jsonb)) with ordinality t(x, n)
   where x ->> 'path' ~* '\.(jpe?g|png|webp)$' and x ->> 'path' is distinct from v_fre
   order by (x ->> 'nombre') ilike '%reverso%' desc, n limit 1;
  if v_fre is not null then
    insert into perfil_cedulas (cedula, frente_ruta, reverso_ruta, lectura, tomada_en, origen)
    values (v_ced, v_fre, v_rev, case when new.datos ->> 'cedula_lectura' in ('CODIGO', 'MRZ', 'NO') then new.datos ->> 'cedula_lectura' end,
            new.creado_en, 'ASPIRANTE')
    on conflict (cedula) do nothing;
  end if;

  select id into v_vid from perfil_vinculaciones
   where cedula = v_ced order by fecha_ingreso desc nulls last, id desc limit 1;
  if v_vid is null then return null; end if;
  v_sel := jsonb_build_object(
    'fecha', (now() at time zone 'America/Bogota')::date::text,
    'area', coalesce(nullif(btrim(coalesce(new.area, '')), ''), 'OPERATIVA'),
    'responsable', v_doc ->> 'por',
    'estado', 'APROBADO',
    'runt_licencia', nullif(btrim(new.datos ->> 'numero_licencia'), ''),
    'vinculado_antes', case when exists (select 1 from perfil_vinculaciones where cedula = v_ced and id <> v_vid) then 'SI' else 'NO' end,
    'motivo_retiro_anterior', (select novedad_retiro from perfil_vinculaciones where cedula = v_ced and id <> v_vid
                                order by fecha_ingreso desc nulls last, id desc limit 1),
    'aspirante_id', new.id);
  foreach e in array array['procuraduria', 'contraloria', 'policia', 'simit'] loop
    v_res := v_chk ->> e;
    continue when v_res is null or v_res not in ('OK', 'NO');
    v_sel := v_sel || jsonb_build_object(
      e || '_resultado', case
        when e = 'simit' then case when v_res = 'OK' then 'SIN MULTAS' else 'CON MULTAS PENDIENTES' end
        else case when v_res = 'OK' then 'SIN ANTECEDENTES' else 'CON ANTECEDENTES' end end,
      e || '_fecha', v_fecha);
  end loop;
  update perfil_vinculaciones set seleccion = jsonb_strip_nulls(v_sel) || seleccion where id = v_vid;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 5) LINK PÚBLICO: inscripción con vacante (sql/150 + vacante + requisitos que se revisan solos)
-- ---------------------------------------------------------------------------------------------------
create or replace function public.aspirante_inscribir(p_datos jsonb, p_acepta boolean)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_hoy    date := (now() at time zone 'America/Bogota')::date;
  v_ced    text := regexp_replace(coalesce(p_datos ->> 'cedula', ''), '\D', '', 'g');
  v_nom    text := upper(btrim(regexp_replace(coalesce(p_datos ->> 'nombre', ''), '\s+', ' ', 'g')));
  v_perfil text[] := public.aspirante_campos_perfil();
  v_extra  text[] := public.aspirante_campos_extra();
  v_json   jsonb;
  v_fn     date;
  v_cel    text;
  v_cat    text;
  v_venc   date;
  v_vac    public.gh_vacantes;
  v_motivo text;
  v_row    public.aspirantes;
begin
  if not coalesce(p_acepta, false) then
    raise exception 'Debes aceptar la autorización de tratamiento de datos personales.';
  end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then raise exception 'Datos no válidos.'; end if;
  if length(v_ced) < 5 or length(v_ced) > 12 then raise exception 'El número de cédula no es válido.'; end if;
  if length(v_nom) < 5 or length(v_nom) > 150 then raise exception 'Escribe tus apellidos y nombres completos.'; end if;

  -- Límites contra abuso del link público
  if (select count(1) from aspirantes where cedula = v_ced and creado_en > now() - interval '1 day') >= 3 then
    raise exception 'Ya recibimos tu inscripción hoy. Gestión Humana se comunicará contigo.';
  end if;
  if (select count(1) from aspirantes where creado_en > now() - interval '1 hour') >= 150 then
    raise exception 'Hay muchas inscripciones en este momento. Intenta de nuevo en unos minutos.';
  end if;

  -- La vacante que eligió (el link viejo no manda vacante: va a la convocatoria permanente de conductores)
  v_vac := public._vac_para_inscribir(p_datos ->> 'vacante_id');

  -- Solo campos permitidos (sueltos, listas de la hoja de vida y firma), con tope de largo
  v_json := public._hv_limpiar(p_datos, v_perfil || v_extra);

  -- Tipos de los campos del perfil (fechas, estrato)
  begin
    perform jsonb_populate_record(null::public.perfilsociodemografico,
      (select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) from jsonb_each(v_json) where key = any (v_perfil)));
  exception when others then
    raise exception 'Hay un dato con formato no válido. Revisa las fechas y el estrato.';
  end;

  v_fn := (v_json ->> 'fecha_nacimiento')::date;
  if v_fn is null or v_fn > (v_hoy - interval '18 years')::date or v_fn < (v_hoy - interval '80 years')::date then
    raise exception 'Revisa tu fecha de nacimiento (debes ser mayor de edad).';
  end if;
  v_cel := regexp_replace(coalesce(v_json ->> 'celular', ''), '\D', '', 'g');
  v_cel := regexp_replace(v_cel, '^57(3\d{9})$', '\1');
  if v_cel !~ '^3\d{9}$' then raise exception 'El celular debe tener 10 dígitos y empezar por 3.'; end if;
  v_json := v_json || jsonb_build_object('celular', v_cel);
  v_cat := nullif(upper(btrim(coalesce(v_json ->> 'categoria_licencia', ''))), '');
  if v_vac.tipo = 'CONDUCTOR' then
    if v_cat is null or v_cat not in ('A1','A2','B1','B2','B3','C1','C2','C3') then
      raise exception 'Indica la categoría de tu licencia de conducción.';
    end if;
    if (v_json ->> 'licencia_vencimiento') is null then
      raise exception 'Indica la fecha de vencimiento de tu licencia.';
    end if;
  elsif v_cat is not null and v_cat not in ('A1','A2','B1','B2','B3','C1','C2','C3') then
    raise exception 'La categoría de licencia no es válida.';
  end if;
  v_venc := (v_json ->> 'licencia_vencimiento')::date;
  if (v_json ->> 'experiencia_anios') is not null and (v_json ->> 'experiencia_anios') !~ '^\d{1,2}$' then
    raise exception 'Los años de experiencia deben ser un número.';
  end if;
  if exists (select 1 from aspirantes where cedula = v_ced and vacante_id = v_vac.id
               and etapa not in ('CONTRATADO', 'DESCARTADO')) then
    raise exception 'Ya tienes una inscripción en proceso para este cargo. Gestión Humana se comunicará contigo.';
  end if;

  -- ¿Cumple lo mínimo del cargo? (si no, igual queda inscrito: cuenta como hoja de vida recibida)
  v_motivo := public._vac_cumple(v_vac.requisitos, v_cat, v_venc, (v_json ->> 'experiencia_anios')::int, v_fn,
                                 v_json ->> 'escolaridad', true);

  insert into aspirantes (cedula, nombre, fecha_nacimiento, celular, correo, ciudad, categoria_licencia,
                          licencia_vencimiento, experiencia_anios, datos, origen, acepta_habeas, habeas_data_aceptado_en,
                          vacante_id)
  values (v_ced, v_nom, v_fn, v_cel, lower(v_json ->> 'correo'), upper(v_json ->> 'ciudad'), v_cat,
          v_venc, (v_json ->> 'experiencia_anios')::smallint,
          v_json || jsonb_strip_nulls(jsonb_build_object('categoria_licencia', v_cat)), 'LINK', true, now(), v_vac.id)
  returning * into v_row;

  insert into aspirante_historial (aspirante_id, accion, a_etapa, detalle, por)
  values (v_row.id, 'INSCRIPCION', 'DOCUMENTOS', 'Inscripción por el link público · ' || v_vac.cargo, 'aspirante');

  if v_motivo is not null then perform public._asp_negar_solo(v_row.id, v_motivo); end if;

  -- El token solo sirve para subir SUS documentos durante 3 horas
  return jsonb_build_object('ok', true, 'token', v_row.token_subida, 'cumple', v_motivo is null, 'motivo', v_motivo,
                            'cargo', v_vac.cargo);
end $$;

-- Vacantes abiertas para el link (sin nada de personas)
create or replace function public.gh_vacantes_publicas() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', v.id, 'tipo', v.tipo, 'cargo', v.cargo, 'area', v.area, 'descripcion', v.descripcion,
           'requisitos_texto', v.requisitos_texto, 'requisitos', v.requisitos, 'cierra_en', v.cierra_en,
           'permanente', v.permanente) order by v.permanente desc, v.creado_en desc), '[]'::jsonb)
    from gh_vacantes v
   where v.estado = 'ABIERTA'
     and (v.cierra_en is null or v.cierra_en >= (now() at time zone 'America/Bogota')::date)
     and (v.cupos is null or (select count(*) from aspirantes a where a.vacante_id = v.id and a.etapa = 'CONTRATADO') < v.cupos)
$$;

-- ---------------------------------------------------------------------------------------------------
-- 6) GESTIÓN HUMANA
-- ---------------------------------------------------------------------------------------------------
-- 6a) Crear o editar una vacante
create or replace function public.gh_vacante_guardar(p_id bigint, p_datos jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  cur     public.gh_vacantes;
  v_tipo  text;
  v_cargo text;
  v_area  text;
  v_desc  text;
  v_rtxt  text;
  v_cupos int;
  v_cierra date;
  r       jsonb;
  v_req   jsonb := '{}'::jsonb;
  v_lic   text[];
  v_t     text;
  v_n     int;
  v_n2    int;
  v_id    bigint;
  v_esc   text[] := array['PRIMARIA INCOMPLETA', 'PRIMARIA', 'SECUNDARIA INCOMPLETA', 'BACHILLER', 'TÉCNICO', 'TECNÓLOGO',
                          'PROFESIONAL', 'POSGRADO'];
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana manejan las vacantes.'; end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then raise exception 'Datos no válidos.'; end if;
  if p_id is not null then
    select * into cur from gh_vacantes where id = p_id for update;
    if cur.id is null then raise exception 'La vacante no existe.'; end if;
  end if;

  v_tipo := upper(btrim(coalesce(p_datos ->> 'tipo', cur.tipo, '')));
  if v_tipo not in ('CONDUCTOR', 'ADMINISTRATIVO') then raise exception 'Elija si el cargo es de conductor o administrativo.'; end if;
  if cur.permanente and v_tipo <> cur.tipo then raise exception 'La convocatoria permanente de conductores no cambia de tipo.'; end if;
  v_cargo := upper(btrim(regexp_replace(coalesce(p_datos ->> 'cargo', ''), '\s+', ' ', 'g')));
  if length(v_cargo) < 3 or length(v_cargo) > 80 then raise exception 'Escriba el cargo (de 3 a 80 letras).'; end if;
  v_area := nullif(upper(btrim(coalesce(p_datos ->> 'area', ''))), '');
  if length(v_area) > 60 then raise exception 'El área es demasiado larga.'; end if;
  v_desc := nullif(btrim(coalesce(p_datos ->> 'descripcion', '')), '');
  if length(v_desc) > 2000 then raise exception 'La descripción es demasiado larga (máximo 2.000 letras).'; end if;
  v_rtxt := nullif(btrim(coalesce(p_datos ->> 'requisitos_texto', '')), '');
  if length(v_rtxt) > 2000 then raise exception 'Los requisitos son demasiado largos (máximo 2.000 letras).'; end if;
  v_t := nullif(btrim(coalesce(p_datos ->> 'cupos', '')), '');
  if v_t is not null then
    if v_t !~ '^\d{1,3}$' or v_t::int < 1 or v_t::int > 500 then raise exception 'Los cupos van de 1 a 500 (vacío = sin límite).'; end if;
    v_cupos := v_t::int;
  end if;
  v_t := nullif(btrim(coalesce(p_datos ->> 'cierra_en', '')), '');
  if v_t is not null then
    begin v_cierra := v_t::date; exception when others then raise exception 'La fecha de cierre no es válida.'; end;
    if v_cierra is distinct from cur.cierra_en and v_cierra < v_hoy then raise exception 'La fecha de cierre ya pasó.'; end if;
    if v_cierra > v_hoy + 366 then raise exception 'La fecha de cierre es muy lejana (máximo un año).'; end if;
  end if;
  if cur.permanente then v_cupos := null; v_cierra := null; end if;

  -- Requisitos que se revisan solos (solo las llaves conocidas, con valores válidos)
  r := coalesce(p_datos -> 'requisitos', '{}'::jsonb);
  if jsonb_typeof(r) <> 'object' then raise exception 'Requisitos no válidos.'; end if;
  if jsonb_typeof(r -> 'licencias') = 'array' then
    select array_agg(distinct upper(btrim(x)) order by upper(btrim(x))) into v_lic from jsonb_array_elements_text(r -> 'licencias') x;
    if exists (select 1 from unnest(coalesce(v_lic, '{}')) l where l not in ('A1','A2','B1','B2','B3','C1','C2','C3')) then
      raise exception 'Categoría de licencia no válida.';
    end if;
    if cardinality(v_lic) > 0 then v_req := v_req || jsonb_build_object('licencias', to_jsonb(v_lic)); end if;
  elsif r ? 'licencias' and jsonb_typeof(r -> 'licencias') <> 'null' then
    raise exception 'Las licencias van en una lista.';
  end if;
  if coalesce(r ->> 'licencia_vigente', '') = 'true' then v_req := v_req || '{"licencia_vigente": true}'::jsonb; end if;
  foreach v_t in array array['experiencia_min', 'edad_min', 'edad_max'] loop
    continue when nullif(btrim(coalesce(r ->> v_t, '')), '') is null;
    if (r ->> v_t) !~ '^\d{1,2}$' then raise exception 'Revise los números de los requisitos (experiencia y edad).'; end if;
    v_n := (r ->> v_t)::int;
    if v_t = 'experiencia_min' and v_n > 40 then raise exception 'La experiencia mínima va de 0 a 40 años.'; end if;
    if v_t <> 'experiencia_min' and (v_n < 18 or v_n > 80) then raise exception 'La edad va de 18 a 80 años.'; end if;
    if v_n > 0 then v_req := v_req || jsonb_build_object(v_t, v_n); end if;
  end loop;
  v_n := (v_req ->> 'edad_min')::int; v_n2 := (v_req ->> 'edad_max')::int;
  if v_n is not null and v_n2 is not null and v_n > v_n2 then raise exception 'La edad mínima es mayor que la máxima.'; end if;
  v_t := nullif(upper(btrim(coalesce(r ->> 'escolaridad_min', ''))), '');
  if v_t is not null then
    if array_position(v_esc, v_t) is null then raise exception 'Nivel de estudios no válido.'; end if;
    v_req := v_req || jsonb_build_object('escolaridad_min', v_t);
  end if;

  if cur.id is null then
    insert into gh_vacantes (tipo, cargo, area, descripcion, requisitos, requisitos_texto, cupos, cierra_en, creado_por)
    values (v_tipo, v_cargo, v_area, v_desc, v_req, v_rtxt, v_cupos, v_cierra, v_email)
    returning id into v_id;
  else
    update gh_vacantes
       set tipo = v_tipo, cargo = v_cargo, area = v_area, descripcion = v_desc, requisitos = v_req,
           requisitos_texto = v_rtxt, cupos = v_cupos, cierra_en = v_cierra, actualizado_por = v_email, actualizado_en = now()
     where id = cur.id;
    v_id := cur.id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

-- 6b) Abrir o cerrar una vacante (la permanente de conductores no se cierra)
create or replace function public.gh_vacante_estado(p_id bigint, p_abrir boolean, p_motivo text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  cur     public.gh_vacantes;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana manejan las vacantes.'; end if;
  select * into cur from gh_vacantes where id = p_id for update;
  if cur.id is null then raise exception 'La vacante no existe.'; end if;
  if coalesce(p_abrir, false) then
    if cur.cierra_en is not null and cur.cierra_en < v_hoy then raise exception 'Cambie primero la fecha de cierre (ya pasó).'; end if;
    if cur.cupos is not null and (select count(*) from aspirantes a where a.vacante_id = cur.id and a.etapa = 'CONTRATADO') >= cur.cupos then
      raise exception 'Ya se llenaron los cupos: auméntelos para volver a abrirla.';
    end if;
    update gh_vacantes set estado = 'ABIERTA', cerrada_en = null, cerrada_por = null, motivo_cierre = null,
                           actualizado_por = v_email, actualizado_en = now()
     where id = cur.id;
  else
    if cur.permanente then raise exception 'La convocatoria de conductores es permanente: no se cierra (puede cambiar sus requisitos).'; end if;
    update gh_vacantes set estado = 'CERRADA', cerrada_en = now(), cerrada_por = v_email,
                           motivo_cierre = left(nullif(btrim(coalesce(p_motivo, '')), ''), 300)
     where id = cur.id;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 6c) Registrar a mano una hoja de vida que llegó por papel, WhatsApp, correo o referido
create or replace function public.aspirante_registrar(p_datos jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_email  text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_hoy    date := (now() at time zone 'America/Bogota')::date;
  v_ced    text := regexp_replace(coalesce(p_datos ->> 'cedula', ''), '\D', '', 'g');
  v_nom    text := upper(btrim(regexp_replace(coalesce(p_datos ->> 'nombre', ''), '\s+', ' ', 'g')));
  v_org    text := upper(btrim(coalesce(p_datos ->> 'origen', '')));
  v_vid    text := btrim(coalesce(p_datos ->> 'vacante_id', ''));
  v_obs    text := nullif(btrim(coalesce(p_datos ->> 'observacion', '')), '');
  v_perfil text[] := public.aspirante_campos_perfil();
  v_vac    public.gh_vacantes;
  v_json   jsonb;
  v_rec    date;
  v_fn     date;
  v_cel    text;
  v_cat    text;
  v_venc   date;
  v_motivo text;
  v_row    public.aspirantes;
begin
  if not es_talento_humano() then raise exception 'Solo Gestión Humana registra hojas de vida.'; end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then raise exception 'Datos no válidos.'; end if;
  if length(v_ced) < 5 or length(v_ced) > 12 then raise exception 'El número de cédula no es válido.'; end if;
  if length(v_nom) < 5 or length(v_nom) > 150 then raise exception 'Escriba los apellidos y nombres completos.'; end if;
  if v_org not in ('PAPEL', 'WHATSAPP', 'CORREO', 'REFERIDO', 'PORTAL', 'OTRO') then
    raise exception 'Indique por dónde llegó la hoja de vida.';
  end if;
  if length(v_obs) > 500 then raise exception 'La observación es demasiado larga.'; end if;
  begin
    v_rec := nullif(btrim(coalesce(p_datos ->> 'recibida', '')), '')::date;
  exception when others then raise exception 'La fecha en que llegó no es válida.';
  end;
  v_rec := coalesce(v_rec, v_hoy);
  if v_rec > v_hoy or v_rec < v_hoy - 400 then raise exception 'Revise la fecha en que llegó la hoja de vida.'; end if;
  -- La vacante (puede estar cerrada: la hoja de vida llegó cuando estaba abierta)
  if v_vid = '' then
    select * into v_vac from gh_vacantes where permanente and tipo = 'CONDUCTOR';
  elsif v_vid ~ '^\d{1,12}$' then
    select * into v_vac from gh_vacantes where id = v_vid::bigint;
  end if;
  if v_vac.id is null then raise exception 'Elija la vacante.'; end if;

  v_json := public._hv_limpiar(p_datos, v_perfil || public.aspirante_campos_extra());
  begin
    perform jsonb_populate_record(null::public.perfilsociodemografico,
      (select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) from jsonb_each(v_json) where key = any (v_perfil)));
  exception when others then
    raise exception 'Hay un dato con formato no válido. Revise las fechas.';
  end;
  v_fn := (v_json ->> 'fecha_nacimiento')::date;
  if v_fn is not null and (v_fn > (v_hoy - interval '18 years')::date or v_fn < (v_hoy - interval '80 years')::date) then
    raise exception 'Revise la fecha de nacimiento (debe ser mayor de edad).';
  end if;
  v_cel := nullif(regexp_replace(regexp_replace(coalesce(v_json ->> 'celular', ''), '\D', '', 'g'), '^57(3\d{9})$', '\1'), '');
  if v_cel is not null and v_cel !~ '^3\d{9}$' then raise exception 'El celular debe tener 10 dígitos y empezar por 3.'; end if;
  v_cat := nullif(upper(btrim(coalesce(v_json ->> 'categoria_licencia', ''))), '');
  if v_cat is not null and v_cat not in ('A1','A2','B1','B2','B3','C1','C2','C3') then
    raise exception 'La categoría de licencia no es válida.';
  end if;
  v_venc := (v_json ->> 'licencia_vencimiento')::date;
  if (v_json ->> 'experiencia_anios') is not null and (v_json ->> 'experiencia_anios') !~ '^\d{1,2}$' then
    raise exception 'Los años de experiencia deben ser un número.';
  end if;
  if exists (select 1 from aspirantes where cedula = v_ced and vacante_id = v_vac.id
               and etapa not in ('CONTRATADO', 'DESCARTADO')) then
    raise exception 'Esa persona ya está en proceso para este cargo.';
  end if;

  -- Solo se revisa lo que GH trajo (lo que falta no la niega)
  v_motivo := public._vac_cumple(v_vac.requisitos, v_cat, v_venc, (v_json ->> 'experiencia_anios')::int, v_fn,
                                 v_json ->> 'escolaridad', false);
  v_json := v_json - 'celular' - 'categoria_licencia' || jsonb_strip_nulls(jsonb_build_object('celular', v_cel, 'categoria_licencia', v_cat));

  insert into aspirantes (cedula, nombre, fecha_nacimiento, celular, correo, ciudad, categoria_licencia, licencia_vencimiento,
                          experiencia_anios, datos, origen, acepta_habeas, vacante_id, recibida, visto)
  values (v_ced, v_nom, v_fn, v_cel, lower(v_json ->> 'correo'), upper(v_json ->> 'ciudad'), v_cat, v_venc,
          (v_json ->> 'experiencia_anios')::smallint, v_json, v_org, false, v_vac.id, v_rec, true)
  returning * into v_row;
  insert into aspirante_historial (aspirante_id, accion, a_etapa, detalle, por)
  values (v_row.id, 'INSCRIPCION', 'DOCUMENTOS',
          left('Registrada por Gestión Humana · llegó por ' || lower(v_org) || ' el ' || to_char(v_rec, 'DD/MM/YYYY')
               || coalesce(' · ' || v_obs, ''), 500), v_email);
  if v_motivo is not null then perform public._asp_negar_solo(v_row.id, v_motivo); end if;
  return jsonb_build_object('ok', true, 'id', v_row.id, 'cumple', v_motivo is null, 'motivo', v_motivo);
end $$;

-- 6d) Guardar el avance de la etapa actual (sql/77 + APROBACION)
create or replace function public.aspirante_guardar_evaluacion(p_id bigint, p_evaluacion jsonb)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  a       public.aspirantes;
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
begin
  if not public.es_talento_humano() then raise exception 'Solo Gestión Humana gestiona el proceso de aspirantes.'; end if;
  select * into a from aspirantes where id = p_id for update;
  if a.id is null then raise exception 'El aspirante no existe.'; end if;
  if a.etapa not in ('DOCUMENTOS','ENTREVISTA','APROBACION','MANEJO','MEDICOS') then
    raise exception 'El aspirante está en %: no hay etapa para calificar.', a.etapa;
  end if;
  if p_evaluacion is null or jsonb_typeof(p_evaluacion) <> 'object' then raise exception 'Evaluación no válida.'; end if;
  update aspirantes
     set evaluaciones = evaluaciones || jsonb_build_object(a.etapa,
           coalesce(evaluaciones -> a.etapa, '{}'::jsonb) || (p_evaluacion - 'resultado' - 'por' - 'en')
           || jsonb_build_object('guardado_por', v_email, 'guardado_en', now())),
         visto = true
   where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- 6e) Aprobar la etapa (pasa a la siguiente según el tipo de cargo) o descartar con la palabra de GH
create or replace function public.aspirante_decidir(
  p_id bigint, p_aprobar boolean, p_evaluacion jsonb default null, p_motivo text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  a       public.aspirantes;
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_orden text[];
  v_sig   text;
  v_ev    jsonb;
  v_apr   boolean := coalesce(p_aprobar, false);
  v_mot   text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_est   text;
  v_grp   text;
begin
  if not public.es_talento_humano() then raise exception 'Solo Gestión Humana gestiona el proceso de aspirantes.'; end if;
  select * into a from aspirantes where id = p_id for update;
  if a.id is null then raise exception 'El aspirante no existe.'; end if;
  v_orden := public._asp_orden(a.tipo);

  if v_apr then
    if a.etapa = 'POR_CONTRATAR' or array_position(v_orden, a.etapa) is null then
      raise exception 'El aspirante está en %: no hay etapa para aprobar.', a.etapa;
    end if;
    v_sig := v_orden[array_position(v_orden, a.etapa) + 1];
  else
    if array_position(v_orden, a.etapa) is null then
      raise exception 'El aspirante está en %: no se puede descartar.', a.etapa;
    end if;
    if v_mot is null then raise exception 'Escribe el motivo del descarte.'; end if;
    -- «Palabra de GH · detalle»: la palabra va a los indicadores; texto libre cuenta como «No aprobado»
    v_est := btrim(split_part(v_mot, ' · ', 1));
    select l.grupo into v_grp from gh_listas l where l.lista = 'HV_ESTADO' and l.valor = v_est and l.activo;
    if v_grp is null or v_grp in ('APROBADO', 'PENDIENTE') then v_est := 'No aprobado'; end if;
    v_sig := 'DESCARTADO';
  end if;

  v_ev := coalesce(a.evaluaciones -> a.etapa, '{}'::jsonb)
          || coalesce(case when jsonb_typeof(p_evaluacion) = 'object' then p_evaluacion - 'resultado' - 'por' - 'en' end, '{}'::jsonb)
          || jsonb_build_object('resultado', case when v_apr then 'APROBADO' else 'NO APROBADO' end, 'por', v_email, 'en', now());

  perform set_config('app.aspirante_rpc', 'on', true);
  update aspirantes
     set etapa = v_sig,
         evaluaciones = evaluaciones || jsonb_build_object(a.etapa, v_ev),
         motivo_descarte = case when v_apr then null else left(v_mot, 500) end,
         etapa_descarte  = case when v_apr then null else a.etapa end,
         motivo_estado   = case when v_apr then null else v_est end,
         auto_negado     = false,
         visto = true
   where id = p_id;
  perform set_config('app.aspirante_rpc', 'off', true);

  insert into aspirante_historial (aspirante_id, accion, de_etapa, a_etapa, detalle, por)
  values (p_id, case when v_apr then 'APROBO' else 'DESCARTO' end, a.etapa, v_sig,
          case when v_apr then nullif(btrim(coalesce(p_evaluacion ->> 'observacion', '')), '') else left(v_mot, 500) end, v_email);
  return jsonb_build_object('ok', true, 'etapa', v_sig);
end $$;

-- 6f) Reabrir un descartado (vuelve a la etapa donde se descartó; quita el motivo de GH)
create or replace function public.aspirante_reabrir(p_id bigint)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  a       public.aspirantes;
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_sig   text;
begin
  if not public.es_talento_humano() then raise exception 'Solo Gestión Humana gestiona el proceso de aspirantes.'; end if;
  select * into a from aspirantes where id = p_id for update;
  if a.id is null then raise exception 'El aspirante no existe.'; end if;
  if a.etapa <> 'DESCARTADO' then raise exception 'Solo se reabre un aspirante DESCARTADO.'; end if;
  v_sig := coalesce(a.etapa_descarte, 'DOCUMENTOS');
  if array_position(public._asp_orden(a.tipo), v_sig) is null then v_sig := 'DOCUMENTOS'; end if;

  perform set_config('app.aspirante_rpc', 'on', true);
  update aspirantes
     set etapa = v_sig, motivo_descarte = null, etapa_descarte = null, motivo_estado = null, auto_negado = false,
         evaluaciones = case when evaluaciones ? v_sig
                             then evaluaciones || jsonb_build_object(v_sig, (evaluaciones -> v_sig) - 'resultado' - 'por' - 'en')
                             else evaluaciones end
   where id = p_id;
  perform set_config('app.aspirante_rpc', 'off', true);

  insert into aspirante_historial (aspirante_id, accion, de_etapa, a_etapa, detalle, por)
  values (p_id, 'REABRIO', 'DESCARTADO', v_sig,
          left('Descartado antes por: ' || coalesce(a.motivo_descarte, '—') || case when a.auto_negado then ' (negado solo)' else '' end, 500),
          v_email);
  return jsonb_build_object('ok', true, 'etapa', v_sig);
end $$;

-- 6g) CONTRATAR (sql/77 + tipo de cargo de la vacante) → crea o reactiva la persona en el Perfil sociodemográfico
create or replace function public.aspirante_contratar(
  p_id bigint, p_fecha_ingreso date, p_cargo text default null, p_tipo_contrato text default null,
  p_salario numeric default null, p_area text default null, p_codigo text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  a       public.aspirantes;
  cur     public.perfilsociodemografico;
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  v_tipo  text;
  v_json  jsonb;
  v_cols  text;
  v_pid   bigint;
  v_reing boolean := false;
  v_docs  jsonb;
begin
  if not public.es_talento_humano() then raise exception 'Solo Gestión Humana gestiona el proceso de aspirantes.'; end if;
  select * into a from aspirantes where id = p_id for update;
  if a.id is null then raise exception 'El aspirante no existe.'; end if;
  if a.etapa <> 'POR_CONTRATAR' then
    raise exception 'Solo se contrata a quien pasó los 3 filtros (está en %).', a.etapa;
  end if;
  if p_fecha_ingreso is null then raise exception 'Indica la fecha de ingreso.'; end if;
  if p_fecha_ingreso > v_hoy + 90 or p_fecha_ingreso < v_hoy - 90 then
    raise exception 'Revisa la fecha de ingreso.';
  end if;
  if p_salario is not null and p_salario < 0 then raise exception 'El salario no es válido.'; end if;
  v_tipo := coalesce(a.tipo, 'CONDUCTOR');

  -- Datos del perfil que trajo la inscripción + los del contrato
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into v_json
    from jsonb_each(a.datos) where key = any (public.aspirante_campos_perfil());
  v_json := v_json || jsonb_strip_nulls(jsonb_build_object(
    'cedula', a.cedula, 'nombre', a.nombre, 'fecha_nacimiento', a.fecha_nacimiento,
    'celular', a.celular, 'correo', a.correo,
    'categoria_licencia', a.categoria_licencia, 'licencia_vencimiento', a.licencia_vencimiento,
    'tipo', v_tipo, 'estado', 'ACTIVO', 'fecha_ingreso', p_fecha_ingreso,
    'cargo', coalesce(nullif(upper(btrim(p_cargo)), ''), nullif(btrim(coalesce(a.cargo, '')), ''), 'CONDUCTOR'),
    'tipo_contrato', nullif(upper(btrim(p_tipo_contrato)), ''),
    'salario', p_salario,
    'area', coalesce(nullif(upper(btrim(p_area)), ''), nullif(btrim(coalesce(a.area, '')), ''),
                     case when v_tipo = 'CONDUCTOR' then 'OPERATIVA' end),
    'codigo', nullif(btrim(p_codigo), ''),
    'habeas_data_aceptado_en', a.habeas_data_aceptado_en));
  -- Documentos de la inscripción (bucket `aspirantes`) quedan referenciados en la ficha
  v_docs := jsonb_build_object('aspirante_' || a.id,
    jsonb_build_object('bucket', 'aspirantes', 'inscrito_en', a.creado_en, 'archivos', a.adjuntos));

  select * into cur from perfilsociodemografico where cedula = a.cedula for update;
  if cur.id is not null then
    if cur.estado = 'ACTIVO' then
      raise exception 'La cédula % ya está ACTIVA en el Perfil sociodemográfico (%).', a.cedula, cur.tipo;
    end if;
    if cur.fecha_ingreso is not null and p_fecha_ingreso <= cur.fecha_ingreso then
      raise exception 'Ya trabajó en APL: la fecha de ingreso debe ser posterior a su ingreso anterior (%).',
        to_char(cur.fecha_ingreso, 'DD/MM/YYYY');
    end if;
    v_reing := true;
    v_json := v_json || jsonb_build_object('tipo_ingreso', 'REINGRESO', 'fecha_retiro', null, 'novedad_retiro', null,
                                           'adjuntos', cur.adjuntos || v_docs);
  else
    v_json := v_json || jsonb_build_object('tipo_ingreso', 'NUEVO', 'origen', 'ASPIRANTES', 'adjuntos', v_docs);
  end if;

  -- Solo columnas reales y escribibles del perfil (las llaves propias del proceso se quedan en aspirantes)
  select string_agg(quote_ident(c.column_name), ', ' order by c.ordinal_position) into v_cols
    from information_schema.columns c
   where c.table_schema = 'public' and c.table_name = 'perfilsociodemografico'
     and c.is_generated = 'NEVER' and c.is_identity = 'NO'
     and v_json ? c.column_name;

  if v_reing then
    -- El trigger del perfil ve INACTIVO → ACTIVO con ingreso posterior y crea la vinculación REINGRESO
    execute format('update public.perfilsociodemografico set (%s) = (select %s from jsonb_populate_record(null::public.perfilsociodemografico, $1)) where id = $2',
                   v_cols, v_cols) using v_json, cur.id;
    v_pid := cur.id;
  else
    -- El trigger del perfil crea la vinculación NUEVO
    execute format('insert into public.perfilsociodemografico (%s) select %s from jsonb_populate_record(null::public.perfilsociodemografico, $1) returning id',
                   v_cols, v_cols) into v_pid using v_json;
  end if;

  perform set_config('app.aspirante_rpc', 'on', true);
  update aspirantes set etapa = 'CONTRATADO', perfil_id = v_pid, contratado_en = now(), visto = true where id = p_id;
  perform set_config('app.aspirante_rpc', 'off', true);

  insert into aspirante_historial (aspirante_id, accion, de_etapa, a_etapa, detalle, por)
  values (p_id, 'CONTRATO', 'POR_CONTRATAR', 'CONTRATADO',
          case when v_reing then 'REINGRESO' else 'NUEVO' end || ' · ingreso ' || to_char(p_fecha_ingreso, 'DD/MM/YYYY'), v_email);
  return jsonb_build_object('ok', true, 'perfil_id', v_pid, 'reingreso', v_reing);
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 7) Cronograma (sql/221): las inscripciones del portal ya están en gh_hojas_vida → no contarlas dos veces
-- ---------------------------------------------------------------------------------------------------
do $$
declare
  d text;
  a text := '(select count(*) from aspirantes a where (a.creado_en';
  b text := '(select count(*) from aspirantes a where not exists (select 1 from gh_hojas_vida x where x.aspirante_id = a.id) and (a.creado_en';
  n int;
begin
  d := pg_get_functiondef('public.gh_crono_datos(integer)'::regprocedure);
  n := (length(d) - length(replace(d, a, ''))) / length(a);
  if n = 1 then
    execute replace(d, a, b);
  elsif not (n = 0 and position(b in d) > 0) then
    raise exception 'gh_crono_datos cambió (aparece % veces): revisar antes de aplicar.', n;
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 8) Lo que ya existía: vacante de conductores y su hoja de vida (hoy no hay aspirantes; queda por si acaso)
-- ---------------------------------------------------------------------------------------------------
do $$
begin
  perform set_config('app.aspirante_rpc', 'on', true);
  update public.aspirantes a
     set vacante_id = v.id, tipo = 'CONDUCTOR', cargo = coalesce(a.cargo, v.cargo), area = coalesce(a.area, v.area)
    from public.gh_vacantes v
   where v.permanente and v.tipo = 'CONDUCTOR' and a.vacante_id is null;
  perform set_config('app.aspirante_rpc', 'off', true);
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 9) Permisos (Supabase concede EXECUTE a anon por defecto en funciones nuevas: se quita explícitamente)
-- ---------------------------------------------------------------------------------------------------
revoke all on function public._vac_lista(text[]) from public, anon, authenticated;
revoke all on function public._vac_cumple(jsonb, text, date, int, date, text, boolean) from public, anon, authenticated;
revoke all on function public._asp_orden(text) from public, anon, authenticated;
revoke all on function public._asp_hv_filtros(text, text, text) from public, anon, authenticated;
revoke all on function public._vac_para_inscribir(text) from public, anon, authenticated;
revoke all on function public._asp_negar_solo(bigint, text) from public, anon, authenticated;
revoke all on function public.aspirante_hv_sync() from public, anon, authenticated;
revoke all on function public.aspirante_antes_guardar() from public, anon, authenticated;
revoke all on function public.gh_hv_antes() from public, anon, authenticated;
revoke all on function public.aspirante_contratado_hv() from public, anon, authenticated;

revoke all on function public.aspirante_inscribir(jsonb, boolean) from public;
grant execute on function public.aspirante_inscribir(jsonb, boolean) to anon, authenticated;
revoke all on function public.gh_vacantes_publicas() from public;
grant execute on function public.gh_vacantes_publicas() to anon, authenticated;

revoke all on function public.gh_vacante_guardar(bigint, jsonb) from public, anon;
revoke all on function public.gh_vacante_estado(bigint, boolean, text) from public, anon;
revoke all on function public.aspirante_registrar(jsonb) from public, anon;
revoke all on function public.aspirante_guardar_evaluacion(bigint, jsonb) from public, anon;
revoke all on function public.aspirante_decidir(bigint, boolean, jsonb, text) from public, anon;
revoke all on function public.aspirante_reabrir(bigint) from public, anon;
revoke all on function public.aspirante_contratar(bigint, date, text, text, numeric, text, text) from public, anon;
grant execute on function public.gh_vacante_guardar(bigint, jsonb) to authenticated;
grant execute on function public.gh_vacante_estado(bigint, boolean, text) to authenticated;
grant execute on function public.aspirante_registrar(jsonb) to authenticated;
grant execute on function public.aspirante_guardar_evaluacion(bigint, jsonb) to authenticated;
grant execute on function public.aspirante_decidir(bigint, boolean, jsonb, text) to authenticated;
grant execute on function public.aspirante_reabrir(bigint) to authenticated;
grant execute on function public.aspirante_contratar(bigint, date, text, text, numeric, text, text) to authenticated;
