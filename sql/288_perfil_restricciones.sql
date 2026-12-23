-- 288_perfil_restricciones.sql  (23/12/2026)
-- 🚫 RESTRICCIONES DE VINCULACIÓN en el Perfil sociodemográfico.
-- Pedido: «en el perfil debemos de crear un apartado de restricciones a ese personal y desbloqueo también, la
-- restricción es directa y debe de aparecer a la persona de vinculación en el caso de que lo reseñen, solo lo puede
-- hacer gestión humana y el gerente».
-- Decisiones del usuario (23/12):
--   1. BLOQUEA: con una restricción activa no se puede registrar el reingreso, activar la ficha ni contratar desde
--      Aspirantes. Primero Gestión Humana o la Gerencia la DESBLOQUEAN, con motivo. Nada se borra: queda el rastro.
--   2. La hoja de conductores de Gestión Humana ya marca RESTRINGIDO (en la columna mal rotulada «DEPARTAMENTO DEL PAÍS
--      DONDE RESIDE») con su «MOTIVO RESTRICCION». Se traen y se sigue leyendo la hoja dos veces al día: la hoja AGREGA
--      restricciones, nunca las quita, y una que se desbloqueó en el ERP no la vuelve a poner (hoja_clave).
--   3. Quien se inscribe por el link «Trabaja con nosotros» no se entera de nada: en Aspirantes le sale a Gestión Humana
--      «🚫 Restringido» y no se puede contratar (lo frena el disparador del Perfil).
-- Quién RESTRINGE y DESBLOQUEA: administración (el Gerente General es admin) y el rol gestion_humana. «Gestión Humana y
-- Comunicaciones» (gh_comunicaciones, la que vincula) la VE en todas partes pero no la pone ni la quita.
-- Quién la VE: Talento humano (admin, gestion_humana, gh_comunicaciones). Nómina no.
-- La hoja (perfil_sync) sigue mandando en lo laboral: si la hoja activa a una persona restringida, el disparador no
-- frena la sincronización (la tumbaría entera); la persona sale en la alerta «restringida y trabajando».

-- ---------------------------------------------------------------------------
-- 1) La tabla (se lee con RLS de Talento humano; se escribe SOLO por las funciones)
-- ---------------------------------------------------------------------------
create table if not exists public.perfil_restricciones (
  id                    bigint generated always as identity primary key,
  perfil_id             bigint not null references public.perfilsociodemografico(id) on delete restrict,
  categoria             text not null,
  motivo                text not null,
  origen                text not null default 'ERP',
  hoja_clave            text,          -- cédula|fecha de ingreso de la fila de la hoja: no se vuelve a crear
  hoja_ingreso          date,
  hoja_retiro           date,
  cambios               jsonb not null default '[]'::jsonb,   -- ✏️ lo que tenía antes de cada corrección
  creada_en             timestamptz not null default now(),
  creada_por            uuid,
  creada_por_email      text,
  creada_por_nombre     text,
  levantada_en          timestamptz,
  levantada_por         uuid,
  levantada_por_email   text,
  levantada_por_nombre  text,
  levantada_motivo      text,
  constraint perfil_restr_origen_chk check (origen in ('ERP', 'HOJA')),
  constraint perfil_restr_cat_chk check (categoria in ('PSICOACTIVOS', 'CONDUCTA', 'VIAL', 'DINERO', 'FALSEDAD', 'JURIDICO', 'OTRO', 'HOJA')),
  constraint perfil_restr_motivo_chk check (length(btrim(motivo)) between 3 and 1500),
  constraint perfil_restr_lev_chk check ((levantada_en is null) = (levantada_motivo is null))
);
comment on table public.perfil_restricciones is
  'sql/288: restricciones de vinculación de una persona del Perfil. Activa = levantada_en null. Bloquea reingreso, activar y contratar. Solo admin y gestion_humana la ponen o la quitan.';
create unique index if not exists perfil_restr_una_activa on public.perfil_restricciones (perfil_id) where levantada_en is null;
create unique index if not exists perfil_restr_hoja_clave on public.perfil_restricciones (hoja_clave) where hoja_clave is not null;
create index if not exists perfil_restr_perfil on public.perfil_restricciones (perfil_id);

alter table public.perfil_restricciones enable row level security;
drop policy if exists perfil_restr_sel on public.perfil_restricciones;
create policy perfil_restr_sel on public.perfil_restricciones
  for select to authenticated using ((select public.es_talento_humano()));
revoke all on public.perfil_restricciones from public, anon, authenticated;
grant select on public.perfil_restricciones to authenticated;

-- ---------------------------------------------------------------------------
-- 2) Ayudantes internos (sin permiso para nadie: los usan las funciones de abajo)
-- ---------------------------------------------------------------------------
-- Quién restringe y desbloquea: administración (Gerencia) y Gestión Humana; NO «GH y Comunicaciones».
create or replace function public._restr_puede()
returns boolean language sql stable security definer set search_path = public as $f$
  select public.es_admin()
      or exists (select 1 from public.perfiles where id = auth.uid() and rol = 'gestion_humana' and activo);
$f$;

-- ESPEJO de RESTR_CATS (app.js): si cambia una, cambiar la otra.
create or replace function public._restr_cat(p text)
returns text language sql immutable set search_path = public as $f$
  select case p
    when 'PSICOACTIVOS' then 'Alcohol o sustancias psicoactivas'
    when 'CONDUCTA'     then 'Faltas graves, agresiones o mal comportamiento'
    when 'VIAL'         then 'Seguridad vial o siniestros'
    when 'DINERO'       then 'Dinero, deudas o liquidaciones'
    when 'FALSEDAD'     then 'Falsedad, fraude o documentos falsos'
    when 'JURIDICO'     then 'Riesgo jurídico o laboral'
    when 'OTRO'         then 'Otro motivo'
    when 'HOJA'         then 'Marcada en la hoja de personal'
    else coalesce(p, '') end;
$f$;

create or replace function public._restr_activa(p_perfil_id bigint)
returns public.perfil_restricciones language sql stable security definer set search_path = public as $f$
  select * from public.perfil_restricciones where perfil_id = p_perfil_id and levantada_en is null limit 1;
$f$;

create or replace function public._restr_json(r public.perfil_restricciones)
returns jsonb language sql stable set search_path = public as $f$
  select case when r.id is null then null else jsonb_build_object(
    'id', r.id, 'perfil_id', r.perfil_id, 'activa', r.levantada_en is null,
    'categoria', r.categoria, 'categoria_txt', public._restr_cat(r.categoria), 'motivo', r.motivo, 'origen', r.origen,
    'hoja_ingreso', r.hoja_ingreso, 'hoja_retiro', r.hoja_retiro,
    'creada_en', r.creada_en, 'creada_por', coalesce(r.creada_por_nombre, r.creada_por_email),
    'levantada_en', r.levantada_en, 'levantada_por', coalesce(r.levantada_por_nombre, r.levantada_por_email),
    'levantada_motivo', r.levantada_motivo,
    'cambios', jsonb_array_length(r.cambios)) end;
$f$;

-- Lo que se le dice a quien intenta vincularla (también sale en los errores del disparador)
create or replace function public._restr_mensaje(r public.perfil_restricciones)
returns text language sql stable set search_path = public as $f$
  select format('🚫 Persona RESTRINGIDA: no se puede volver a vincular a la empresa. Motivo: %s — %s. La restringió %s el %s. '
             || 'Para vincularla, primero Gestión Humana o la Gerencia deben desbloquearla en su ficha del Perfil (🚫 Restricciones).',
           public._restr_cat(r.categoria), rtrim(btrim(r.motivo), '. '),
           coalesce(r.creada_por_nombre, r.creada_por_email, 'Gestión Humana'),
           to_char(r.creada_en at time zone 'America/Bogota', 'DD/MM/YYYY'));
$f$;

revoke all on function public._restr_puede() from public, anon, authenticated;
revoke all on function public._restr_cat(text) from public, anon, authenticated;
revoke all on function public._restr_activa(bigint) from public, anon, authenticated;
revoke all on function public._restr_json(public.perfil_restricciones) from public, anon, authenticated;
revoke all on function public._restr_mensaje(public.perfil_restricciones) from public, anon, authenticated;

-- Persona por cédula (la cédula se compara solo con sus dígitos, como en perfil_buscar_cedula)
create or replace function public._restr_persona(p_cedula text)
returns public.perfilsociodemografico language sql stable security definer set search_path = public as $f$
  select * from public.perfilsociodemografico
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g')
     and length(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g')) >= 4
   order by id limit 1;
$f$;
revoke all on function public._restr_persona(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) Lo que usa la app
-- ---------------------------------------------------------------------------
-- 🚫 Restringir (directa: queda activa al guardarla)
create or replace function public.perfil_restringir(p_cedula text, p_categoria text, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  p   public.perfilsociodemografico;
  r   public.perfil_restricciones;
  v_cat text := upper(btrim(coalesce(p_categoria, '')));
  v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g'));
  v_nom text;
begin
  if not public._restr_puede() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana y la Gerencia pueden restringir a una persona.');
  end if;
  p := public._restr_persona(p_cedula);
  if p.id is null then return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el Perfil.'); end if;
  if v_cat not in ('PSICOACTIVOS', 'CONDUCTA', 'VIAL', 'DINERO', 'FALSEDAD', 'JURIDICO', 'OTRO') then
    return jsonb_build_object('ok', false, 'error', 'Elija el motivo de la restricción.');
  end if;
  if length(v_mot) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escriba qué pasó (mínimo 10 letras): es lo que va a leer quien la quiera vincular.');
  end if;
  if length(v_mot) > 1500 then return jsonb_build_object('ok', false, 'error', 'El motivo es demasiado largo (máximo 1.500).'); end if;
  perform 1 from public.perfilsociodemografico where id = p.id for update;   -- una sola a la vez por persona
  r := public._restr_activa(p.id);
  if r.id is not null then
    return jsonb_build_object('ok', false, 'error', 'Esta persona ya está restringida.', 'restriccion', public._restr_json(r));
  end if;
  select nombre into v_nom from public.perfiles where id = auth.uid();
  insert into public.perfil_restricciones (perfil_id, categoria, motivo, origen, creada_por, creada_por_email, creada_por_nombre)
  values (p.id, v_cat, v_mot, 'ERP', auth.uid(), nullif(auth.jwt() ->> 'email', ''), nullif(btrim(coalesce(v_nom, '')), ''))
  returning * into r;
  return jsonb_build_object('ok', true, 'restriccion', public._restr_json(r), 'nombre', p.nombre, 'estado', p.estado);
end $f$;

-- ✏️ Corregir la categoría o el motivo de una restricción activa (lo de antes queda en «cambios»)
create or replace function public.perfil_restriccion_editar(p_id bigint, p_categoria text, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  r   public.perfil_restricciones;
  v_cat text := upper(btrim(coalesce(p_categoria, '')));
  v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g'));
  v_nom text;
begin
  if not public._restr_puede() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana y la Gerencia pueden corregir una restricción.');
  end if;
  select * into r from public.perfil_restricciones where id = p_id for update;
  if r.id is null or r.levantada_en is not null then
    return jsonb_build_object('ok', false, 'error', 'Esa restricción ya no está activa.');
  end if;
  if v_cat not in ('PSICOACTIVOS', 'CONDUCTA', 'VIAL', 'DINERO', 'FALSEDAD', 'JURIDICO', 'OTRO')
     and not (v_cat = 'HOJA' and r.categoria = 'HOJA') then
    return jsonb_build_object('ok', false, 'error', 'Elija el motivo de la restricción.');
  end if;
  if length(v_mot) < 10 then return jsonb_build_object('ok', false, 'error', 'Escriba qué pasó (mínimo 10 letras).'); end if;
  if length(v_mot) > 1500 then return jsonb_build_object('ok', false, 'error', 'El motivo es demasiado largo (máximo 1.500).'); end if;
  if v_cat = r.categoria and v_mot = r.motivo then
    return jsonb_build_object('ok', true, 'restriccion', public._restr_json(r), 'sin_cambios', true);
  end if;
  select nombre into v_nom from public.perfiles where id = auth.uid();
  update public.perfil_restricciones
     set cambios = cambios || jsonb_build_array(jsonb_build_object('en', now(), 'por',
                     coalesce(nullif(btrim(coalesce(v_nom, '')), ''), auth.jwt() ->> 'email'),
                     'categoria', r.categoria, 'motivo', r.motivo)),
         categoria = v_cat, motivo = v_mot
   where id = r.id
  returning * into r;
  return jsonb_build_object('ok', true, 'restriccion', public._restr_json(r));
end $f$;

-- 🔓 Desbloquear (con motivo; la restricción queda en el historial)
create or replace function public.perfil_desbloquear(p_id bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  r   public.perfil_restricciones;
  v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g'));
  v_nom text;
begin
  if not public._restr_puede() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana y la Gerencia pueden desbloquear a una persona.');
  end if;
  select * into r from public.perfil_restricciones where id = p_id for update;
  if r.id is null then return jsonb_build_object('ok', false, 'error', 'No se encontró la restricción.'); end if;
  if r.levantada_en is not null then
    return jsonb_build_object('ok', false, 'error', 'Esa restricción ya estaba desbloqueada.', 'restriccion', public._restr_json(r));
  end if;
  if length(v_mot) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escriba por qué se desbloquea (mínimo 10 letras).');
  end if;
  if length(v_mot) > 1500 then return jsonb_build_object('ok', false, 'error', 'El motivo es demasiado largo (máximo 1.500).'); end if;
  select nombre into v_nom from public.perfiles where id = auth.uid();
  update public.perfil_restricciones
     set levantada_en = now(), levantada_por = auth.uid(), levantada_por_email = nullif(auth.jwt() ->> 'email', ''),
         levantada_por_nombre = nullif(btrim(coalesce(v_nom, '')), ''), levantada_motivo = v_mot
   where id = r.id
  returning * into r;
  return jsonb_build_object('ok', true, 'restriccion', public._restr_json(r));
end $f$;

-- La de una persona (ficha, formulario, Aspirantes): la activa y el historial
create or replace function public.perfil_restricciones_de(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path = public as $f$
declare
  p public.perfilsociodemografico;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Talento humano.');
  end if;
  p := public._restr_persona(p_cedula);
  if p.id is null then return jsonb_build_object('ok', true, 'existe', false, 'puede', public._restr_puede()); end if;
  return jsonb_build_object('ok', true, 'existe', true, 'puede', public._restr_puede(),
    'perfil_id', p.id, 'nombre', p.nombre, 'estado', p.estado,
    'activa', public._restr_json(public._restr_activa(p.id)),
    'historial', (select coalesce(jsonb_agg(public._restr_json(r) order by r.creada_en desc, r.id desc), '[]'::jsonb)
                    from public.perfil_restricciones r where r.perfil_id = p.id));
end $f$;

-- 🚫 La lista de Talento humano (las activas; con p_todas también las desbloqueadas)
create or replace function public.perfil_restricciones_lista(p_todas boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $f$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Talento humano.');
  end if;
  return jsonb_build_object('ok', true, 'puede', public._restr_puede(),
    'filas', (select coalesce(jsonb_agg(public._restr_json(r) || jsonb_build_object(
                'cedula', p.cedula, 'nombre', p.nombre, 'tipo', p.tipo, 'estado', p.estado, 'cargo', p.cargo,
                'fecha_ingreso', p.fecha_ingreso, 'fecha_retiro', p.fecha_retiro)
                order by (r.levantada_en is null) desc, coalesce(r.levantada_en, r.creada_en) desc, r.id desc), '[]'::jsonb)
                from public.perfil_restricciones r
                join public.perfilsociodemografico p on p.id = r.perfil_id
               where coalesce(p_todas, false) or r.levantada_en is null));
end $f$;

-- El número del menú: restringidas que hoy figuran ACTIVAS (las activó la hoja o se restringieron trabajando)
create or replace function public.perfil_restricciones_alerta()
returns jsonb language sql stable security definer set search_path = public as $f$
  select case when not public.es_talento_humano() then jsonb_build_object('ok', false)
    else jsonb_build_object('ok', true,
      'activas', (select count(*) from public.perfil_restricciones where levantada_en is null),
      'trabajando', (select count(*) from public.perfil_restricciones r join public.perfilsociodemografico p on p.id = r.perfil_id
                      where r.levantada_en is null and p.estado = 'ACTIVO')) end;
$f$;

revoke all on function public.perfil_restringir(text, text, text) from public, anon;
revoke all on function public.perfil_restriccion_editar(bigint, text, text) from public, anon;
revoke all on function public.perfil_desbloquear(bigint, text) from public, anon;
revoke all on function public.perfil_restricciones_de(text) from public, anon;
revoke all on function public.perfil_restricciones_lista(boolean) from public, anon;
revoke all on function public.perfil_restricciones_alerta() from public, anon;
grant execute on function public.perfil_restringir(text, text, text) to authenticated;
grant execute on function public.perfil_restriccion_editar(bigint, text, text) to authenticated;
grant execute on function public.perfil_desbloquear(bigint, text) to authenticated;
grant execute on function public.perfil_restricciones_de(text) to authenticated;
grant execute on function public.perfil_restricciones_lista(boolean) to authenticated;
grant execute on function public.perfil_restricciones_alerta() to authenticated;

-- ---------------------------------------------------------------------------
-- 4) El bloqueo en la base: activar la ficha o registrar un reingreso de una persona restringida
--    (vale para la ficha, el reingreso, Contratar de Aspirantes y cualquier camino que escriba el Perfil).
--    Nombre con «0» para que corra ANTES que los demás disparadores (perfil_codigo no alcanza a tomar consecutivo).
--    No frena la carga masiva (app.perfil_carga) ni la sincronización con la hoja (_perfil_desde_hoja).
-- ---------------------------------------------------------------------------
create or replace function public.perfil_restriccion_trg()
returns trigger language plpgsql security definer set search_path = public as $f$
declare
  r public.perfil_restricciones;
begin
  if coalesce(current_setting('app.perfil_carga', true), '') = 'on' then return new; end if;
  if public._perfil_desde_hoja() then return new; end if;
  -- Se vincula: pasa a ACTIVO, o vuelve (venía retirada) con una fecha de ingreso posterior (como perfil_despues_guardar)
  if (new.estado = 'ACTIVO' and old.estado is distinct from 'ACTIVO')
     or (new.fecha_ingreso is not null
         and (old.fecha_ingreso is null or new.fecha_ingreso > old.fecha_ingreso)
         and (old.estado = 'INACTIVO' or old.fecha_retiro is not null)) then
    r := public._restr_activa(old.id);
    if r.id is not null then
      raise exception using errcode = 'P0001', message = public._restr_mensaje(r), hint = 'restringido';
    end if;
  end if;
  return new;
end $f$;
revoke all on function public.perfil_restriccion_trg() from public, anon, authenticated;
drop trigger if exists perfil_0_restriccion_trg on public.perfilsociodemografico;
create trigger perfil_0_restriccion_trg before update on public.perfilsociodemografico
  for each row execute function public.perfil_restriccion_trg();

-- Y una vinculación nueva escrita a mano en el historial que empiece después de la restricción
create or replace function public.perfil_vinc_restriccion_trg()
returns trigger language plpgsql security definer set search_path = public as $f$
declare
  r public.perfil_restricciones;
begin
  if coalesce(current_setting('app.perfil_carga', true), '') = 'on' then return new; end if;
  if public._perfil_desde_hoja() then return new; end if;
  if new.fecha_ingreso is null then return new; end if;
  select x.* into r from public.perfil_restricciones x
    join public.perfilsociodemografico p on p.id = x.perfil_id
   where p.cedula = new.cedula and x.levantada_en is null
   limit 1;
  if r.id is not null and new.fecha_ingreso >= (r.creada_en at time zone 'America/Bogota')::date then
    raise exception using errcode = 'P0001', message = public._restr_mensaje(r), hint = 'restringido';
  end if;
  return new;
end $f$;
revoke all on function public.perfil_vinc_restriccion_trg() from public, anon, authenticated;
drop trigger if exists perfil_vinc_0_restriccion_trg on public.perfil_vinculaciones;
create trigger perfil_vinc_0_restriccion_trg before insert on public.perfil_vinculaciones
  for each row execute function public.perfil_vinc_restriccion_trg();

-- ---------------------------------------------------------------------------
-- 5) Las dos puertas de la ficha que ya existían (copiadas de la base el 23/12, solo se agrega lo marcado sql/288)
--    · perfil_buscar_cedula: trae 'restriccion' (al escribir la cédula en «Nuevo», en el reingreso). 'puede_reingresar'
--      no cambia, para que la app publicada siga llevando al reingreso, donde la base responde por qué no se puede.
--    · perfil_reingreso: responde que está restringida (ok=false, restringido=true) antes de tocar nada.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.perfil_buscar_cedula(p_cedula text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  r     public.perfilsociodemografico;
  v_rs  public.perfil_restricciones;   -- sql/288
begin
  if not (public.es_admin() or public.es_talento_humano()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana.');
  end if;
  if length(v_ced) < 4 then
    return jsonb_build_object('ok', true, 'existe', false);
  end if;

  select * into r from public.perfilsociodemografico
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced;

  if r.id is null then
    return jsonb_build_object('ok', true, 'existe', false, 'cedula', v_ced);
  end if;
  v_rs := public._restr_activa(r.id);   -- sql/288: 🚫 restringida (la app nueva la muestra y no ofrece el reingreso)

  return jsonb_build_object(
    'ok', true, 'existe', true,
    'cedula', r.cedula, 'nombre', r.nombre, 'estado', r.estado, 'tipo', r.tipo,
    'cargo', r.cargo, 'area', r.area,
    'ingreso', to_char(r.fecha_ingreso, 'DD/MM/YYYY'),
    'retiro', to_char(r.fecha_retiro, 'DD/MM/YYYY'),
    'novedad_retiro', r.novedad_retiro,
    'puede_reingresar', (r.estado = 'INACTIVO'),
    'restriccion', public._restr_json(v_rs),
    'historial', (select coalesce(jsonb_agg(jsonb_build_object(
                    'tipo_ingreso', v.tipo_ingreso, 'cargo', v.cargo, 'area', v.area,
                    'ingreso', to_char(v.fecha_ingreso, 'DD/MM/YYYY'),
                    'retiro', to_char(v.fecha_retiro, 'DD/MM/YYYY'),
                    'estado', v.estado, 'novedad', v.novedad_retiro)
                    order by v.fecha_ingreso desc nulls last), '[]'::jsonb)
                    from public.perfil_vinculaciones v where v.cedula = r.cedula));
end $function$;

CREATE OR REPLACE FUNCTION public.perfil_reingreso(p_cedula text, p_fecha_ingreso date, p_cargo text DEFAULT NULL::text, p_area text DEFAULT NULL::text, p_tipo_contrato text DEFAULT NULL::text, p_salario numeric DEFAULT NULL::numeric, p_codigo text DEFAULT NULL::text, p_activar boolean DEFAULT false, p_movil text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  r     public.perfilsociodemografico;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_veh jsonb;   -- sql/257
  v_rs  public.perfil_restricciones;   -- sql/288
begin
  if not (public.es_admin() or public.es_talento_humano()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana.');
  end if;

  select * into r from public.perfilsociodemografico
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced
   for update;

  if r.id is null then
    return jsonb_build_object('ok', false, 'error',
      'Esa cédula no existe en el Perfil. Es un ingreso nuevo, no un reingreso.');
  end if;
  if r.estado = 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error',
      'Esa persona ya está ACTIVA (' || coalesce(r.cargo, r.tipo) || '). No es un reingreso.');
  end if;
  -- sql/288: 🚫 restringida: no se vincula hasta que Gestión Humana o la Gerencia la desbloqueen
  v_rs := public._restr_activa(r.id);
  if v_rs.id is not null then
    return jsonb_build_object('ok', false, 'restringido', true, 'error', public._restr_mensaje(v_rs),
                              'restriccion', public._restr_json(v_rs));
  end if;
  if p_fecha_ingreso is null then
    return jsonb_build_object('ok', false, 'error', 'Indica la fecha de ingreso.');
  end if;
  if r.fecha_ingreso is not null and p_fecha_ingreso <= r.fecha_ingreso then
    return jsonb_build_object('ok', false, 'error',
      'La fecha de ingreso debe ser posterior a la del ingreso anterior (' ||
      to_char(r.fecha_ingreso, 'DD/MM/YYYY') || ').');
  end if;
  if p_fecha_ingreso > v_hoy + 90 or p_fecha_ingreso < v_hoy - 365 then
    return jsonb_build_object('ok', false, 'error', 'Revisa la fecha de ingreso.');
  end if;
  if p_salario is not null and p_salario < 0 then
    return jsonb_build_object('ok', false, 'error', 'El salario no es válido.');
  end if;
  -- sql/257: si es conductor y se eligió el vehículo, se traen del parque placa, centro de costos y propietario
  begin
    v_veh := public._perfil_vehiculo(r.tipo, p_movil);
  exception when others then
    return jsonb_build_object('ok', false, 'error', SQLERRM);
  end;

  -- El trigger se encarga de cerrar la vinculación anterior y abrir la del reingreso.
  update public.perfilsociodemografico set
      fecha_ingreso  = p_fecha_ingreso,
      fecha_retiro   = null,
      novedad_retiro = null,
      tipo_ingreso   = 'REINGRESO',
      estado         = case when p_activar then 'ACTIVO' else 'INACTIVO' end,
      cargo          = coalesce(nullif(upper(btrim(p_cargo)), ''), cargo),
      area           = coalesce(nullif(upper(btrim(p_area)), ''), area),
      tipo_contrato  = coalesce(nullif(upper(btrim(p_tipo_contrato)), ''), tipo_contrato),
      salario        = coalesce(p_salario, salario),
      codigo         = coalesce(nullif(btrim(p_codigo), ''), codigo),
      placa              = case when v_veh ? 'placa' then v_veh ->> 'placa' else placa end,
      centro_costos      = case when v_veh ? 'centro_costos' then v_veh ->> 'centro_costos' else centro_costos end,
      nombre_propietario = case when v_veh ? 'nombre_propietario' then v_veh ->> 'nombre_propietario' else nombre_propietario end
   where id = r.id;

  return jsonb_build_object('ok', true,
    'cedula', r.cedula, 'nombre', r.nombre,
    'estado', case when p_activar then 'ACTIVO' else 'INACTIVO' end,
    'ingreso_anterior', to_char(r.fecha_ingreso, 'DD/MM/YYYY'),
    'ingreso_nuevo', to_char(p_fecha_ingreso, 'DD/MM/YYYY'),
    'vinculaciones', (select count(*) from public.perfil_vinculaciones where cedula = r.cedula),
    'vehiculo', v_veh ->> 'movil',
    'nota', case when p_activar then 'Quedó activo.'
                 else 'Quedó INACTIVO para que terminen de organizarlo. Actívenlo desde la ficha.' end);
end $function$;

-- ---------------------------------------------------------------------------
-- 6) Lo que ya marcó Gestión Humana en su hoja de conductores (RESTRINGIDO) entra solo
--    Vale la fila VIGENTE de cada persona (la misma que elige perfil_sync: primero la ACTIVA y luego el ingreso más
--    reciente): si la restringieron y después la reintegraron, la fila nueva manda y no se restringe.
--    La hoja solo AGREGA: si la fila (cédula + fecha de ingreso) ya tuvo su restricción en el ERP, aunque la hayan
--    desbloqueado, no se vuelve a crear. Por defecto SIMULA; perfil_restricciones_hoja(true) escribe.
-- ---------------------------------------------------------------------------
create or replace function public.perfil_restricciones_hoja(p_aplicar boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $f$
declare
  v_url text; v_st int; v_txt text;
  v_leidas int; v_marcadas int; v_sin_perfil int; v_ya int; v_nuevas int := 0;
begin
  if auth.uid() is not null and not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  select url_conductores into v_url from public.perfil_fuente where id = 1;
  if coalesce(v_url, '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Falta la dirección de la hoja de conductores (perfil_fuente).');
  end if;
  begin
    select status, content into v_st, v_txt from extensions.http_get(v_url);
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'No se pudo leer la hoja: ' || sqlerrm);
  end;
  if v_st is distinct from 200 or coalesce(v_txt, '') = '' then
    return jsonb_build_object('ok', false, 'error', 'La hoja respondió ' || coalesce(v_st::text, 'nada') || '.');
  end if;

  drop table if exists _rh;
  create temp table _rh on commit drop as
  with f as (
    select regexp_replace(coalesce(x ->> 'CEDULA', ''), '\D', '', 'g') as ced,
           -- la marca: hoy en «DEPARTAMENTO DEL PAIS DONDE RESIDE» (cabecera mal puesta); si un día le cambian el nombre a la
           -- columna por algo con «RESTRICCION», también se encuentra (sin confundirla con el motivo ni con la licencia)
           (select upper(btrim(e.value)) from jsonb_each_text(x) e
             where upper(btrim(e.value)) in ('RESTRINGIDO', 'SIN RESTRICCION')
               and (e.key like 'DEPARTAMENTO DEL PAIS DONDE RESIDE%'
                    or (e.key like '%RESTRICCION%' and e.key not like 'MOTIVO%' and e.key not like '%LICENCIA%'))
             order by e.key limit 1) as marca,
           nullif(btrim(coalesce(x ->> 'MOTIVO RESTRICCION', '')), '') as motivo,
           upper(btrim(coalesce(x ->> 'ESTADO', ''))) as est,
           btrim(coalesce(x ->> 'NOMBRE', x ->> 'NOMBRE COMPLETO', '')) as nombre,
           public._f_cl(x ->> 'FECHA INGRESO') as fi,
           coalesce(public._f_cl(x ->> 'FECHA RETIRO COMPANIA'), public._f_cl(x ->> 'FECHA RETIRO COMPANA')) as fr
      from public.csv_a_json(v_txt) x)
  select distinct on (ced) * from f
   where length(ced) between 4 and 15 and est in ('ACTIVO', 'INACTIVO')
   order by ced, (est = 'ACTIVO') desc, fi desc nulls last;

  select count(*) into v_leidas from _rh;
  select count(*) into v_marcadas from _rh where marca = 'RESTRINGIDO';

  drop table if exists _rc;
  create temp table _rc on commit drop as
  select h.*, p.id as pid, h.ced || '|' || coalesce(to_char(h.fi, 'YYYY-MM-DD'), '') as clave
    from _rh h
    join public.perfilsociodemografico p on regexp_replace(coalesce(p.cedula, ''), '\D', '', 'g') = h.ced
   where h.marca = 'RESTRINGIDO';

  select v_marcadas - count(distinct ced) into v_sin_perfil from _rc;
  select count(*) into v_ya from _rc c
   where exists (select 1 from public.perfil_restricciones r where r.hoja_clave = c.clave)
      or exists (select 1 from public.perfil_restricciones r where r.perfil_id = c.pid and r.levantada_en is null);

  if p_aplicar then
    insert into public.perfil_restricciones (perfil_id, categoria, motivo, origen, hoja_clave, hoja_ingreso, hoja_retiro, creada_por_nombre)
    select distinct on (c.pid) c.pid, 'HOJA',
           case when length(btrim(coalesce(c.motivo, ''))) >= 3 then left(btrim(c.motivo), 1500)
                else 'Marcada RESTRINGIDO en la hoja de personal, sin motivo escrito.' end,
           'HOJA', c.clave, c.fi, c.fr, 'Hoja de personal de Gestión Humana'
      from _rc c
     where not exists (select 1 from public.perfil_restricciones r where r.hoja_clave = c.clave)
       and not exists (select 1 from public.perfil_restricciones r where r.perfil_id = c.pid and r.levantada_en is null)
     order by c.pid
    on conflict do nothing;
    get diagnostics v_nuevas = row_count;
    insert into public.perfil_sync_log (hoja, leidas, nuevas, cambios, invalidas, aplicado, detalle)
    values ('RESTRICCIONES', v_leidas, v_nuevas, 0, v_sin_perfil, true,
            format('%s restringidas en la hoja (fila vigente); %s ya estaban en el ERP; %s sin ficha en el Perfil', v_marcadas, v_ya, v_sin_perfil));
  end if;

  return jsonb_build_object('ok', true, 'aplicado', p_aplicar, 'personas_hoja', v_leidas, 'restringidas_hoja', v_marcadas,
    'ya_estaban', v_ya, 'sin_perfil', v_sin_perfil,
    'nuevas', case when p_aplicar then v_nuevas else (select count(*) from _rc c
      where not exists (select 1 from public.perfil_restricciones r where r.hoja_clave = c.clave)
        and not exists (select 1 from public.perfil_restricciones r where r.perfil_id = c.pid and r.levantada_en is null)) end);
end $f$;
revoke all on function public.perfil_restricciones_hoja(boolean) from public, anon;
grant execute on function public.perfil_restricciones_hoja(boolean) to authenticated;   -- adentro: solo admin (o el cron)

-- Dos veces al día, 10 minutos después de la sincronización del personal (crons en UTC: 4:40 a. m. y 12:40 p. m.)
select cron.schedule('restricciones-hoja', '40 9,17 * * *', $cron$select public.perfil_restricciones_hoja(true)$cron$);

-- ---------------------------------------------------------------------------
-- 7) La primera carga desde la hoja (las RESTRINGIDO de hoy)
-- ---------------------------------------------------------------------------
select public.perfil_restricciones_hoja(true);
