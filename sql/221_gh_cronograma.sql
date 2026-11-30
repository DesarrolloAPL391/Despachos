-- =====================================================================================================
-- sql/221 · 📅 CRONOGRAMA DE GESTIÓN HUMANA (29/11/2026) — segunda etapa de los indicadores de GH (sql/220)
-- Pedido: "sigamos con el cronograma" (el libro «VINCULACIONES-CRONOGRAMA GESTION HUMANA» del zip 'indicadores gh':
-- una hoja por año 2020-2026 con las actividades del proceso de vinculación, su responsable, una observación y,
-- por mes, 4 casillas — una por semana — con 1 (hecha), 0 (no), una fracción (a medias) o VACACIONES /
-- INCAPACIDAD / N/A).
-- Decisiones del usuario:
--   * Se marca POR SEMANA, como su Excel: hecha, a medias, no, y además vacaciones, incapacidad o no aplica
--     (esas tres no cuentan en el %).
--   * Al lado de cada actividad que el ERP puede comprobar sale LO QUE QUEDÓ REGISTRADO en el mes (evidencia), con un
--     aviso si la marcan como hecha sin nada registrado. Las marcas las pone Gestión Humana; el ERP no las cambia.
--   * Se carga el histórico 2020-2026 (aparte, con su propio OK: trae nombres de responsables y no va al repositorio).
--
-- Cuentas (las hace la app con lo que devuelve gh_crono_datos):
--   % del mes = suma de las marcas / casillas de las semanas que ya empezaron, sin las de vacaciones, incapacidad o
--   no aplica. Una casilla SIN MARCAR cuenta como 0 (no se sabe si se hizo) y se muestra aparte como «sin marcar».
--   Semana del mes: 1 = días 1-7, 2 = 8-14, 3 = 15-21, 4 = del 22 al final (igual que las 4 columnas del Excel).
--
-- Evidencia por mes (gh_crono_datos → evidencia):
--   HOJAS_VIDA     hojas de vida registradas (gh_hojas_vida) + inscripciones del portal (aspirantes)
--   REQUISITOS     ingresos con los requisitos chequeados (seleccion.apr_requisitos)       ┐ obligatorio desde
--   ANTECEDENTES   ingresos con la verificación de antecedentes firmada                     │ _antec_desde()
--   SIMIT          conductores que ingresaron con el SIMIT adjunto (seleccion.simit_doc)    ┘ (01/11/2026)
--   JUNTA          hojas de vida del mes con el 2º filtro (junta / gerencia) anotado
--   EXAMENES       hojas de vida del mes con el 3er filtro (exámenes médicos) anotado
--   VINCULACIONES  ingresos del mes (perfil_vinculaciones)
--   RETIROS        retiros del mes con tipo y causa (bandeja 🚪 de sql/220)
--   PAPELERIA      documentos subidos a la papelería del perfil (sql/215)
--
-- DESHACER:
--   drop function if exists public.gh_crono_datos(int), public.gh_crono_marcar(bigint, int, int, numeric, text, text),
--     public.gh_crono_actividad_guardar(bigint, int, jsonb), public.gh_crono_copiar(int, int), public.gh_crono_act_antes();
--   drop table if exists public.gh_crono_marcas, public.gh_crono_actividades;
-- =====================================================================================================
set lock_timeout = '8s';

-- ---------------------------------------------------------------------------------------------------
-- 1) Actividades (una lista por año: el cronograma cambia de un año a otro)
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_crono_actividades (
  id             bigserial primary key,
  anio           int  not null check (anio between 2019 and 2100),
  orden          int  not null default 0,
  actividad      text not null check (length(btrim(actividad)) between 3 and 400),
  responsable    text check (length(responsable) <= 200),
  observaciones  text check (length(observaciones) <= 1500),
  evidencia      text check (evidencia in ('HOJAS_VIDA', 'REQUISITOS', 'ANTECEDENTES', 'SIMIT', 'JUNTA', 'EXAMENES',
                                           'VINCULACIONES', 'RETIROS', 'PAPELERIA')),
  activa         boolean not null default true,
  origen         text not null default 'APP',
  creado_por     text,
  creado_en      timestamptz not null default now(),
  actualizado_por text,
  actualizado_en timestamptz
);
create index if not exists gh_crono_act_anio_idx on public.gh_crono_actividades (anio, orden);

-- ---------------------------------------------------------------------------------------------------
-- 2) Marcas: una por actividad, mes y semana (1-4)
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_crono_marcas (
  actividad_id bigint not null references public.gh_crono_actividades (id) on delete cascade,
  mes          int not null check (mes between 1 and 12),
  semana       int not null check (semana between 1 and 4),
  valor        numeric(4, 3) check (valor between 0 and 1),
  estado       text check (estado in ('VACACIONES', 'INCAPACIDAD', 'NO_APLICA')),
  nota         text check (length(nota) <= 600),
  por          text,
  en           timestamptz not null default now(),
  primary key (actividad_id, mes, semana),
  check (estado is null or valor is null),
  check (valor is not null or estado is not null or nota is not null)
);

-- Limpia el texto de la actividad al guardar (sin espacios de más) y deja quién la cambió
create or replace function public.gh_crono_act_antes() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.actividad := regexp_replace(btrim(new.actividad), '\s+', ' ', 'g');
  new.responsable := nullif(btrim(coalesce(new.responsable, '')), '');
  new.observaciones := nullif(btrim(coalesce(new.observaciones, '')), '');
  if tg_op = 'UPDATE' then
    new.origen := old.origen; new.creado_por := old.creado_por; new.creado_en := old.creado_en;
  end if;
  return new;
end $$;
drop trigger if exists gh_crono_act_antes_trg on public.gh_crono_actividades;
create trigger gh_crono_act_antes_trg before insert or update on public.gh_crono_actividades
  for each row execute function public.gh_crono_act_antes();

-- ---------------------------------------------------------------------------------------------------
-- 3) Seguridad: lo ven y lo escriben administración y Gestión Humana (escritura solo por las funciones)
-- ---------------------------------------------------------------------------------------------------
alter table public.gh_crono_actividades enable row level security;
alter table public.gh_crono_marcas      enable row level security;
drop policy if exists gh_crono_act_th on public.gh_crono_actividades;
create policy gh_crono_act_th on public.gh_crono_actividades for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists gh_crono_mar_th on public.gh_crono_marcas;
create policy gh_crono_mar_th on public.gh_crono_marcas for select to authenticated using ((select public.es_talento_humano()));
revoke all on public.gh_crono_actividades, public.gh_crono_marcas from public, anon, authenticated;
grant select on public.gh_crono_actividades, public.gh_crono_marcas to authenticated;

-- ---------------------------------------------------------------------------------------------------
-- 4) Todo el año en un viaje: actividades, marcas y la evidencia del ERP por mes
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_crono_datos(p_anio int default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_hoy  date := (now() at time zone 'America/Bogota')::date;
  v_anio int := coalesce(p_anio, extract(year from v_hoy)::int);
  v_desde date := public._antec_desde();
  r jsonb;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if v_anio < 2019 or v_anio > extract(year from v_hoy)::int + 1 then raise exception 'Año fuera de rango.'; end if;
  with m as (
    select n, make_date(v_anio, n, 1) ini, (make_date(v_anio, n, 1) + interval '1 month')::date fin from generate_series(1, 12) n),
  vi as (select v.tipo, v.fecha_ingreso, v.seleccion from perfil_vinculaciones v
          where v.fecha_ingreso >= make_date(v_anio, 1, 1) and v.fecha_ingreso < make_date(v_anio + 1, 1, 1)),
  hv as (select h.fecha_recibida, h.filtro2, h.filtro3, h.resultado from gh_hojas_vida h
          where h.fecha_recibida >= make_date(v_anio, 1, 1) and h.fecha_recibida < make_date(v_anio + 1, 1, 1)),
  e as (
    select m.n,
      (select count(*) from hv where hv.fecha_recibida >= m.ini and hv.fecha_recibida < m.fin) hv_n,
      (select count(*) from aspirantes a where (a.creado_en at time zone 'America/Bogota')::date >= m.ini
                                           and (a.creado_en at time zone 'America/Bogota')::date < m.fin) portal_n,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin) ing_n,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin and vi.fecha_ingreso >= v_desde) ing_sel,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin and vi.fecha_ingreso >= v_desde
          and jsonb_typeof(vi.seleccion -> 'apr_requisitos') = 'object' and vi.seleccion -> 'apr_requisitos' <> '{}'::jsonb) req_n,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin and vi.fecha_ingreso >= v_desde
          and vi.seleccion ? 'antecedentes_verificado_en') ant_n,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin and vi.fecha_ingreso >= v_desde
          and vi.tipo = 'CONDUCTOR') cond_sel,
      (select count(*) from vi where vi.fecha_ingreso >= m.ini and vi.fecha_ingreso < m.fin and vi.fecha_ingreso >= v_desde
          and vi.tipo = 'CONDUCTOR' and coalesce(vi.seleccion ->> 'simit_doc', '') <> '') simit_n,
      (select count(*) from hv where hv.fecha_recibida >= m.ini and hv.fecha_recibida < m.fin and hv.filtro2 is not null) junta_n,
      (select count(*) from hv where hv.fecha_recibida >= m.ini and hv.fecha_recibida < m.fin and hv.filtro3 is not null) exam_n,
      (select count(*) from perfil_vinculaciones v where v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin) ret_n,
      (select count(*) from perfil_vinculaciones v where v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin
          and v.retiro_tipo is not null and v.retiro_causa is not null) ret_ok,
      (select count(*) from perfil_documentos d where d.quitado_en is null and (d.subido_en at time zone 'America/Bogota')::date >= m.ini
          and (d.subido_en at time zone 'America/Bogota')::date < m.fin) doc_n
    from m)
  select jsonb_build_object(
    'anio', v_anio,
    'hoy', jsonb_build_object('fecha', v_hoy, 'anio', extract(year from v_hoy)::int, 'mes', extract(month from v_hoy)::int,
                              'semana', least(4, ((extract(day from v_hoy)::int - 1) / 7) + 1)),
    'desde_seleccion', v_desde,
    'anios', coalesce((select jsonb_agg(distinct a.anio order by a.anio) from gh_crono_actividades a), '[]'::jsonb),
    'actividades', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'orden', a.orden, 'actividad', a.actividad,
         'responsable', a.responsable, 'observaciones', a.observaciones, 'evidencia', a.evidencia, 'activa', a.activa, 'origen', a.origen)
         order by a.orden, a.id) from gh_crono_actividades a where a.anio = v_anio), '[]'::jsonb),
    'marcas', coalesce((select jsonb_agg(jsonb_build_object('a', k.actividad_id, 'm', k.mes, 's', k.semana, 'v', k.valor, 'e', k.estado,
         'n', k.nota, 'por', k.por, 'en', k.en)) from gh_crono_marcas k join gh_crono_actividades a on a.id = k.actividad_id
         where a.anio = v_anio), '[]'::jsonb),
    'evidencia', jsonb_build_object(
      'HOJAS_VIDA',    jsonb_build_object('n', jsonb_agg(e.hv_n order by e.n), 'extra', jsonb_agg(e.portal_n order by e.n)),
      'REQUISITOS',    jsonb_build_object('n', jsonb_agg(e.req_n order by e.n), 'de', jsonb_agg(e.ing_sel order by e.n)),
      'ANTECEDENTES',  jsonb_build_object('n', jsonb_agg(e.ant_n order by e.n), 'de', jsonb_agg(e.ing_sel order by e.n)),
      'SIMIT',         jsonb_build_object('n', jsonb_agg(e.simit_n order by e.n), 'de', jsonb_agg(e.cond_sel order by e.n)),
      'JUNTA',         jsonb_build_object('n', jsonb_agg(e.junta_n order by e.n), 'de', jsonb_agg(e.hv_n order by e.n)),
      'EXAMENES',      jsonb_build_object('n', jsonb_agg(e.exam_n order by e.n), 'de', jsonb_agg(e.hv_n order by e.n)),
      'VINCULACIONES', jsonb_build_object('n', jsonb_agg(e.ing_n order by e.n)),
      'RETIROS',       jsonb_build_object('n', jsonb_agg(e.ret_ok order by e.n), 'de', jsonb_agg(e.ret_n order by e.n)),
      'PAPELERIA',     jsonb_build_object('n', jsonb_agg(e.doc_n order by e.n))))
    into r from e;
  return r;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 5) Marcar una casilla (vacía = se borra la marca). No se marcan semanas que no han empezado.
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_crono_marcar(p_actividad bigint, p_mes int, p_semana int, p_valor numeric,
                                                  p_estado text default null, p_nota text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  a gh_crono_actividades;
  v_nota text := nullif(btrim(coalesce(p_nota, '')), '');
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  select * into a from gh_crono_actividades where id = p_actividad;
  if not found then raise exception 'No existe esa actividad.'; end if;
  if not a.activa then raise exception 'La actividad está desactivada: actívala para marcarla.'; end if;
  if p_mes is null or p_mes not between 1 and 12 or p_semana is null or p_semana not between 1 and 4 then raise exception 'Mes o semana no válidos.'; end if;
  if make_date(a.anio, p_mes, (p_semana - 1) * 7 + 1) > v_hoy then raise exception 'Esa semana todavía no empieza.'; end if;
  if p_estado is not null and p_estado not in ('VACACIONES', 'INCAPACIDAD', 'NO_APLICA') then raise exception 'Estado no válido.'; end if;
  if p_estado is not null and p_valor is not null then raise exception 'Una casilla es una marca o un estado, no las dos.'; end if;
  if p_valor is not null and (p_valor < 0 or p_valor > 1) then raise exception 'La marca va de 0 a 1.'; end if;
  if length(v_nota) > 600 then raise exception 'La nota es muy larga (máximo 600 letras).'; end if;
  if p_valor is null and p_estado is null and v_nota is null then
    delete from gh_crono_marcas where actividad_id = p_actividad and mes = p_mes and semana = p_semana;
    return jsonb_build_object('ok', true, 'borrada', true);
  end if;
  insert into gh_crono_marcas (actividad_id, mes, semana, valor, estado, nota, por, en)
  values (p_actividad, p_mes, p_semana, p_valor, p_estado, v_nota, auth.jwt() ->> 'email', now())
  on conflict (actividad_id, mes, semana) do update
    set valor = excluded.valor, estado = excluded.estado, nota = excluded.nota, por = excluded.por, en = excluded.en;
  return jsonb_build_object('ok', true, 'por', auth.jwt() ->> 'email');
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 6) Crear o cambiar una actividad (p_id null = nueva). {borrar: true} la borra si no tiene marcas.
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_crono_actividad_guardar(p_id bigint, p_anio int, p_cambios jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  k text;
  c jsonb := coalesce(p_cambios, '{}'::jsonb);
  v_id bigint;
  v_ev text;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  for k in select jsonb_object_keys(c) loop
    if k not in ('actividad', 'responsable', 'observaciones', 'evidencia', 'activa', 'orden', 'borrar') then
      raise exception 'No se puede cambiar %', k;
    end if;
  end loop;
  if c ? 'evidencia' then
    v_ev := nullif(c ->> 'evidencia', '');
    if v_ev is not null and v_ev not in ('HOJAS_VIDA', 'REQUISITOS', 'ANTECEDENTES', 'SIMIT', 'JUNTA', 'EXAMENES', 'VINCULACIONES', 'RETIROS', 'PAPELERIA') then
      raise exception 'Evidencia no válida.';
    end if;
  end if;
  if c ? 'actividad' and length(btrim(coalesce(c ->> 'actividad', ''))) < 3 then raise exception 'Escribe la actividad.'; end if;
  if p_id is null then
    if p_anio is null or p_anio < 2019 or p_anio > extract(year from now())::int + 1 then raise exception 'Año fuera de rango.'; end if;
    if not c ? 'actividad' then raise exception 'Escribe la actividad.'; end if;
    insert into gh_crono_actividades (anio, orden, actividad, responsable, observaciones, evidencia, activa, creado_por)
    values (p_anio, coalesce((c ->> 'orden')::int, (select coalesce(max(orden), 0) + 1 from gh_crono_actividades where anio = p_anio)),
            c ->> 'actividad', c ->> 'responsable', c ->> 'observaciones', v_ev, coalesce((c ->> 'activa')::boolean, true),
            auth.jwt() ->> 'email')
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  if not exists (select 1 from gh_crono_actividades where id = p_id) then raise exception 'No existe esa actividad.'; end if;
  if coalesce((c ->> 'borrar')::boolean, false) then
    if exists (select 1 from gh_crono_marcas where actividad_id = p_id) then
      raise exception 'Esa actividad ya tiene marcas: desactívala en vez de borrarla.';
    end if;
    delete from gh_crono_actividades where id = p_id;
    return jsonb_build_object('ok', true, 'borrada', true);
  end if;
  update gh_crono_actividades set
    actividad     = case when c ? 'actividad' then c ->> 'actividad' else actividad end,
    responsable   = case when c ? 'responsable' then c ->> 'responsable' else responsable end,
    observaciones = case when c ? 'observaciones' then c ->> 'observaciones' else observaciones end,
    evidencia     = case when c ? 'evidencia' then v_ev else evidencia end,
    activa        = case when c ? 'activa' then (c ->> 'activa')::boolean else activa end,
    orden         = case when c ? 'orden' then (c ->> 'orden')::int else orden end,
    actualizado_por = auth.jwt() ->> 'email',
    actualizado_en  = now()
   where id = p_id;
  return jsonb_build_object('ok', true, 'id', p_id);
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 7) Empezar un año copiando las actividades activas de otro (solo si el año nuevo está vacío)
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_crono_copiar(p_desde int, p_hasta int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if p_hasta is null or p_hasta < 2019 or p_hasta > extract(year from now())::int + 1 then raise exception 'Año fuera de rango.'; end if;
  if exists (select 1 from gh_crono_actividades where anio = p_hasta) then raise exception 'El año % ya tiene actividades.', p_hasta; end if;
  insert into gh_crono_actividades (anio, orden, actividad, responsable, observaciones, evidencia, activa, creado_por)
  select p_hasta, row_number() over (order by orden, id), actividad, responsable, observaciones, evidencia, true, auth.jwt() ->> 'email'
    from gh_crono_actividades where anio = p_desde and activa;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'El año % no tiene actividades activas para copiar.', p_desde; end if;
  return jsonb_build_object('ok', true, 'copiadas', n);
end $$;

-- Nadie de afuera ejecuta nada de esto
revoke all on function public.gh_crono_datos(int), public.gh_crono_marcar(bigint, int, int, numeric, text, text),
  public.gh_crono_actividad_guardar(bigint, int, jsonb), public.gh_crono_copiar(int, int), public.gh_crono_act_antes() from public, anon;
grant execute on function public.gh_crono_datos(int), public.gh_crono_marcar(bigint, int, int, numeric, text, text),
  public.gh_crono_actividad_guardar(bigint, int, jsonb), public.gh_crono_copiar(int, int) to authenticated;
