-- =====================================================================================================
-- sql/220 · 🎯 INDICADORES DE GESTIÓN HUMANA AUTOMÁTICOS (29/11/2026)
-- Pedido: "yo tengo los indicadores que nos faltan (zip 'indicadores gh') … los debemos de aplicar, si hay
-- información que no esté en el ERP la debemos de subir y organizar todo para que los indicadores sean
-- automáticos". Decisiones del usuario: las hojas de vida en un registro con las mismas columnas de su Excel;
-- el motivo de cada retiro en una bandeja de la app; lo ven administración y Gestión Humana; el cronograma de
-- GH queda para una segunda etapa.
--
-- Los 5 indicadores del libro de GH (cada uno con su ficha: objetivo, fórmula, meta, responsable):
--   HV_VINCULADAS  Volumen de hojas de vida de candidatos vinculados o pendientes (meta 27 al mes)
--   HV_NEGADAS     Volumen de hojas de vida de candidatos negados (meta 14)
--   INGRESO_APL    Conductores que ingresan con afiliado o directos con APL
--   TIPO_RETIRO    Tipo de desvinculación (renuncia, justa causa, periodo de prueba…), conductores y administrativos
--   MOTIVO_RETIRO  Motivo de retiro (motivos personales, desmotivación, salario, mejor oportunidad…)
--  + ROTACION (del Power BI: rotación, retiros antes de 3 meses, días promedio de los que se van) y REINTEGROS.
--
-- De dónde sale cada número (comprobado contra lo que GH reportó en 2026):
--   · Vinculadas = conductores que INGRESARON en el mes (perfil_vinculaciones): igual a lo reportado 9 de 11 meses.
--   · Directos APL = el propietario de la vinculación es la empresa o SUPERNUMERARIO; si no, afiliado (8 de 11).
--   · Planta = personas con vinculación vigente al cierre del mes; una vinculación abierta de alguien que ya está
--     INACTIVO no cuenta (hay 23 así; por ellas el historial decía 329 conductores y el perfil 302).
--   · Retiros por tipo y por causa = columnas nuevas retiro_tipo / retiro_causa de perfil_vinculaciones (se cargan
--     del formato de retiros de GH y, de aquí en adelante, en la bandeja 🚪 Retiros sin motivo).
--   · Negadas / renunciaron / pendientes / aplazadas = registro gh_hojas_vida: el estado es el resultado final o,
--     si no lo tiene, el primer filtro que no pasó. Hojas de vida del mes = las registradas + los ingresos del mes
--     que no tenían hoja registrada (desde agosto GH dejó de anotar en su base a los que sí entraban).
--
-- La CARGA del histórico (formato de retiros, hojas de vida 2026, reintegros y las cifras que GH reportó) va
-- APARTE, con su propio OK: los formatos tienen datos personales y no van al repositorio.
--
-- DESHACER:
--   drop function if exists public.gh_ind_datos(int), public.gh_ind_quienes(int, int, text, text, text),
--     public.gh_retiros_pendientes(date), public.gh_retiros_pendientes_n(), public.gh_retiro_motivo(bigint, text, text, text, date),
--     public.gh_ind_ficha_guardar(text, jsonb), public.gh_ind_analisis_guardar(text, text, date, text, text),
--     public._gh_hv_estado(text, text, text, text), public._gh_en_lista(text, text), public._gh_es_apl(text);
--   drop trigger if exists gh_vinc_retiro_valida_trg on public.perfil_vinculaciones;
--   drop table if exists public.gh_ind_reportado, public.gh_ind_analisis, public.gh_ind_fichas, public.gh_reintegros,
--     public.gh_hojas_vida, public.gh_listas;
--   drop function if exists public.gh_vinc_retiro_valida(), public.gh_hv_antes(), public.gh_reint_antes();
--   alter table public.perfil_vinculaciones drop column if exists retiro_tipo, drop column if exists retiro_causa,
--     drop column if exists retiro_detalle, drop column if exists retiro_fuente, drop column if exists retiro_por,
--     drop column if exists retiro_en;
-- =====================================================================================================
set lock_timeout = '8s';

-- ---------------------------------------------------------------------------------------------------
-- 1) LISTAS FIJAS (las mismas palabras que usa GH en su libro; se pueden ampliar sin tocar código)
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_listas (
  lista  text not null check (lista in ('RETIRO_TIPO', 'RETIRO_CAUSA', 'HV_ESTADO', 'REINTEGRO_RESPUESTA')),
  valor  text not null,
  grupo  text,          -- HV_ESTADO: a qué cuenta del indicador va
  orden  int  not null default 0,
  activo boolean not null default true,
  primary key (lista, valor),
  check (lista <> 'HV_ESTADO' or grupo in ('APROBADO', 'NEGADA', 'NEGADA_GH', 'NEGADA_GERENCIA', 'NEGADA_JUNTA', 'NEGADA_SST',
                                           'NEGADA_CONDUCCION', 'NEGADA_AFILIADO', 'RENUNCIO', 'APLAZADA', 'PENDIENTE'))
);
insert into public.gh_listas (lista, valor, grupo, orden) values
  ('RETIRO_TIPO', 'Renuncia voluntaria', null, 1),
  ('RETIRO_TIPO', 'Terminación con justa causa', null, 2),
  ('RETIRO_TIPO', 'Terminación sin justa causa', null, 3),
  ('RETIRO_TIPO', 'Terminación en periodo de prueba', null, 4),
  ('RETIRO_TIPO', 'No renovación del contrato', null, 5),
  ('RETIRO_TIPO', 'Pensión por vejez', null, 6),
  ('RETIRO_TIPO', 'Terminación de prácticas', null, 7),
  ('RETIRO_TIPO', 'Muerte', null, 8),
  ('RETIRO_CAUSA', 'Motivos personales', null, 1),
  ('RETIRO_CAUSA', 'Mejor oportunidad', null, 2),
  ('RETIRO_CAUSA', 'Desmotivación', null, 3),
  ('RETIRO_CAUSA', 'Salario', null, 4),
  ('RETIRO_CAUSA', 'Traslado de ciudad', null, 5),
  ('RETIRO_CAUSA', 'Cambio de residencia', null, 6),
  ('RETIRO_CAUSA', 'Independizarse', null, 7),
  ('RETIRO_CAUSA', 'Inconvenientes con el jefe', null, 8),
  ('RETIRO_CAUSA', 'Inconvenientes con compañeros', null, 9),
  ('RETIRO_CAUSA', 'Ambiente laboral', null, 10),
  ('RETIRO_CAUSA', 'Ambiente físico', null, 11),
  ('RETIRO_CAUSA', 'Terminación de contrato', null, 12),
  ('RETIRO_CAUSA', 'Terminación de prácticas', null, 13),
  ('RETIRO_CAUSA', 'Pensión', null, 14),
  ('RETIRO_CAUSA', 'Fallecimiento', null, 15),
  ('RETIRO_CAUSA', 'Otro', null, 16),
  ('HV_ESTADO', 'Aprobado', 'APROBADO', 1),
  ('HV_ESTADO', 'Pendiente', 'PENDIENTE', 2),
  ('HV_ESTADO', 'Aplazado por exámenes', 'APLAZADA', 3),
  ('HV_ESTADO', 'Desistió del proceso', 'RENUNCIO', 4),
  ('HV_ESTADO', 'Documentación incompleta', 'RENUNCIO', 5),
  ('HV_ESTADO', 'Ya estaba laborando', 'RENUNCIO', 6),
  ('HV_ESTADO', 'No aprobado', 'NEGADA', 7),
  ('HV_ESTADO', 'No aval de Gerencia', 'NEGADA_GERENCIA', 8),
  ('HV_ESTADO', 'No aval de la Junta Directiva', 'NEGADA_JUNTA', 9),
  ('HV_ESTADO', 'No aval de Vinculaciones', 'NEGADA_GH', 10),
  ('HV_ESTADO', 'No pasó SARLAFT', 'NEGADA_GH', 11),
  ('HV_ESTADO', 'No aval del Oficial de Cumplimiento', 'NEGADA_GH', 12),
  ('HV_ESTADO', 'No aval por SST', 'NEGADA_SST', 13),
  ('HV_ESTADO', 'No pasó exámenes médicos', 'NEGADA_SST', 14),
  ('HV_ESTADO', 'Positivo para psicoactivos', 'NEGADA_SST', 15),
  ('HV_ESTADO', 'No pasó prueba de conducción', 'NEGADA_CONDUCCION', 16),
  ('HV_ESTADO', 'Afiliado indicó no contratar', 'NEGADA_AFILIADO', 17),
  ('REINTEGRO_RESPUESTA', 'Autorizado', null, 1),
  ('REINTEGRO_RESPUESTA', 'No autorizado', null, 2),
  ('REINTEGRO_RESPUESTA', 'Aplazado', null, 3),
  ('REINTEGRO_RESPUESTA', 'Se retira del proceso', null, 4),
  ('REINTEGRO_RESPUESTA', 'Contratado por otra empresa', null, 5)
on conflict (lista, valor) do nothing;

create or replace function public._gh_en_lista(p_lista text, p_valor text) returns boolean
language sql stable security definer set search_path = public as $$
  select p_valor is null or exists (select 1 from gh_listas where lista = p_lista and valor = p_valor)
$$;

-- El conductor entra "directo con APL" cuando el carro es de la empresa o va de supernumerario.
create or replace function public._gh_es_apl(p_propietario text) returns boolean
language sql immutable as $$
  select upper(coalesce(p_propietario, '')) ~ '^\s*(APL\y|AUTOBUSES|SUPERNUMERARIO)'
$$;

-- ---------------------------------------------------------------------------------------------------
-- 2) TIPO Y CAUSA DEL RETIRO en cada vinculación (la hoja de Google no los trae; el trigger del perfil y
--    la sincronización NO tocan estas columnas)
-- ---------------------------------------------------------------------------------------------------
alter table public.perfil_vinculaciones
  add column if not exists retiro_tipo    text,
  add column if not exists retiro_causa   text,
  add column if not exists retiro_detalle text,
  add column if not exists retiro_fuente  text,
  add column if not exists retiro_por     text,
  add column if not exists retiro_en      timestamptz;

create or replace function public.gh_vinc_retiro_valida() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.retiro_tipo is distinct from old.retiro_tipo and not _gh_en_lista('RETIRO_TIPO', new.retiro_tipo) then
    raise exception 'Tipo de retiro no válido: %', new.retiro_tipo;
  end if;
  if new.retiro_causa is distinct from old.retiro_causa and not _gh_en_lista('RETIRO_CAUSA', new.retiro_causa) then
    raise exception 'Causa de retiro no válida: %', new.retiro_causa;
  end if;
  return new;
end $$;
drop trigger if exists gh_vinc_retiro_valida_trg on public.perfil_vinculaciones;
create trigger gh_vinc_retiro_valida_trg before update of retiro_tipo, retiro_causa on public.perfil_vinculaciones
  for each row execute function public.gh_vinc_retiro_valida();

-- ---------------------------------------------------------------------------------------------------
-- 3) HOJAS DE VIDA RECIBIDAS (las mismas columnas del Excel de GH: fecha, cédula, nombre y los tres filtros)
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_hojas_vida (
  id             bigserial primary key,
  fecha_recibida date not null,
  fecha_exacta   boolean not null default true,     -- el Excel solo traía el MES: se guarda el día 1 y false
  cedula         text,
  nombre         text not null,
  tipo           text not null default 'CONDUCTOR' check (tipo in ('CONDUCTOR', 'ADMINISTRATIVO')),
  cargo          text,
  filtro1        text,   -- 1er filtro: Gestión Humana (requisitos, antecedentes, SARLAFT, referencias)
  filtro2        text,   -- 2º filtro: Junta / Gerencia
  filtro3        text,   -- 3er filtro: exámenes médicos y prueba de conducción
  resultado      text,
  observacion    text,
  texto_original jsonb,  -- lo que decía el Excel, tal cual
  origen         text not null default 'APP',
  creado_por     text,
  creado_en      timestamptz not null default now(),
  actualizado_por text,
  actualizado_en timestamptz
);
create index if not exists gh_hv_fecha_idx on public.gh_hojas_vida (fecha_recibida);
create index if not exists gh_hv_cedula_idx on public.gh_hojas_vida (cedula);

create or replace function public.gh_hv_antes() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text;
begin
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
create trigger gh_hv_antes_trg before insert or update on public.gh_hojas_vida for each row execute function public.gh_hv_antes();

-- Estado de una hoja de vida: el resultado final o, si no lo tiene, el primer filtro que no pasó.
-- "No aprobado" sin decir quién: cuenta para quien tenía la hoja en esa etapa (1 GH, 2 junta, 3 SST).
create or replace function public._gh_hv_estado(f1 text, f2 text, f3 text, res text,
                                                out estado text, out grupo text, out etapa int)
language plpgsql stable security definer set search_path = public as $$
declare
  f text[] := array[f1, f2, f3];
  g text;
  i int;
begin
  if res is not null then
    select l.grupo into g from gh_listas l where l.lista = 'HV_ESTADO' and l.valor = res;
    estado := res; grupo := g; etapa := 4;
    if g = 'NEGADA' then
      for i in 1..3 loop
        if f[i] is not null and coalesce((select l.grupo from gh_listas l where l.lista = 'HV_ESTADO' and l.valor = f[i]), '') <> 'APROBADO' then
          etapa := i; exit;
        end if;
      end loop;
    end if;
  else
    for i in 1..3 loop
      if f[i] is not null then
        select l.grupo into g from gh_listas l where l.lista = 'HV_ESTADO' and l.valor = f[i];
        if coalesce(g, '') <> 'APROBADO' then estado := f[i]; grupo := g; etapa := i; exit; end if;
      end if;
    end loop;
    if estado is null then
      estado := 'En proceso'; grupo := 'PENDIENTE';
      etapa := case when f3 is not null then 4 when f2 is not null then 3 when f1 is not null then 2 else 1 end;
    end if;
  end if;
  if grupo = 'NEGADA' then
    grupo := case etapa when 2 then 'NEGADA_JUNTA' when 3 then 'NEGADA_SST' else 'NEGADA_GH' end;
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 4) SOLICITUDES DE REINTEGRO (formato de reintegros de GH)
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_reintegros (
  id                  bigserial primary key,
  cedula              text not null,
  nombre              text,
  fecha_solicitud     date,
  solicita_con        text,     -- con qué afiliado (o APL) pide volver
  afiliados_anteriores text,
  carpeta             text,
  fecha_areas         date,     -- cuándo se pidió concepto a las áreas
  respuesta           text,
  fecha_respuesta     date,
  observacion         text,
  texto_original      jsonb,
  origen              text not null default 'APP',
  creado_por          text,
  creado_en           timestamptz not null default now(),
  actualizado_por     text,
  actualizado_en      timestamptz
);
create index if not exists gh_reint_fecha_idx on public.gh_reintegros (fecha_solicitud);
create index if not exists gh_reint_cedula_idx on public.gh_reintegros (cedula);

create or replace function public.gh_reint_antes() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.cedula := nullif(regexp_replace(coalesce(new.cedula, ''), '\D', '', 'g'), '');
  if new.cedula is null then raise exception 'Falta la cédula de la persona.'; end if;
  new.nombre := nullif(upper(btrim(regexp_replace(coalesce(new.nombre, ''), '\s+', ' ', 'g'))), '');
  if new.nombre is null then
    select p.nombre into new.nombre from perfilsociodemografico p where p.cedula = new.cedula;
  end if;
  new.respuesta := nullif(btrim(new.respuesta), '');
  if not _gh_en_lista('REINTEGRO_RESPUESTA', new.respuesta) then raise exception 'Respuesta no válida: %', new.respuesta; end if;
  if new.fecha_solicitud > current_date + 1 then raise exception 'La fecha de la solicitud no puede ser futura.'; end if;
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
drop trigger if exists gh_reint_antes_trg on public.gh_reintegros;
create trigger gh_reint_antes_trg before insert or update on public.gh_reintegros for each row execute function public.gh_reint_antes();

-- ---------------------------------------------------------------------------------------------------
-- 5) FICHAS DE LOS INDICADORES (copiadas del libro de GH), ANÁLISIS DEL MES y lo que GH REPORTÓ en Excel
-- ---------------------------------------------------------------------------------------------------
create table if not exists public.gh_ind_fichas (
  codigo         text primary key,
  orden          int  not null,
  nombre         text not null,
  objetivo       text,
  proceso        text default 'Gestión Humana',
  responsable    text,
  conocer        text,
  formula        text,
  fuente         text,
  frecuencia     text default 'Mensual',
  tendencia      text,
  unidad         text default '%',
  meta_conductor numeric,
  meta_admin     numeric,
  cumple_desde   numeric default 0.8,
  sentido        text not null default 'MAYOR' check (sentido in ('MAYOR', 'MENOR')),
  principal      text,       -- qué número del indicador se compara con la meta
  nota           text,
  actualizado_por text,
  actualizado_en timestamptz
);
insert into public.gh_ind_fichas (codigo, orden, nombre, objetivo, responsable, conocer, formula, fuente, tendencia,
                                  meta_conductor, meta_admin, cumple_desde, sentido, principal, nota) values
  ('HV_VINCULADAS', 1, 'Volumen de hojas de vida de candidatos vinculados o pendientes',
   'Identificar la cantidad de conductores vinculados o pendientes', 'Auxiliar de Gestión Humana', 'Talento Humano, Propietarios',
   '# hojas de vida vinculadas, pendientes y que renunciaron al proceso × 100 % / # total de hojas de vida',
   'Hojas de vida registradas en el ERP y los ingresos del Personal', 'Ascendente', 27, null, 0.8, 'MAYOR', 'vinculadas',
   'Vinculadas = conductores que ingresaron en el mes (sale solo del Personal). Cumple si llega al 80 % de la meta.'),
  ('HV_NEGADAS', 2, 'Volumen de hojas de vida de candidatos negados',
   'Identificar la cantidad de conductores negados', 'Auxiliar de Gestión Humana', 'Talento Humano, Propietarios',
   '# hojas de vida negadas × 100 % / # total de hojas de vida de candidatos',
   'Hojas de vida registradas en el ERP', 'Ascendente', 14, null, 0.8, 'MENOR', 'negadas',
   'En el libro de GH la meta es 14 con «>= 80 % cumple»: aquí se tomó como tope (cumple si no pasa de 14). Confirmar con GH.'),
  ('INGRESO_APL', 3, 'Cantidad de conductores directos con APL y con afiliado',
   'Identificar la cantidad de conductores vinculados con afiliado o con APL', 'Auxiliar de Gestión Humana', 'Talento Humano, Propietarios',
   '# conductores que ingresan con APL o con afiliado × 100 % / # conductores que ingresan',
   'Ingresos del Personal: propietario del carro (la empresa o supernumerario = directo APL)', 'Ascendente', null, null, 0.8, 'MAYOR', 'apl', null),
  ('TIPO_RETIRO', 4, 'Tipo de desvinculación',
   'Establecer la rotación del personal de la compañía', 'Analista de Gestión Humana', 'Talento Humano, Gerencia',
   '# retiros de cada tipo × 100 % / # retiros del mes',
   'Retiros del Personal con su tipo (bandeja 🚪 Retiros sin motivo)', 'Descendente', 18, 2, 0.8, 'MENOR', 'retiros',
   'Meta como tope de retiros del mes: 18 conductores y 2 administrativos (libro de GH).'),
  ('MOTIVO_RETIRO', 5, 'Motivos de retiro',
   'Establecer la rotación del personal de la compañía', 'Analista de Gestión Humana', 'Talento Humano, Gerencia',
   '# retiros por cada motivo × 100 % / # retiros del mes',
   'Retiros del Personal con su causa (bandeja 🚪 Retiros sin motivo)', 'Descendente', 11, 1, 0.8, 'MENOR', 'retiros',
   'En el libro de GH la meta de este indicador es 11 conductores y 1 administrativo; en el de tipo de desvinculación es 18 y 2. Confirmar cuál aplica.'),
  ('ROTACION', 6, 'Índice de rotación de personal',
   'Medir qué parte de la planta se retira cada mes y cuánto alcanza a durar', 'Analista de Gestión Humana', 'Talento Humano, Gerencia',
   '# retiros del mes × 100 % / planta al cierre del mes',
   'Personal (ingresos y retiros)', 'Descendente', null, null, 0.8, 'MENOR', 'rotacion',
   'Agregado en el ERP (no está en el libro de GH): también los días promedio que duran los que se van (página del Power BI) y los que se van antes de 3 meses.'),
  ('REINTEGROS', 7, 'Solicitudes de reintegro',
   'Seguir las solicitudes de reingreso de personal retirado y su respuesta', 'Auxiliar de Gestión Humana', 'Talento Humano, Gerencia, Propietarios',
   '# solicitudes autorizadas × 100 % / # solicitudes del mes',
   'Registro 🔁 Reintegros (formato de reintegros de GH)', null, null, null, 0.8, 'MAYOR', 'solicitudes', null)
on conflict (codigo) do nothing;

create table if not exists public.gh_ind_analisis (
  codigo       text not null references public.gh_ind_fichas (codigo),
  tipo_persona text not null check (tipo_persona in ('CONDUCTOR', 'ADMINISTRATIVO')),
  mes          date not null check (extract(day from mes) = 1),
  analisis     text,
  acciones     text,
  por          text,
  en           timestamptz not null default now(),
  primary key (codigo, tipo_persona, mes)
);

create table if not exists public.gh_ind_reportado (
  codigo       text not null,
  tipo_persona text not null,
  mes          date not null,
  parametro    text not null,
  valor        numeric,
  primary key (codigo, tipo_persona, mes, parametro)
);

-- ---------------------------------------------------------------------------------------------------
-- 6) PERMISOS: solo administración y Gestión Humana (es_talento_humano). Lo que se escribe fuera de las
--    tablas de registro va por funciones.
-- ---------------------------------------------------------------------------------------------------
alter table public.gh_listas        enable row level security;
alter table public.gh_hojas_vida    enable row level security;
alter table public.gh_reintegros    enable row level security;
alter table public.gh_ind_fichas    enable row level security;
alter table public.gh_ind_analisis  enable row level security;
alter table public.gh_ind_reportado enable row level security;
drop policy if exists gh_listas_th on public.gh_listas;
create policy gh_listas_th on public.gh_listas for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists gh_hv_th on public.gh_hojas_vida;
create policy gh_hv_th on public.gh_hojas_vida for all to authenticated
  using ((select public.es_talento_humano())) with check ((select public.es_talento_humano()));
drop policy if exists gh_reint_th on public.gh_reintegros;
create policy gh_reint_th on public.gh_reintegros for all to authenticated
  using ((select public.es_talento_humano())) with check ((select public.es_talento_humano()));
drop policy if exists gh_fichas_th on public.gh_ind_fichas;
create policy gh_fichas_th on public.gh_ind_fichas for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists gh_analisis_th on public.gh_ind_analisis;
create policy gh_analisis_th on public.gh_ind_analisis for select to authenticated using ((select public.es_talento_humano()));
drop policy if exists gh_reportado_th on public.gh_ind_reportado;
create policy gh_reportado_th on public.gh_ind_reportado for select to authenticated using ((select public.es_talento_humano()));
revoke all on public.gh_listas, public.gh_hojas_vida, public.gh_reintegros, public.gh_ind_fichas, public.gh_ind_analisis,
  public.gh_ind_reportado from anon, public;
grant select on public.gh_listas, public.gh_ind_fichas, public.gh_ind_analisis, public.gh_ind_reportado to authenticated;
grant select, insert, update, delete on public.gh_hojas_vida, public.gh_reintegros to authenticated;
grant usage, select on sequence public.gh_hojas_vida_id_seq, public.gh_reintegros_id_seq to authenticated;

-- ---------------------------------------------------------------------------------------------------
-- 7) LOS INDICADORES DEL AÑO, MES POR MES (un solo viaje a la base)
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_ind_datos(p_anio int default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_anio int := coalesce(p_anio, extract(year from current_date)::int);
  d1 date;
  d2 date;
  r jsonb;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if v_anio < 2019 or v_anio > extract(year from current_date)::int then raise exception 'Año fuera de rango.'; end if;
  d1 := make_date(v_anio, 1, 1); d2 := make_date(v_anio + 1, 1, 1);
  with m as (
    select n, make_date(v_anio, n, 1) ini, (make_date(v_anio, n, 1) + interval '1 month')::date fin,
           least((make_date(v_anio, n, 1) + interval '1 month - 1 day')::date, current_date) cierre
      from generate_series(1, 12) n),
  t as (select unnest(array['CONDUCTOR', 'ADMINISTRATIVO']) tp),
  v as (select v.id, v.cedula, v.tipo, v.fecha_ingreso, v.fecha_retiro, v.retiro_tipo, v.retiro_causa, v.area,
               v.nombre_propietario, p.estado est_p
          from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula),
  c as (
    select t.tp, m.n,
      case when m.ini > current_date then null else
        (select count(distinct v.cedula) from v where v.tipo = t.tp and v.fecha_ingreso <= m.cierre
            and ((v.fecha_retiro is null and v.est_p = 'ACTIVO') or v.fecha_retiro > m.cierre)) end planta,
      (select count(*) from v where v.tipo = t.tp and v.fecha_ingreso >= m.ini and v.fecha_ingreso < m.fin) ingresos,
      (select count(*) from v where v.tipo = t.tp and v.fecha_ingreso >= m.ini and v.fecha_ingreso < m.fin
          and exists (select 1 from perfil_vinculaciones w where w.cedula = v.cedula and w.fecha_ingreso < v.fecha_ingreso)) reingresos,
      (select count(*) from v where v.tipo = t.tp and v.fecha_ingreso >= m.ini and v.fecha_ingreso < m.fin
          and _gh_es_apl(v.nombre_propietario)) apl,
      (select count(*) from v where v.tipo = t.tp and v.fecha_ingreso >= m.ini and v.fecha_ingreso < m.fin
          and btrim(coalesce(v.nombre_propietario, '')) = '') sin_prop,
      (select count(*) from v where v.tipo = t.tp and v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin) retiros,
      (select count(*) from v where v.tipo = t.tp and v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin
          and v.fecha_retiro - v.fecha_ingreso < 90) antes_90,
      (select round(avg(v.fecha_retiro - v.fecha_ingreso)) from v where v.tipo = t.tp and v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin) dias_prom,
      (select count(*) from v where v.tipo = t.tp and v.fecha_retiro >= m.ini and v.fecha_retiro < m.fin
          and (v.retiro_tipo is null or v.retiro_causa is null)) sin_motivo
    from t cross join m),
  d as (
    select v.tipo tp, 'tipo' clave, coalesce(v.retiro_tipo, '(sin tipo)') valor, extract(month from v.fecha_retiro)::int n, count(*) cnt
      from v where v.fecha_retiro >= d1 and v.fecha_retiro < d2 group by 1, 2, 3, 4
    union all
    select v.tipo, 'causa', coalesce(v.retiro_causa, '(sin causa)'), extract(month from v.fecha_retiro)::int, count(*)
      from v where v.fecha_retiro >= d1 and v.fecha_retiro < d2 group by 1, 2, 3, 4
    union all
    select v.tipo, 'area', coalesce(nullif(btrim(upper(v.area)), ''), '(sin área)'), extract(month from v.fecha_retiro)::int, count(*)
      from v where v.fecha_retiro >= d1 and v.fecha_retiro < d2 group by 1, 2, 3, 4),
  da as (
    select k.tp, k.clave, k.valor, jsonb_agg(coalesce(d.cnt, 0) order by m.n) arr
      from (select distinct tp, clave, valor from d) k cross join m
      left join d on d.tp = k.tp and d.clave = k.clave and d.valor = k.valor and d.n = m.n
     group by 1, 2, 3),
  h as (
    select hv.id, hv.tipo, hv.cedula, hv.fecha_recibida, e.grupo, extract(month from hv.fecha_recibida)::int n
      from gh_hojas_vida hv cross join lateral _gh_hv_estado(hv.filtro1, hv.filtro2, hv.filtro3, hv.resultado) e
     where hv.fecha_recibida >= d1 and hv.fecha_recibida < d2),
  hc as (
    select t.tp, m.n,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n) registradas,
      (select count(*) from v where v.tipo = t.tp and v.fecha_ingreso >= m.ini and v.fecha_ingreso < m.fin
          and not exists (select 1 from gh_hojas_vida x where x.cedula = v.cedula
                            and x.fecha_recibida between v.fecha_ingreso - 150 and v.fecha_ingreso + 15)) ingresos_sin_hv,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'APROBADO') aprobadas,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_GH') neg_gh,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_GERENCIA') neg_gerencia,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_JUNTA') neg_junta,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_SST') neg_sst,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_CONDUCCION') neg_conduccion,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'NEGADA_AFILIADO') neg_afiliado,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'RENUNCIO') renunciaron,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'APLAZADA') aplazadas,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.grupo = 'PENDIENTE') pendientes,
      (select count(*) from h where h.tipo = t.tp and h.n = m.n and h.cedula is not null
          and exists (select 1 from perfil_vinculaciones w where w.cedula = h.cedula and w.fecha_ingreso < h.fecha_recibida)) reingresos
    from t cross join m),
  rg as (select rr.id, rr.cedula, rr.respuesta, rr.fecha_solicitud, extract(month from rr.fecha_solicitud)::int n
           from gh_reintegros rr where rr.fecha_solicitud >= d1 and rr.fecha_solicitud < d2),
  rc as (
    select m.n,
      count(rg.id) solicitudes,
      count(rg.id) filter (where rg.respuesta = 'Autorizado') autorizados,
      count(rg.id) filter (where rg.respuesta = 'No autorizado') no_autorizados,
      count(rg.id) filter (where rg.respuesta is null) sin_respuesta,
      count(rg.id) filter (where rg.respuesta is not null and rg.respuesta not in ('Autorizado', 'No autorizado')) otras,
      count(rg.id) filter (where rg.respuesta = 'Autorizado' and exists (select 1 from perfil_vinculaciones w
                             where w.cedula = rg.cedula and w.fecha_ingreso >= rg.fecha_solicitud)) reingresaron
      from m left join rg on rg.n = m.n group by m.n),
  rp1 as (
    select k.codigo, k.tipo_persona, k.parametro, jsonb_agg(x.valor order by m.n) arr
      from (select distinct codigo, tipo_persona, parametro from gh_ind_reportado where mes >= d1 and mes < d2) k
      cross join m
      left join gh_ind_reportado x on x.codigo = k.codigo and x.tipo_persona = k.tipo_persona and x.parametro = k.parametro and x.mes = m.ini
     group by 1, 2, 3),
  rp2 as (select codigo, tipo_persona, jsonb_object_agg(parametro, arr) o from rp1 group by 1, 2),
  rp3 as (select codigo, jsonb_object_agg(tipo_persona, o) o from rp2 group by 1)
  select jsonb_build_object(
    'anio', v_anio,
    'hoy', current_date,
    'serie', (select jsonb_object_agg(z.tp, z.o) from (
        select c.tp, jsonb_build_object(
          'planta', jsonb_agg(c.planta order by c.n), 'ingresos', jsonb_agg(c.ingresos order by c.n),
          'reingresos', jsonb_agg(c.reingresos order by c.n), 'apl', jsonb_agg(c.apl order by c.n),
          'afiliado', jsonb_agg(c.ingresos - c.apl - c.sin_prop order by c.n), 'sin_prop', jsonb_agg(c.sin_prop order by c.n),
          'retiros', jsonb_agg(c.retiros order by c.n), 'antes_90', jsonb_agg(c.antes_90 order by c.n),
          'dias_prom', jsonb_agg(c.dias_prom order by c.n), 'sin_motivo', jsonb_agg(c.sin_motivo order by c.n),
          'tipo', coalesce((select jsonb_object_agg(da.valor, da.arr) from da where da.tp = c.tp and da.clave = 'tipo'), '{}'::jsonb),
          'causa', coalesce((select jsonb_object_agg(da.valor, da.arr) from da where da.tp = c.tp and da.clave = 'causa'), '{}'::jsonb),
          'area', coalesce((select jsonb_object_agg(da.valor, da.arr) from da where da.tp = c.tp and da.clave = 'area'), '{}'::jsonb)) o
        from c group by c.tp) z),
    'hv', (select jsonb_object_agg(z.tp, z.o) from (
        select hc.tp, jsonb_build_object(
          'registradas', jsonb_agg(hc.registradas order by hc.n), 'ingresos_sin_hv', jsonb_agg(hc.ingresos_sin_hv order by hc.n),
          'recibidas', jsonb_agg(hc.registradas + hc.ingresos_sin_hv order by hc.n), 'aprobadas', jsonb_agg(hc.aprobadas order by hc.n),
          'negadas', jsonb_agg(hc.neg_gh + hc.neg_gerencia + hc.neg_junta + hc.neg_sst + hc.neg_conduccion + hc.neg_afiliado order by hc.n),
          'neg_gh', jsonb_agg(hc.neg_gh order by hc.n), 'neg_gerencia', jsonb_agg(hc.neg_gerencia order by hc.n),
          'neg_junta', jsonb_agg(hc.neg_junta order by hc.n), 'neg_sst', jsonb_agg(hc.neg_sst order by hc.n),
          'neg_conduccion', jsonb_agg(hc.neg_conduccion order by hc.n), 'neg_afiliado', jsonb_agg(hc.neg_afiliado order by hc.n),
          'renunciaron', jsonb_agg(hc.renunciaron order by hc.n), 'aplazadas', jsonb_agg(hc.aplazadas order by hc.n),
          'pendientes', jsonb_agg(hc.pendientes order by hc.n), 'reingresos', jsonb_agg(hc.reingresos order by hc.n)) o
        from hc group by hc.tp) z),
    'reintegros', (select jsonb_build_object(
          'solicitudes', jsonb_agg(rc.solicitudes order by rc.n), 'autorizados', jsonb_agg(rc.autorizados order by rc.n),
          'no_autorizados', jsonb_agg(rc.no_autorizados order by rc.n), 'sin_respuesta', jsonb_agg(rc.sin_respuesta order by rc.n),
          'otras', jsonb_agg(rc.otras order by rc.n), 'reingresaron', jsonb_agg(rc.reingresaron order by rc.n)) from rc)
        || jsonb_build_object('sin_fecha', (select count(*) from gh_reintegros where fecha_solicitud is null)),
    'reportado', coalesce((select jsonb_object_agg(codigo, o) from rp3), '{}'::jsonb),
    'fichas', (select jsonb_agg(to_jsonb(f) order by f.orden) from gh_ind_fichas f),
    'analisis', coalesce((select jsonb_agg(to_jsonb(a)) from gh_ind_analisis a where a.mes >= d1 and a.mes < d2), '[]'::jsonb),
    'listas', (select jsonb_object_agg(z.lista, z.vals) from (
        select lista, jsonb_agg(jsonb_build_object('valor', valor, 'grupo', grupo) order by orden, valor) vals
          from gh_listas where activo group by lista) z),
    'pendientes', jsonb_build_object(
        'sin_motivo', (select count(*) from perfil_vinculaciones where fecha_retiro >= date '2026-01-01'
                         and (retiro_tipo is null or retiro_causa is null)),
        'abiertas', (select count(*) from perfil_vinculaciones v join perfilsociodemografico p on p.cedula = v.cedula
                       where v.fecha_retiro is null and p.estado <> 'ACTIVO'))
  ) into r;
  return r;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 8) QUIÉNES SON: la lista de personas detrás de cada número (p_mes null = todo el año)
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_ind_quienes(p_anio int, p_mes int, p_tipo text, p_clave text, p_valor text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  d1 date; d2 date; v_cierre date; r jsonb;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if p_mes is not null and (p_mes < 1 or p_mes > 12) then raise exception 'Mes no válido.'; end if;
  d1 := make_date(p_anio, coalesce(p_mes, 1), 1);
  d2 := case when p_mes is null then make_date(p_anio + 1, 1, 1) else (d1 + interval '1 month')::date end;
  v_cierre := least(d2 - 1, current_date);
  if p_clave in ('ingresos', 'vinculadas', 'reingresos', 'apl', 'afiliado', 'sin_prop', 'ingresos_sin_hv') then
    select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'cedula', v.cedula, 'nombre', p.nombre, 'cargo', v.cargo, 'area', v.area,
             'fecha_ingreso', v.fecha_ingreso, 'fecha_retiro', v.fecha_retiro, 'propietario', v.nombre_propietario,
             'centro_costos', v.centro_costos, 'directo_apl', _gh_es_apl(v.nombre_propietario),
             'reingreso', exists (select 1 from perfil_vinculaciones w where w.cedula = v.cedula and w.fecha_ingreso < v.fecha_ingreso))
             order by v.fecha_ingreso, p.nombre), '[]'::jsonb) into r
      from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula
     where v.tipo = p_tipo and v.fecha_ingreso >= d1 and v.fecha_ingreso < d2
       and (p_clave in ('ingresos', 'vinculadas')
            or (p_clave = 'reingresos' and exists (select 1 from perfil_vinculaciones w where w.cedula = v.cedula and w.fecha_ingreso < v.fecha_ingreso))
            or (p_clave = 'apl' and _gh_es_apl(v.nombre_propietario))
            or (p_clave = 'afiliado' and not _gh_es_apl(v.nombre_propietario) and btrim(coalesce(v.nombre_propietario, '')) <> '')
            or (p_clave = 'sin_prop' and btrim(coalesce(v.nombre_propietario, '')) = '')
            or (p_clave = 'ingresos_sin_hv' and not exists (select 1 from gh_hojas_vida x where x.cedula = v.cedula
                  and x.fecha_recibida between v.fecha_ingreso - 150 and v.fecha_ingreso + 15)));
  elsif p_clave in ('retiros', 'antes_90', 'sin_motivo', 'tipo', 'causa', 'area') then
    select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'cedula', v.cedula, 'nombre', p.nombre, 'cargo', v.cargo, 'area', v.area,
             'fecha_ingreso', v.fecha_ingreso, 'fecha_retiro', v.fecha_retiro, 'dias', v.fecha_retiro - v.fecha_ingreso,
             'retiro_tipo', v.retiro_tipo, 'retiro_causa', v.retiro_causa, 'retiro_detalle', v.retiro_detalle,
             'novedad_retiro', v.novedad_retiro) order by v.fecha_retiro, p.nombre), '[]'::jsonb) into r
      from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula
     where v.tipo = p_tipo and v.fecha_retiro >= d1 and v.fecha_retiro < d2
       and (p_clave = 'retiros'
            or (p_clave = 'antes_90' and v.fecha_retiro - v.fecha_ingreso < 90)
            or (p_clave = 'sin_motivo' and (v.retiro_tipo is null or v.retiro_causa is null))
            or (p_clave = 'tipo' and coalesce(v.retiro_tipo, '(sin tipo)') = p_valor)
            or (p_clave = 'causa' and coalesce(v.retiro_causa, '(sin causa)') = p_valor)
            or (p_clave = 'area' and coalesce(nullif(btrim(upper(v.area)), ''), '(sin área)') = p_valor));
  elsif p_clave = 'planta' then
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'cedula', x.cedula, 'nombre', x.nombre, 'cargo', x.cargo, 'area', x.area,
             'fecha_ingreso', x.fecha_ingreso, 'fecha_retiro', x.fecha_retiro) order by x.nombre), '[]'::jsonb) into r
      from (select distinct on (v.cedula) v.id, v.cedula, p.nombre, v.cargo, v.area, v.fecha_ingreso, v.fecha_retiro
              from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula
             where v.tipo = p_tipo and v.fecha_ingreso <= v_cierre
               and ((v.fecha_retiro is null and p.estado = 'ACTIVO') or v.fecha_retiro > v_cierre)
             order by v.cedula, v.fecha_ingreso desc) x;
  elsif p_clave in ('hv', 'hv_grupo', 'hv_negadas') then
    select coalesce(jsonb_agg(jsonb_build_object('id', hv.id, 'cedula', hv.cedula, 'nombre', hv.nombre, 'cargo', hv.cargo,
             'fecha_recibida', hv.fecha_recibida, 'fecha_exacta', hv.fecha_exacta, 'filtro1', hv.filtro1, 'filtro2', hv.filtro2,
             'filtro3', hv.filtro3, 'resultado', hv.resultado, 'estado', e.estado, 'grupo', e.grupo, 'etapa', e.etapa,
             'observacion', hv.observacion) order by hv.fecha_recibida, hv.nombre), '[]'::jsonb) into r
      from gh_hojas_vida hv cross join lateral _gh_hv_estado(hv.filtro1, hv.filtro2, hv.filtro3, hv.resultado) e
     where hv.tipo = p_tipo and hv.fecha_recibida >= d1 and hv.fecha_recibida < d2
       and (p_clave = 'hv' or (p_clave = 'hv_grupo' and e.grupo = p_valor) or (p_clave = 'hv_negadas' and e.grupo like 'NEGADA%'));
  elsif p_clave = 'reintegros' then
    select coalesce(jsonb_agg(jsonb_build_object('id', rr.id, 'cedula', rr.cedula, 'nombre', rr.nombre, 'fecha_solicitud', rr.fecha_solicitud,
             'solicita_con', rr.solicita_con, 'respuesta', rr.respuesta, 'fecha_respuesta', rr.fecha_respuesta, 'carpeta', rr.carpeta)
             order by rr.fecha_solicitud, rr.nombre), '[]'::jsonb) into r
      from gh_reintegros rr
     where rr.fecha_solicitud >= d1 and rr.fecha_solicitud < d2
       and (p_valor is null or (p_valor = '(sin respuesta)' and rr.respuesta is null) or rr.respuesta = p_valor);
  else
    raise exception 'No conozco esa cuenta: %', p_clave;
  end if;
  return r;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- 9) BANDEJA 🚪 RETIROS SIN MOTIVO y cómo se completa
-- ---------------------------------------------------------------------------------------------------
create or replace function public.gh_retiros_pendientes(p_desde date default date '2026-01-01') returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  select jsonb_build_object(
    'sin_motivo', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'cedula', v.cedula, 'nombre', p.nombre, 'tipo', v.tipo,
          'cargo', v.cargo, 'area', v.area, 'fecha_ingreso', v.fecha_ingreso, 'fecha_retiro', v.fecha_retiro,
          'dias', v.fecha_retiro - v.fecha_ingreso, 'retiro_tipo', v.retiro_tipo, 'retiro_causa', v.retiro_causa,
          'retiro_detalle', v.retiro_detalle, 'novedad_retiro', v.novedad_retiro) order by v.fecha_retiro desc, p.nombre)
        from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula
       where v.fecha_retiro >= p_desde and (v.retiro_tipo is null or v.retiro_causa is null)), '[]'::jsonb),
    -- vinculaciones que siguen abiertas aunque la persona ya no está (o que quedaron dos abiertas)
    'abiertas', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'cedula', v.cedula, 'nombre', p.nombre, 'tipo', v.tipo,
          'cargo', v.cargo, 'fecha_ingreso', v.fecha_ingreso, 'estado_persona', p.estado,
          'fecha_retiro_perfil', p.fecha_retiro, 'duplicada', p.estado = 'ACTIVO') order by v.fecha_ingreso desc)
        from perfil_vinculaciones v left join perfilsociodemografico p on p.cedula = v.cedula
       where v.fecha_retiro is null
         and (coalesce(p.estado, '') <> 'ACTIVO'
              or exists (select 1 from perfil_vinculaciones w where w.cedula = v.cedula and w.fecha_retiro is null
                           and w.fecha_ingreso > v.fecha_ingreso))), '[]'::jsonb)
  ) into r;
  return r;
end $$;

create or replace function public.gh_retiros_pendientes_n() returns int
language sql stable security definer set search_path = public as $$
  select case when not es_talento_humano() then 0 else
    (select count(*)::int from perfil_vinculaciones where fecha_retiro >= date '2026-01-01' and (retiro_tipo is null or retiro_causa is null))
  end
$$;

create or replace function public.gh_retiro_motivo(p_id bigint, p_tipo text, p_causa text, p_detalle text default null,
                                                   p_fecha_retiro date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v perfil_vinculaciones%rowtype;
  v_est text;
  v_mas_nueva boolean;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if p_tipo is null or not _gh_en_lista('RETIRO_TIPO', p_tipo) then raise exception 'Elige el tipo de retiro.'; end if;
  if p_causa is null or not _gh_en_lista('RETIRO_CAUSA', p_causa) then raise exception 'Elige la causa del retiro.'; end if;
  select * into v from perfil_vinculaciones where id = p_id for update;
  if not found then raise exception 'No encontré esa vinculación.'; end if;
  if v.fecha_retiro is null then
    select p.estado into v_est from perfilsociodemografico p where p.cedula = v.cedula;
    v_mas_nueva := exists (select 1 from perfil_vinculaciones w where w.cedula = v.cedula and w.id <> v.id and w.fecha_ingreso > v.fecha_ingreso);
    if coalesce(v_est, '') = 'ACTIVO' and not v_mas_nueva then
      raise exception 'La persona sigue activa: el retiro se registra primero en la hoja de personal.';
    end if;
    if p_fecha_retiro is null then raise exception 'Falta la fecha del retiro.'; end if;
    if p_fecha_retiro < v.fecha_ingreso or p_fecha_retiro > current_date then
      raise exception 'La fecha del retiro debe estar entre el ingreso y hoy.';
    end if;
    if v_mas_nueva and p_fecha_retiro >= (select min(w.fecha_ingreso) from perfil_vinculaciones w
                                           where w.cedula = v.cedula and w.fecha_ingreso > v.fecha_ingreso) then
      raise exception 'La fecha del retiro debe ser antes del siguiente ingreso.';
    end if;
  end if;
  update perfil_vinculaciones set
    fecha_retiro   = coalesce(fecha_retiro, p_fecha_retiro),
    estado         = case when fecha_retiro is null then 'INACTIVO' else estado end,
    retiro_tipo    = p_tipo,
    retiro_causa   = p_causa,
    retiro_detalle = coalesce(nullif(btrim(p_detalle), ''), retiro_detalle),
    retiro_fuente  = 'APP',
    retiro_por     = auth.jwt() ->> 'email',
    retiro_en      = now()
   where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- Metas y textos de la ficha (lo que no viene se deja como estaba)
create or replace function public.gh_ind_ficha_guardar(p_codigo text, p_cambios jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k text;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  for k in select jsonb_object_keys(coalesce(p_cambios, '{}'::jsonb)) loop
    if k not in ('nombre', 'objetivo', 'responsable', 'conocer', 'formula', 'fuente', 'frecuencia', 'tendencia', 'meta_conductor',
                 'meta_admin', 'cumple_desde', 'sentido', 'nota') then
      raise exception 'No se puede cambiar %', k;
    end if;
  end loop;
  if p_cambios ? 'sentido' and p_cambios ->> 'sentido' not in ('MAYOR', 'MENOR') then raise exception 'Sentido no válido.'; end if;
  if p_cambios ? 'cumple_desde' and ((p_cambios ->> 'cumple_desde')::numeric <= 0 or (p_cambios ->> 'cumple_desde')::numeric > 1) then
    raise exception 'El rango de cumplimiento va de 0 a 100 %%.';
  end if;
  update gh_ind_fichas set
    nombre         = case when p_cambios ? 'nombre' then coalesce(nullif(btrim(p_cambios ->> 'nombre'), ''), nombre) else nombre end,
    objetivo       = case when p_cambios ? 'objetivo' then nullif(btrim(p_cambios ->> 'objetivo'), '') else objetivo end,
    responsable    = case when p_cambios ? 'responsable' then nullif(btrim(p_cambios ->> 'responsable'), '') else responsable end,
    conocer        = case when p_cambios ? 'conocer' then nullif(btrim(p_cambios ->> 'conocer'), '') else conocer end,
    formula        = case when p_cambios ? 'formula' then nullif(btrim(p_cambios ->> 'formula'), '') else formula end,
    fuente         = case when p_cambios ? 'fuente' then nullif(btrim(p_cambios ->> 'fuente'), '') else fuente end,
    frecuencia     = case when p_cambios ? 'frecuencia' then nullif(btrim(p_cambios ->> 'frecuencia'), '') else frecuencia end,
    tendencia      = case when p_cambios ? 'tendencia' then nullif(btrim(p_cambios ->> 'tendencia'), '') else tendencia end,
    meta_conductor = case when p_cambios ? 'meta_conductor' then (nullif(p_cambios ->> 'meta_conductor', ''))::numeric else meta_conductor end,
    meta_admin     = case when p_cambios ? 'meta_admin' then (nullif(p_cambios ->> 'meta_admin', ''))::numeric else meta_admin end,
    cumple_desde   = case when p_cambios ? 'cumple_desde' then (p_cambios ->> 'cumple_desde')::numeric else cumple_desde end,
    sentido        = case when p_cambios ? 'sentido' then p_cambios ->> 'sentido' else sentido end,
    nota           = case when p_cambios ? 'nota' then nullif(btrim(p_cambios ->> 'nota'), '') else nota end,
    actualizado_por = auth.jwt() ->> 'email',
    actualizado_en  = now()
   where codigo = p_codigo;
  if not found then raise exception 'No existe el indicador %', p_codigo; end if;
  return jsonb_build_object('ok', true);
end $$;

-- El análisis y las acciones del mes (lo único que GH escribe; los números salen solos)
create or replace function public.gh_ind_analisis_guardar(p_codigo text, p_tipo text, p_mes date, p_analisis text, p_acciones text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_mes date := date_trunc('month', p_mes)::date;
begin
  if not es_talento_humano() then raise exception 'Solo administración y Gestión Humana.'; end if;
  if not exists (select 1 from gh_ind_fichas where codigo = p_codigo) then raise exception 'No existe el indicador %', p_codigo; end if;
  if p_tipo not in ('CONDUCTOR', 'ADMINISTRATIVO') then raise exception 'Tipo de personal no válido.'; end if;
  if v_mes is null or v_mes > current_date then raise exception 'El análisis es de un mes que ya empezó.'; end if;
  if coalesce(btrim(p_analisis), '') = '' and coalesce(btrim(p_acciones), '') = '' then
    delete from gh_ind_analisis where codigo = p_codigo and tipo_persona = p_tipo and mes = v_mes;
    return jsonb_build_object('ok', true, 'borrado', true);
  end if;
  insert into gh_ind_analisis (codigo, tipo_persona, mes, analisis, acciones, por, en)
  values (p_codigo, p_tipo, v_mes, nullif(btrim(p_analisis), ''), nullif(btrim(p_acciones), ''), auth.jwt() ->> 'email', now())
  on conflict (codigo, tipo_persona, mes) do update
    set analisis = excluded.analisis, acciones = excluded.acciones, por = excluded.por, en = excluded.en;
  return jsonb_build_object('ok', true);
end $$;

-- Nadie de afuera ejecuta nada de esto
revoke all on function public._gh_en_lista(text, text), public._gh_es_apl(text), public._gh_hv_estado(text, text, text, text),
  public.gh_ind_datos(int), public.gh_ind_quienes(int, int, text, text, text), public.gh_retiros_pendientes(date),
  public.gh_retiros_pendientes_n(), public.gh_retiro_motivo(bigint, text, text, text, date),
  public.gh_ind_ficha_guardar(text, jsonb), public.gh_ind_analisis_guardar(text, text, date, text, text),
  public.gh_vinc_retiro_valida(), public.gh_hv_antes(), public.gh_reint_antes() from public, anon;
grant execute on function public.gh_ind_datos(int), public.gh_ind_quienes(int, int, text, text, text),
  public.gh_retiros_pendientes(date), public.gh_retiros_pendientes_n(), public.gh_retiro_motivo(bigint, text, text, text, date),
  public.gh_ind_ficha_guardar(text, jsonb), public.gh_ind_analisis_guardar(text, text, date, text, text) to authenticated;
