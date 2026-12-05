-- ============================================================================================
-- 232) 🧭 EVALUACIÓN DE CONOCIMIENTO DE RUTAS (formato del Sistema Integrado de Gestión)
--
-- Pedido (04/12/2026): «este formato lo necesitamos digitalizar para que se pueda organizar por parte de los
-- jefes de ruta». El formato en papel tiene: identificación, modalidad, hasta 12 puntos de referencia, 5 casos
-- de orientación al usuario (50 puntos), 6 criterios de conocimiento de la ruta (50 puntos), la consolidación
-- con los errores críticos y las firmas.
--
-- CÓMO FUNCIONA
--   1) QUIÉN EVALÚA: administración y las personas que el administrador designe (evr_evaluadores). El formato
--      dice «el Coordinador de Planeación de Rutas o la persona que la compañía designe formalmente». La app no
--      tiene un rol de jefe de ruta: se designa a la persona, tenga el rol que tenga (monitor, coordinador…).
--   2) PROGRAMAR: el jefe de ruta deja lista la evaluación (persona, ruta, fecha, tipo, a quién le toca y, si
--      quiere, los destinos de las 5 preguntas). Queda «Por aplicar».
--   3) APLICAR: en el celular, la tableta o el computador, sección por sección. La base suma los puntos y decide
--      el resultado: APROBADO con 80 o más y SIN error crítico; con un error crítico es NO APROBADO aunque sume 100.
--   4) CERRAR: exige lo que pide el papel y las firmas en pantalla de la persona evaluada y de quien evalúa.
--      Cerrada no se cambia: si hubo un error se ANULA con el motivo (no se borra) y se hace otra. La firma de
--      Gerencia (si aplica) se puede poner después, desde una cuenta de administración.
--   5) INFORMACIÓN VIGENTE DE LA RUTA (evr_fichas): lo que Planeación de Rutas tiene como cierto de cada ruta
--      (terminales, recorrido, puntos de control, paraderos, particularidades y lugares de referencia). Al aplicar,
--      quien evalúa la tiene a la vista para calificar «contrastando con la información vigente».
--
-- Nota del formato en papel: en el punto 5 (consolidación) los nombres están cruzados. El punto 3 es
-- ORIENTACIÓN AL USUARIO y el punto 4 es CONOCIMIENTO DE LA RUTA; aquí van con su nombre correcto.
-- Las tablas solo se LEEN (RLS); todo lo que escribe pasa por las funciones de abajo.
-- ============================================================================================
set lock_timeout = '5s';

-- 1) Quién evalúa ---------------------------------------------------------------------------------------------
create table if not exists public.evr_evaluadores (
  perfil_id      uuid primary key references public.perfiles(id) on delete cascade,
  designado_en   timestamptz not null default now(),
  designado_por  text
);
comment on table public.evr_evaluadores is
  'Personas designadas para aplicar la evaluación de conocimiento de rutas (además de administración). sql/232';

create or replace function public.es_evaluador_rutas()
returns boolean language sql stable security definer set search_path = public as $$
  select public.es_admin()
      or exists (select 1 from public.evr_evaluadores e join public.perfiles p on p.id = e.perfil_id
                  where e.perfil_id = auth.uid() and p.activo);
$$;
revoke all on function public.es_evaluador_rutas() from public, anon;
grant execute on function public.es_evaluador_rutas() to authenticated;

-- 2) La información vigente de cada ruta ---------------------------------------------------------------------
create table if not exists public.evr_fichas (
  ruta_id           bigint primary key references public.rutas(id) on delete cascade,
  origen            text,
  destino           text,
  terminales        text,
  variantes         text,
  recorrido_ida     text,
  recorrido_regreso text,
  puntos_control    text,
  paraderos         text,
  particularidades  text,
  lugares           jsonb not null default '[]'::jsonb,   -- [{lugar, tipo, sector, sentido, orientar}]
  actualizado_en    timestamptz not null default now(),
  actualizado_por   text
);
comment on table public.evr_fichas is
  'Información vigente de cada ruta (Planeación de Rutas) para calificar la evaluación de conocimiento. sql/232';

-- 3) Las evaluaciones ------------------------------------------------------------------------------------------
create table if not exists public.evr_evaluaciones (
  id                  bigserial primary key,
  estado              text not null default 'PROGRAMADA',
  -- identificación
  cedula              text not null,
  nombre              text not null,
  cargo               text not null,
  en_personal         boolean not null default false,   -- la cédula está en el Perfil o en Conductores SONAR
  fecha               date not null,
  ruta_id             bigint references public.rutas(id) on delete set null,
  ruta                text not null,                    -- el nombre, por si la ruta cambia o se borra
  variante            text,
  variante_otra       text,
  sentido             text,
  tipo                text not null,
  sede                text,
  evaluador_id        uuid,                             -- a quién le toca; al cerrar, quien la aplicó y firmó
  evaluador_nombre    text,
  nota_programa       text,
  -- 1. modalidad
  modalidades         text[] not null default '{}',
  -- 2. puntos de referencia (hasta 12) + observaciones
  puntos              jsonb not null default '[]'::jsonb,
  puntos_obs          text,
  -- 3. orientación al usuario (5 casos de 0 a 10)
  casos               jsonb not null default '[]'::jsonb,
  -- 4. conocimiento de la ruta (6 criterios: 8, 8, 8, 8, 10, 8)
  criterios           jsonb not null default '[]'::jsonb,
  -- 5. consolidación (la calcula la base)
  pts_orientacion     int,
  pts_conocimiento    int,
  total               int,
  error_critico       boolean,
  errores             text[] not null default '{}',
  error_desc          text,
  resultado           text,
  observaciones       text,
  -- 6. firmas (PNG en data URI, como las entregas de actividades)
  pide_gerencia       boolean not null default false,
  gerencia_nombre     text,
  firma_evaluado      text,
  firma_evaluador     text,
  firma_gerencia      text,
  gerencia_firmo_en   timestamptz,
  gerencia_firmo_por  text,
  -- ciclo
  cerrada_en          timestamptz,
  cerrada_por         text,
  anulada_en          timestamptz,
  anulada_por         text,
  anulada_motivo      text,
  creado_en           timestamptz not null default now(),
  creado_por          text,
  actualizado_en      timestamptz not null default now(),
  actualizado_por     text,
  constraint evr_estado_chk    check (estado in ('PROGRAMADA', 'EN_CURSO', 'CERRADA', 'ANULADA')),
  constraint evr_cargo_chk     check (cargo in ('CONDUCTOR', 'GESTOR', 'DESPACHADOR')),
  constraint evr_variante_chk  check (variante is null or variante in ('PRINCIPAL', 'ALTERNA', 'OTRA')),
  constraint evr_sentido_chk   check (sentido is null or sentido in ('IDA', 'REGRESO', 'AMBOS')),
  constraint evr_tipo_chk      check (tipo in ('INGRESO', 'REINDUCCION', 'CAMBIO_RUTA', 'SEGUIMIENTO')),
  constraint evr_resultado_chk check (resultado is null or resultado in ('APROBADO', 'NO_APROBADO'))
);
create index if not exists evr_eval_fecha_idx  on public.evr_evaluaciones (fecha desc, id desc);
create index if not exists evr_eval_cedula_idx on public.evr_evaluaciones (cedula);
create index if not exists evr_eval_ruta_idx   on public.evr_evaluaciones (ruta_id);
create index if not exists evr_eval_abiertas_idx on public.evr_evaluaciones (estado) where estado in ('PROGRAMADA', 'EN_CURSO');
comment on table public.evr_evaluaciones is
  'Evaluación de conocimiento de rutas (formato del SIG). Se escribe solo con evr_guardar / evr_anular / evr_firmar_gerencia. sql/232';

-- 4) Lectura: administración y quienes evalúan -----------------------------------------------------------------
alter table public.evr_evaluadores  enable row level security;
alter table public.evr_fichas       enable row level security;
alter table public.evr_evaluaciones enable row level security;
revoke all on public.evr_evaluadores, public.evr_fichas, public.evr_evaluaciones from public, anon, authenticated;
grant select on public.evr_evaluadores, public.evr_fichas, public.evr_evaluaciones to authenticated;
drop policy if exists evr_evaluadores_ver on public.evr_evaluadores;
create policy evr_evaluadores_ver on public.evr_evaluadores for select to authenticated using ((select public.es_evaluador_rutas()));
drop policy if exists evr_fichas_ver on public.evr_fichas;
create policy evr_fichas_ver on public.evr_fichas for select to authenticated using ((select public.es_evaluador_rutas()));
drop policy if exists evr_evaluaciones_ver on public.evr_evaluaciones;
create policy evr_evaluaciones_ver on public.evr_evaluaciones for select to authenticated using ((select public.es_evaluador_rutas()));

-- 5) Ayudas internas -------------------------------------------------------------------------------------------
create or replace function public._evr_txt(p text, p_max int)
returns text language sql immutable as $$
  select nullif(left(btrim(coalesce(p, '')), p_max), '');
$$;
revoke all on function public._evr_txt(text, int) from public, anon, authenticated;

-- El cargo del Perfil → el del formato (solo es una sugerencia: quien programa lo puede cambiar)
create or replace function public._evr_cargo(p text)
returns text language sql immutable as $$
  select case when upper(coalesce(p, '')) like '%CONDUCTOR%' then 'CONDUCTOR'
              when upper(coalesce(p, '')) like '%GESTOR%' then 'GESTOR'
              when upper(coalesce(p, '')) like '%DESPACH%' then 'DESPACHADOR' end;
$$;
revoke all on function public._evr_cargo(text) from public, anon, authenticated;

-- 6) Contexto de la pantalla -----------------------------------------------------------------------------------
create or replace function public.evr_contexto()
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
declare v_admin boolean := public.es_admin(); v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public.es_evaluador_rutas() then return jsonb_build_object('ok', false); end if;
  return jsonb_build_object(
    'ok', true,
    'admin', v_admin,
    'hoy', v_hoy,
    'yo', (select jsonb_build_object('id', p.id, 'nombre', p.nombre) from public.perfiles p where p.id = auth.uid()),
    'rutas', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'nombre', r.nombre) order by r.nombre)
                         from public.rutas r), '[]'::jsonb),
    'evaluadores', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'rol', p.rol, 'activo', p.activo,
                                                                 'designado_en', e.designado_en) order by p.nombre)
                               from public.evr_evaluadores e join public.perfiles p on p.id = e.perfil_id), '[]'::jsonb),
    -- Solo administración designa: a ella le llega la lista de cuentas activas (sin afiliados ni portería)
    'candidatos', case when v_admin then coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'rol', p.rol) order by p.nombre)
                                                     from public.perfiles p
                                                    where p.activo and coalesce(p.rol, '') not in ('afiliado', 'vigilante', 'sin_acceso')), '[]'::jsonb)
                       else '[]'::jsonb end,
    -- El aviso del menú: lo que ya debió aplicarse (a quien mira; administración ve todo)
    'pendientes', (select count(1) from public.evr_evaluaciones e
                    where e.estado in ('PROGRAMADA', 'EN_CURSO') and e.fecha <= v_hoy
                      and (v_admin or e.evaluador_id = auth.uid())));
end $fn$;
revoke all on function public.evr_contexto() from public, anon;
grant execute on function public.evr_contexto() to authenticated;

-- 7) Buscar a la persona por la cédula: primero el Perfil, después Conductores SONAR ---------------------------
create or replace function public.evr_buscar_persona(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
declare v_ced text := regexp_replace(coalesce(p_cedula, ''), '[^0-9]', '', 'g'); p record; c record; v_hist jsonb;
begin
  if not public.es_evaluador_rutas() then return jsonb_build_object('ok', false, 'error', 'No autorizado.'); end if;
  if length(v_ced) < 5 or length(v_ced) > 12 then
    return jsonb_build_object('ok', false, 'error', 'Escribe la cédula completa (solo números).');
  end if;
  select coalesce(jsonb_agg(h order by h.fecha desc, h.id desc), '[]'::jsonb) into v_hist
    from (select e.id, e.fecha, e.ruta, e.tipo, e.estado, e.resultado, e.total
            from public.evr_evaluaciones e where e.cedula = v_ced
           order by e.fecha desc, e.id desc limit 10) h;

  select cedula, nombre, cargo, estado into p from public.perfilsociodemografico where cedula = v_ced limit 1;
  if p.cedula is not null then
    return jsonb_build_object('ok', true, 'encontrado', true, 'fuente', 'PERFIL', 'cedula', v_ced, 'nombre', p.nombre,
      'cargo_perfil', p.cargo, 'estado', p.estado, 'cargo', public._evr_cargo(p.cargo), 'historial', v_hist);
  end if;
  select nombre, status into c from public.conductores_sonar
   where regexp_replace(coalesce(cedula, ''), '[^0-9]', '', 'g') = v_ced
   order by (status = 'ENABLED') desc limit 1;
  if c.nombre is not null then
    return jsonb_build_object('ok', true, 'encontrado', true, 'fuente', 'SONAR', 'cedula', v_ced, 'nombre', c.nombre,
      'cargo_perfil', 'Conductor en SONAR', 'estado', case when c.status = 'ENABLED' then 'ACTIVO' else 'INACTIVO' end,
      'cargo', 'CONDUCTOR', 'historial', v_hist);
  end if;
  return jsonb_build_object('ok', true, 'encontrado', false, 'cedula', v_ced, 'historial', v_hist);
end $fn$;
revoke all on function public.evr_buscar_persona(text) from public, anon;
grant execute on function public.evr_buscar_persona(text) to authenticated;

-- 8) Guardar (programar, avanzar o cerrar) ---------------------------------------------------------------------
--    p_datos: {cedula, nombre, cargo, fecha, ruta_id, variante, variante_otra, sentido, tipo, sede, evaluador_id,
--              nota_programa, modalidades[], puntos[], puntos_obs, casos[5], criterios[6], error_critico, errores[],
--              error_desc, observaciones, pide_gerencia, gerencia_nombre, firma_evaluado, firma_evaluador}
--    Las firmas solo cuentan al CERRAR (p_cerrar = true): firman lo que quedó, no un borrador.
create or replace function public.evr_guardar(p_id bigint, p_datos jsonb, p_cerrar boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
  d jsonb := coalesce(p_datos, '{}'::jsonb);
  r public.evr_evaluaciones%rowtype;
  v_yo uuid := auth.uid();
  v_yo_nombre text;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_max int[] := array[8, 8, 8, 8, 10, 8];
  v_ced text; v_nombre text; v_cargo text; v_en_personal boolean := false;
  v_fecha date; v_ruta_id bigint; v_ruta text; v_tipo text; v_variante text; v_variante_otra text;
  v_sentido text; v_sede text; v_eval_id uuid; v_eval_nombre text;
  v_mods text[]; v_puntos jsonb := '[]'::jsonb; v_casos jsonb := '[]'::jsonb; v_crit jsonb := '[]'::jsonb;
  v_err_crit boolean; v_errores text[]; v_err_desc text;
  v_po int := 0; v_pc int := 0; v_falta_po boolean := false; v_falta_pc boolean := false;
  v_total int; v_res text; v_estado text; v_algo boolean := false;
  v_firma_ev text; v_firma_ed text; v_pide_ger boolean; v_ger_nombre text;
  v_faltan text[] := '{}'; v_otro bigint; v_id bigint;
  x jsonb; i int; v_p int; v_dest text; v_resp text;
  p record; c record;
begin
  if not public.es_evaluador_rutas() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y las personas designadas evalúan rutas.');
  end if;
  select nombre into v_yo_nombre from public.perfiles where id = v_yo;
  if p_id is not null then
    select * into r from public.evr_evaluaciones where id = p_id for update;
    if not found then return jsonb_build_object('ok', false, 'error', format('No existe la evaluación # %s.', p_id)); end if;
    if r.estado = 'CERRADA' then
      return jsonb_build_object('ok', false, 'error', format('La evaluación # %s ya está cerrada y no se cambia. Si hubo un error, anúlala con el motivo y haz otra.', p_id));
    end if;
    if r.estado = 'ANULADA' then
      return jsonb_build_object('ok', false, 'error', format('La evaluación # %s está anulada.', p_id));
    end if;
  end if;

  -- Identificación --------------------------------------------------------------
  v_ced := regexp_replace(coalesce(d ->> 'cedula', ''), '[^0-9]', '', 'g');
  if length(v_ced) < 5 or length(v_ced) > 12 then
    return jsonb_build_object('ok', false, 'error', 'Escribe la cédula de la persona evaluada (solo números).');
  end if;
  select cedula, nombre into p from public.perfilsociodemografico where cedula = v_ced limit 1;
  if p.cedula is not null then
    v_nombre := p.nombre; v_en_personal := true;
  else
    select nombre into c from public.conductores_sonar
     where regexp_replace(coalesce(cedula, ''), '[^0-9]', '', 'g') = v_ced order by (status = 'ENABLED') desc limit 1;
    if c.nombre is not null then v_nombre := c.nombre; v_en_personal := true;
    else v_nombre := upper(public._evr_txt(d ->> 'nombre', 120)); end if;
  end if;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el Perfil ni en Conductores SONAR: escribe el nombre completo.');
  end if;
  v_cargo := upper(coalesce(d ->> 'cargo', ''));
  if v_cargo not in ('CONDUCTOR', 'GESTOR', 'DESPACHADOR') then
    return jsonb_build_object('ok', false, 'error', 'Marca el cargo evaluado: conductor, gestor de servicio o despachador.');
  end if;
  begin v_fecha := (d ->> 'fecha')::date; exception when others then v_fecha := null; end;
  if v_fecha is null or v_fecha < date '2020-01-01' or v_fecha > v_hoy + 366 then
    return jsonb_build_object('ok', false, 'error', 'Revisa la fecha de la evaluación.');
  end if;
  v_ruta_id := case when (d ->> 'ruta_id') ~ '^[0-9]{1,12}$' then (d ->> 'ruta_id')::bigint end;
  select nombre into v_ruta from public.rutas where id = v_ruta_id;
  if v_ruta is null then return jsonb_build_object('ok', false, 'error', 'Escoge la ruta evaluada.'); end if;
  v_tipo := upper(coalesce(d ->> 'tipo', ''));
  if v_tipo not in ('INGRESO', 'REINDUCCION', 'CAMBIO_RUTA', 'SEGUIMIENTO') then
    return jsonb_build_object('ok', false, 'error', 'Marca el tipo de evaluación: ingreso, reinducción, cambio de ruta o seguimiento.');
  end if;
  v_variante := upper(nullif(d ->> 'variante', ''));
  if v_variante is not null and v_variante not in ('PRINCIPAL', 'ALTERNA', 'OTRA') then v_variante := null; end if;
  v_variante_otra := case when v_variante = 'OTRA' then public._evr_txt(d ->> 'variante_otra', 80) end;
  v_sentido := upper(nullif(d ->> 'sentido', ''));
  if v_sentido is not null and v_sentido not in ('IDA', 'REGRESO', 'AMBOS') then v_sentido := null; end if;
  v_sede := public._evr_txt(d ->> 'sede', 120);

  -- A quién le toca. Al cerrar, queda quien la aplicó y firmó.
  begin v_eval_id := nullif(d ->> 'evaluador_id', '')::uuid; exception when others then v_eval_id := null; end;
  if p_cerrar then v_eval_id := v_yo;
  elsif v_eval_id is null then v_eval_id := coalesce(r.evaluador_id, v_yo);
  end if;
  if v_eval_id is distinct from v_yo
     and not exists (select 1 from public.evr_evaluadores e join public.perfiles pp on pp.id = e.perfil_id where e.perfil_id = v_eval_id and pp.activo)
     and not exists (select 1 from public.perfiles pp where pp.id = v_eval_id and pp.rol = 'admin' and pp.activo) then
    return jsonb_build_object('ok', false, 'error', 'Esa persona no está designada para evaluar rutas.');
  end if;
  select nombre into v_eval_nombre from public.perfiles where id = v_eval_id;

  -- 1. Modalidad -----------------------------------------------------------------
  v_mods := array(select distinct upper(m) from jsonb_array_elements_text(
                    case when jsonb_typeof(d -> 'modalidades') = 'array' then d -> 'modalidades' else '[]'::jsonb end) m
                   where upper(m) in ('ESCRITA', 'ORAL', 'RECORRIDO', 'ATENCION') order by 1);

  -- 2. Puntos de referencia (las filas sin lugar no cuentan) ------------------------
  if jsonb_typeof(d -> 'puntos') = 'array' then
    for x in select value from jsonb_array_elements(d -> 'puntos') loop
      if jsonb_typeof(x) <> 'object' or public._evr_txt(x ->> 'lugar', 150) is null then continue; end if;
      v_puntos := v_puntos || jsonb_build_array(jsonb_build_object(
        'lugar', public._evr_txt(x ->> 'lugar', 150),
        'tipo', case when upper(x ->> 'tipo') in ('SALUD', 'EDUCACION', 'COMERCIO', 'INSTITUCIONAL', 'OTRO') then upper(x ->> 'tipo') end,
        'sector', public._evr_txt(x ->> 'sector', 120),
        'sentido', case when upper(x ->> 'sentido') in ('IDA', 'REGRESO') then upper(x ->> 'sentido') end,
        'orientar', public._evr_txt(x ->> 'orientar', 400)));
    end loop;
  end if;
  if jsonb_array_length(v_puntos) > 12 then
    return jsonb_build_object('ok', false, 'error', 'El formato pide hasta 12 puntos de referencia.');
  end if;
  if jsonb_array_length(v_puntos) > 0 then v_algo := true; end if;

  -- 3. Orientación al usuario: 5 casos de 0 a 10 ------------------------------------
  for i in 0..4 loop
    x := d -> 'casos' -> i;
    if x is null or jsonb_typeof(x) <> 'object' then x := '{}'::jsonb; end if;
    v_p := null;
    if nullif(x ->> 'puntaje', '') is not null then
      if (x ->> 'puntaje') !~ '^[0-9]{1,2}$' or (x ->> 'puntaje')::int > 10 then
        return jsonb_build_object('ok', false, 'error', format('El puntaje del caso %s (punto 3) va de 0 a 10.', i + 1));
      end if;
      v_p := (x ->> 'puntaje')::int;
    end if;
    v_dest := public._evr_txt(x ->> 'destino', 150);
    v_resp := public._evr_txt(x ->> 'respuesta', 2000);
    v_casos := v_casos || jsonb_build_array(jsonb_build_object('destino', v_dest, 'respuesta', v_resp, 'puntaje', v_p));
    if v_p is null then v_falta_po := true; else v_po := v_po + v_p; v_algo := true; end if;
    if v_resp is not null then v_algo := true; end if;
    if p_cerrar then
      if v_dest is null then v_faltan := v_faltan || format('el destino del caso %s', i + 1); end if;
      if v_resp is null then v_faltan := v_faltan || format('la respuesta del caso %s', i + 1); end if;
      if v_p is null then v_faltan := v_faltan || format('el puntaje del caso %s', i + 1); end if;
    end if;
  end loop;

  -- 4. Conocimiento de la ruta: 6 criterios ---------------------------------------
  for i in 1..6 loop
    x := d -> 'criterios' -> (i - 1);
    if x is null or jsonb_typeof(x) <> 'object' then x := '{}'::jsonb; end if;
    v_p := null;
    if nullif(x ->> 'obtenido', '') is not null then
      if (x ->> 'obtenido') !~ '^[0-9]{1,2}$' or (x ->> 'obtenido')::int > v_max[i] then
        return jsonb_build_object('ok', false, 'error', format('El criterio %s del punto 4 va de 0 a %s.', i, v_max[i]));
      end if;
      v_p := (x ->> 'obtenido')::int;
    end if;
    v_crit := v_crit || jsonb_build_array(jsonb_build_object('obtenido', v_p));
    if v_p is null then
      v_falta_pc := true;
      if p_cerrar then v_faltan := v_faltan || format('el criterio %s del punto 4', i); end if;
    else v_pc := v_pc + v_p; v_algo := true; end if;
  end loop;

  -- 5. Consolidación: la base decide --------------------------------------------
  v_err_crit := case when lower(d ->> 'error_critico') in ('true', 'false') then (d ->> 'error_critico')::boolean end;
  v_errores := array(select distinct upper(e) from jsonb_array_elements_text(
                       case when jsonb_typeof(d -> 'errores') = 'array' then d -> 'errores' else '[]'::jsonb end) e
                      where upper(e) in ('RECORRIDO', 'DESTINO', 'MANIOBRA', 'CONTROL', 'SENTIDO') order by 1);
  if v_err_crit is not true then v_errores := '{}'; end if;
  v_err_desc := case when v_err_crit then public._evr_txt(d ->> 'error_desc', 1000) end;
  if v_err_crit is not null then v_algo := true; end if;
  v_total := v_po + v_pc;
  v_res := case when v_err_crit then 'NO_APROBADO'
                when v_err_crit is null or v_falta_po or v_falta_pc then null
                when v_total >= 80 then 'APROBADO' else 'NO_APROBADO' end;

  -- 6. Firmas (solo al cerrar) -----------------------------------------------------
  v_pide_ger := coalesce(lower(d ->> 'pide_gerencia') = 'true', false);
  v_ger_nombre := public._evr_txt(d ->> 'gerencia_nombre', 120);
  if p_cerrar then
    v_firma_ev := nullif(d ->> 'firma_evaluado', '');
    v_firma_ed := nullif(d ->> 'firma_evaluador', '');
    if v_firma_ev is not null and (v_firma_ev !~ '^data:image/png;base64,' or length(v_firma_ev) > 400000) then
      return jsonb_build_object('ok', false, 'error', 'La firma de la persona evaluada no es válida: bórrala y vuelve a firmar.');
    end if;
    if v_firma_ed is not null and (v_firma_ed !~ '^data:image/png;base64,' or length(v_firma_ed) > 400000) then
      return jsonb_build_object('ok', false, 'error', 'La firma de quien evalúa no es válida: bórrala y vuelve a firmar.');
    end if;
    if v_variante is null then v_faltan := v_faltan || 'la variante'::text; end if;
    if v_variante = 'OTRA' and v_variante_otra is null then v_faltan := v_faltan || 'cuál es la otra variante'::text; end if;
    if v_sentido is null then v_faltan := v_faltan || 'el sentido evaluado'::text; end if;
    if coalesce(array_length(v_mods, 1), 0) = 0 then v_faltan := v_faltan || 'la modalidad de evaluación'::text; end if;
    if v_err_crit is null then v_faltan := v_faltan || 'si se presentó error crítico (sí o no)'::text; end if;
    if v_err_crit and coalesce(array_length(v_errores, 1), 0) = 0 then v_faltan := v_faltan || 'cuál fue el error crítico'::text; end if;
    if v_err_crit and v_err_desc is null then v_faltan := v_faltan || 'la descripción del error crítico'::text; end if;
    if v_fecha > v_hoy then v_faltan := v_faltan || 'la fecha: no puede ser posterior a hoy'::text; end if;
    if v_firma_ev is null then v_faltan := v_faltan || 'la firma de la persona evaluada'::text; end if;
    if v_firma_ed is null then v_faltan := v_faltan || 'la firma de quien evalúa'::text; end if;
    if coalesce(array_length(v_faltan, 1), 0) > 0 then
      return jsonb_build_object('ok', false, 'error', 'Para cerrar falta: ' || array_to_string(v_faltan, ', ') || '.', 'faltan', to_jsonb(v_faltan));
    end if;
  end if;

  -- Una sola evaluación abierta por persona y ruta ---------------------------------
  select e.id into v_otro from public.evr_evaluaciones e
   where e.cedula = v_ced and e.ruta_id = v_ruta_id and e.estado in ('PROGRAMADA', 'EN_CURSO')
     and e.id is distinct from p_id limit 1;
  if v_otro is not null then
    return jsonb_build_object('ok', false, 'error',
      format('%s ya tiene una evaluación abierta de la ruta %s (# %s): ábrela en vez de crear otra.', v_nombre, v_ruta, v_otro), 'id_abierta', v_otro);
  end if;

  v_estado := case when p_cerrar then 'CERRADA' when v_algo then 'EN_CURSO' else 'PROGRAMADA' end;
  if p_id is null then
    insert into public.evr_evaluaciones (estado, cedula, nombre, cargo, en_personal, fecha, ruta_id, ruta, variante, variante_otra,
      sentido, tipo, sede, evaluador_id, evaluador_nombre, nota_programa, modalidades, puntos, puntos_obs, casos, criterios,
      pts_orientacion, pts_conocimiento, total, error_critico, errores, error_desc, resultado, observaciones,
      pide_gerencia, gerencia_nombre, firma_evaluado, firma_evaluador, cerrada_en, cerrada_por, creado_por, actualizado_por)
    values (v_estado, v_ced, v_nombre, v_cargo, v_en_personal, v_fecha, v_ruta_id, v_ruta, v_variante, v_variante_otra,
      v_sentido, v_tipo, v_sede, v_eval_id, v_eval_nombre, public._evr_txt(d ->> 'nota_programa', 500), v_mods, v_puntos,
      public._evr_txt(d ->> 'puntos_obs', 1000), v_casos, v_crit, v_po, v_pc, v_total, v_err_crit, v_errores, v_err_desc, v_res,
      public._evr_txt(d ->> 'observaciones', 2000), v_pide_ger, v_ger_nombre, v_firma_ev, v_firma_ed,
      case when p_cerrar then now() end, case when p_cerrar then coalesce(v_yo_nombre, auth.email()) end,
      coalesce(v_yo_nombre, auth.email()), coalesce(v_yo_nombre, auth.email()))
    returning id into v_id;
  else
    update public.evr_evaluaciones set
      estado = v_estado, cedula = v_ced, nombre = v_nombre, cargo = v_cargo, en_personal = v_en_personal, fecha = v_fecha,
      ruta_id = v_ruta_id, ruta = v_ruta, variante = v_variante, variante_otra = v_variante_otra, sentido = v_sentido,
      tipo = v_tipo, sede = v_sede, evaluador_id = v_eval_id, evaluador_nombre = v_eval_nombre,
      nota_programa = public._evr_txt(d ->> 'nota_programa', 500), modalidades = v_mods, puntos = v_puntos,
      puntos_obs = public._evr_txt(d ->> 'puntos_obs', 1000), casos = v_casos, criterios = v_crit,
      pts_orientacion = v_po, pts_conocimiento = v_pc, total = v_total, error_critico = v_err_crit, errores = v_errores,
      error_desc = v_err_desc, resultado = v_res, observaciones = public._evr_txt(d ->> 'observaciones', 2000),
      pide_gerencia = v_pide_ger, gerencia_nombre = v_ger_nombre,
      firma_evaluado = case when p_cerrar then v_firma_ev end, firma_evaluador = case when p_cerrar then v_firma_ed end,
      cerrada_en = case when p_cerrar then now() end, cerrada_por = case when p_cerrar then coalesce(v_yo_nombre, auth.email()) end,
      actualizado_en = now(), actualizado_por = coalesce(v_yo_nombre, auth.email())
    where id = p_id;
    v_id := p_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'estado', v_estado, 'nombre', v_nombre, 'en_personal', v_en_personal,
    'pts_orientacion', v_po, 'pts_conocimiento', v_pc, 'total', v_total, 'resultado', v_res);
end $fn$;
revoke all on function public.evr_guardar(bigint, jsonb, boolean) from public, anon;
grant execute on function public.evr_guardar(bigint, jsonb, boolean) to authenticated;

-- 9) Anular (no se borra: queda el rastro) ---------------------------------------------------------------------
create or replace function public.evr_anular(p_id bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare r public.evr_evaluaciones%rowtype; v_motivo text := public._evr_txt(p_motivo, 500);
begin
  if not public.es_evaluador_rutas() then return jsonb_build_object('ok', false, 'error', 'No autorizado.'); end if;
  if v_motivo is null or length(v_motivo) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se anula (mínimo 10 letras): queda en el registro.');
  end if;
  select * into r from public.evr_evaluaciones where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe esa evaluación.'); end if;
  if r.estado = 'ANULADA' then return jsonb_build_object('ok', false, 'error', 'Ya estaba anulada.'); end if;
  if r.estado = 'CERRADA' and not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Una evaluación cerrada solo la anula administración.');
  end if;
  update public.evr_evaluaciones
     set estado = 'ANULADA', anulada_en = now(), anulada_motivo = v_motivo,
         anulada_por = coalesce((select nombre from public.perfiles where id = auth.uid()), auth.email()),
         actualizado_en = now()
   where id = p_id;
  return jsonb_build_object('ok', true);
end $fn$;
revoke all on function public.evr_anular(bigint, text) from public, anon;
grant execute on function public.evr_anular(bigint, text) to authenticated;

-- 10) Firma de Gerencia General (si aplica): después de cerrar, desde una cuenta de administración --------------
create or replace function public.evr_firmar_gerencia(p_id bigint, p_firma text, p_nombre text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare r public.evr_evaluaciones%rowtype; v_nombre text := public._evr_txt(p_nombre, 120);
begin
  if not public.es_admin() then return jsonb_build_object('ok', false, 'error', 'La firma de Gerencia se pone desde una cuenta de administración.'); end if;
  if coalesce(p_firma, '') !~ '^data:image/png;base64,' or length(p_firma) > 400000 then
    return jsonb_build_object('ok', false, 'error', 'Falta la firma.');
  end if;
  if v_nombre is null then return jsonb_build_object('ok', false, 'error', 'Escribe el nombre de quien firma por Gerencia.'); end if;
  select * into r from public.evr_evaluaciones where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe esa evaluación.'); end if;
  if r.estado <> 'CERRADA' then return jsonb_build_object('ok', false, 'error', 'Gerencia firma cuando la evaluación ya está cerrada.'); end if;
  if r.firma_gerencia is not null then return jsonb_build_object('ok', false, 'error', 'Gerencia ya firmó esta evaluación.'); end if;
  update public.evr_evaluaciones
     set pide_gerencia = true, firma_gerencia = p_firma, gerencia_nombre = v_nombre, gerencia_firmo_en = now(),
         gerencia_firmo_por = coalesce((select nombre from public.perfiles where id = auth.uid()), auth.email()), actualizado_en = now()
   where id = p_id;
  return jsonb_build_object('ok', true);
end $fn$;
revoke all on function public.evr_firmar_gerencia(bigint, text, text) from public, anon;
grant execute on function public.evr_firmar_gerencia(bigint, text, text) to authenticated;

-- 11) Información vigente de la ruta (la mantiene Planeación de Rutas / los jefes de ruta) ---------------------
create or replace function public.evr_ficha_guardar(p_ruta_id bigint, p_datos jsonb)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare d jsonb := coalesce(p_datos, '{}'::jsonb); v_lug jsonb := '[]'::jsonb; x jsonb;
begin
  if not public.es_evaluador_rutas() then return jsonb_build_object('ok', false, 'error', 'No autorizado.'); end if;
  if not exists (select 1 from public.rutas where id = p_ruta_id) then
    return jsonb_build_object('ok', false, 'error', 'No existe esa ruta.');
  end if;
  if jsonb_typeof(d -> 'lugares') = 'array' then
    for x in select value from jsonb_array_elements(d -> 'lugares') loop
      if jsonb_typeof(x) <> 'object' or public._evr_txt(x ->> 'lugar', 150) is null then continue; end if;
      v_lug := v_lug || jsonb_build_array(jsonb_build_object(
        'lugar', public._evr_txt(x ->> 'lugar', 150),
        'tipo', case when upper(x ->> 'tipo') in ('SALUD', 'EDUCACION', 'COMERCIO', 'INSTITUCIONAL', 'OTRO') then upper(x ->> 'tipo') end,
        'sector', public._evr_txt(x ->> 'sector', 120),
        'sentido', case when upper(x ->> 'sentido') in ('IDA', 'REGRESO', 'AMBOS') then upper(x ->> 'sentido') end,
        'orientar', public._evr_txt(x ->> 'orientar', 400)));
    end loop;
  end if;
  if jsonb_array_length(v_lug) > 80 then
    return jsonb_build_object('ok', false, 'error', 'Son demasiados lugares para una ruta (máximo 80).');
  end if;
  insert into public.evr_fichas as f (ruta_id, origen, destino, terminales, variantes, recorrido_ida, recorrido_regreso,
    puntos_control, paraderos, particularidades, lugares, actualizado_en, actualizado_por)
  values (p_ruta_id, public._evr_txt(d ->> 'origen', 200), public._evr_txt(d ->> 'destino', 200),
    public._evr_txt(d ->> 'terminales', 1000), public._evr_txt(d ->> 'variantes', 1000),
    public._evr_txt(d ->> 'recorrido_ida', 4000), public._evr_txt(d ->> 'recorrido_regreso', 4000),
    public._evr_txt(d ->> 'puntos_control', 2000), public._evr_txt(d ->> 'paraderos', 4000),
    public._evr_txt(d ->> 'particularidades', 4000), v_lug, now(),
    coalesce((select nombre from public.perfiles where id = auth.uid()), auth.email()))
  on conflict (ruta_id) do update set
    origen = excluded.origen, destino = excluded.destino, terminales = excluded.terminales, variantes = excluded.variantes,
    recorrido_ida = excluded.recorrido_ida, recorrido_regreso = excluded.recorrido_regreso,
    puntos_control = excluded.puntos_control, paraderos = excluded.paraderos, particularidades = excluded.particularidades,
    lugares = excluded.lugares, actualizado_en = excluded.actualizado_en, actualizado_por = excluded.actualizado_por;
  return jsonb_build_object('ok', true, 'lugares', jsonb_array_length(v_lug));
end $fn$;
revoke all on function public.evr_ficha_guardar(bigint, jsonb) from public, anon;
grant execute on function public.evr_ficha_guardar(bigint, jsonb) to authenticated;

-- 12) Designar o quitar a quien evalúa (solo administración) ----------------------------------------------------
create or replace function public.evr_evaluador_poner(p_perfil uuid, p_poner boolean)
returns jsonb language plpgsql security definer set search_path = public as $fn$
begin
  if not public.es_admin() then return jsonb_build_object('ok', false, 'error', 'Solo administración designa quién evalúa.'); end if;
  if p_poner then
    if not exists (select 1 from public.perfiles where id = p_perfil and activo) then
      return jsonb_build_object('ok', false, 'error', 'Esa cuenta no existe o está inactiva.');
    end if;
    insert into public.evr_evaluadores (perfil_id, designado_por)
    values (p_perfil, coalesce((select nombre from public.perfiles where id = auth.uid()), auth.email()))
    on conflict (perfil_id) do nothing;
  else
    delete from public.evr_evaluadores where perfil_id = p_perfil;
  end if;
  return jsonb_build_object('ok', true);
end $fn$;
revoke all on function public.evr_evaluador_poner(uuid, boolean) from public, anon;
grant execute on function public.evr_evaluador_poner(uuid, boolean) to authenticated;
