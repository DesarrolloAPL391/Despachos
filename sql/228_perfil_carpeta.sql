-- 228: 🗂️ CARPETA DE DOCUMENTOS POR PERSONA (Gestión Humana).
--
-- Pedido (03/12/2026): "en los documentos que se suben a gestión humana deben de quedar por cada uno,
-- esto es super importante". Decisión del usuario: en la ficha salen TODOS los documentos de la persona,
-- agrupados por ingreso, con nombre, fecha, quién lo subió y la lista de lo que le falta.
--
--   * Los archivos NO se mueven: siguen en su bucket o en su tabla. perfil_carpeta(cédula) los reúne de
--     las 17 fuentes donde Gestión Humana guarda papeles de una persona (papelería, antecedentes, soportes
--     de aprobación, de vacaciones y de permisos, licencias, certificados laborales, documentos del
--     aspirante, foto, firma y cédula, entregas) y lista también los formatos que arma el ERP
--     (FO-GH-03, FO-GH-82, F-GH-07, acuerdos de vacaciones, documentos disciplinarios), que se imprimen.
--   * Agrupación por ingreso: lo que está atado a una vinculación (antecedentes, aprobación) va a esa;
--     la papelería se puede fijar a un ingreso (perfil_doc_ingreso); lo demás va al último ingreso que
--     empezó máximo 90 días después de que llegó el documento (la selección pasa antes del ingreso).
--     Lo anterior a todos los ingresos queda en «Sin ingreso». Foto, firma y cédula son «de la persona».
--   * Lista de chequeo: perfil_doc_requisitos (por tipo de persona). Cada requisito vale «por ingreso»
--     (contrato, exámenes…) o «una vez» (cédula, licencia…). Los valores iniciales los debe confirmar GH.
--   * Lo que vive dentro de la base (foto, firma, cédula, soportes de permisos) NO viaja en la lista:
--     se pide uno por uno con perfil_carpeta_archivo.
--   * Gestión Humana no podía abrir las fotos de las licencias (bucket docs-conductores: solo admin y
--     despachadores): se le abre SOLO la carpeta licencia/ para leer.
--   * Solo Talento humano (admin + Gestión Humana). anon, nada.
--
-- Deshacer:
--   drop function if exists public.perfil_carpeta(text), public.perfil_carpeta_archivo(text, text),
--     public.perfil_doc_ingreso(bigint, bigint), public.perfil_doc_requisitos_guardar(jsonb),
--     public._carpeta_quien(text), public._carpeta_ts(text);
--   drop policy if exists carpeta_lic_sel on storage.objects;
--   drop table if exists public.perfil_doc_requisitos;
--   alter table public.perfil_documentos drop column if exists vinculacion_id;

set lock_timeout = '8s';

-- ---- 1) La papelería se puede fijar a un ingreso (null = por fecha) ----
alter table public.perfil_documentos
  add column if not exists vinculacion_id bigint references public.perfil_vinculaciones(id) on delete set null;

-- ---- 2) Lista de chequeo por tipo de persona ----
create table if not exists public.perfil_doc_requisitos (
  tipo_persona    text not null check (tipo_persona in ('CONDUCTOR', 'ADMINISTRATIVO')),
  doc_tipo        text not null check (length(btrim(doc_tipo)) between 2 and 60),
  alcance         text not null default 'INGRESO' check (alcance in ('INGRESO', 'PERSONA')),
  orden           int  not null default 0,
  activo          boolean not null default true,
  actualizado_por text,
  actualizado_en  timestamptz not null default now(),
  primary key (tipo_persona, doc_tipo)
);
alter table public.perfil_doc_requisitos enable row level security;
drop policy if exists perfil_doc_req_sel on public.perfil_doc_requisitos;
create policy perfil_doc_req_sel on public.perfil_doc_requisitos
  for select to authenticated using ((select public.es_talento_humano()));
revoke all on public.perfil_doc_requisitos from public, anon, authenticated;
grant select on public.perfil_doc_requisitos to authenticated;

-- Valores iniciales (los nombres son los tipos de la papelería, PF_DOC_TIPOS en app.js). GH los ajusta.
insert into public.perfil_doc_requisitos (tipo_persona, doc_tipo, alcance, orden, actualizado_por) values
  ('CONDUCTOR', 'Cédula', 'PERSONA', 1, 'sql/228'),
  ('CONDUCTOR', 'Hoja de vida', 'INGRESO', 2, 'sql/228'),
  ('CONDUCTOR', 'Licencia de conducción', 'PERSONA', 3, 'sql/228'),
  ('CONDUCTOR', 'Antecedentes', 'INGRESO', 4, 'sql/228'),
  ('CONDUCTOR', 'Certificados laborales y referencias', 'INGRESO', 5, 'sql/228'),
  ('CONDUCTOR', 'Pruebas de selección', 'INGRESO', 6, 'sql/228'),
  ('CONDUCTOR', 'Exámenes médicos', 'INGRESO', 7, 'sql/228'),
  ('CONDUCTOR', 'Contrato y otrosíes', 'INGRESO', 8, 'sql/228'),
  ('CONDUCTOR', 'Afiliaciones (EPS, ARL, pensión, caja)', 'INGRESO', 9, 'sql/228'),
  ('CONDUCTOR', 'Autorización de datos', 'PERSONA', 10, 'sql/228'),
  ('CONDUCTOR', 'Certificación bancaria', 'PERSONA', 11, 'sql/228'),
  ('ADMINISTRATIVO', 'Cédula', 'PERSONA', 1, 'sql/228'),
  ('ADMINISTRATIVO', 'Hoja de vida', 'INGRESO', 2, 'sql/228'),
  ('ADMINISTRATIVO', 'Certificados de estudio', 'PERSONA', 3, 'sql/228'),
  ('ADMINISTRATIVO', 'Certificados laborales y referencias', 'INGRESO', 4, 'sql/228'),
  ('ADMINISTRATIVO', 'Antecedentes', 'INGRESO', 5, 'sql/228'),
  ('ADMINISTRATIVO', 'Exámenes médicos', 'INGRESO', 6, 'sql/228'),
  ('ADMINISTRATIVO', 'Contrato y otrosíes', 'INGRESO', 7, 'sql/228'),
  ('ADMINISTRATIVO', 'Afiliaciones (EPS, ARL, pensión, caja)', 'INGRESO', 8, 'sql/228'),
  ('ADMINISTRATIVO', 'Autorización de datos', 'PERSONA', 9, 'sql/228'),
  ('ADMINISTRATIVO', 'Certificación bancaria', 'PERSONA', 10, 'sql/228')
on conflict (tipo_persona, doc_tipo) do nothing;

-- ---- 3) Ayudas ----
-- Quién: el correo se cambia por el nombre del usuario; los orígenes de los links, por una frase.
create or replace function public._carpeta_quien(p text)
returns text language sql stable set search_path = public as $$
  select case
    when nullif(btrim(coalesce(p, '')), '') is null then null
    when p like '%@%' then coalesce((select nullif(btrim(nombre), '') from perfiles where lower(email) = lower(btrim(p)) limit 1),
                                    split_part(btrim(p), '@', 1))
    when upper(p) in ('EMPLEADO', 'LINK', 'ENLACE') then 'La persona, por su link'
    when upper(p) = 'ASPIRANTE' then 'La persona, al inscribirse'
    when upper(p) = 'FICHA' then 'Talento humano, desde la ficha'
    when lower(p) = 'admin' then 'Administración'
    else left(btrim(p), 80) end;
$$;
revoke all on function public._carpeta_quien(text) from public, anon, authenticated;

-- Una fecha guardada como texto dentro de un jsonb: si no se entiende, null (no tumba la carpeta).
create or replace function public._carpeta_ts(p text)
returns timestamptz language plpgsql stable set search_path = public as $$
begin
  return nullif(btrim(coalesce(p, '')), '')::timestamptz;
exception when others then return null;
end $$;
revoke all on function public._carpeta_ts(text) from public, anon, authenticated;

-- ---- 4) La carpeta ----
create or replace function public.perfil_carpeta(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ced  text := btrim(coalesce(p_cedula, ''));
  v_tipo text;
  v_hay  boolean;
  r      jsonb;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano ve la carpeta de documentos.'; end if;
  if v_ced = '' then raise exception 'Falta la cédula.'; end if;
  select p.tipo into v_tipo from perfilsociodemografico p where p.cedula = v_ced;
  v_hay := found;
  if not v_hay and not exists (select 1 from aspirantes a where a.cedula = v_ced) then
    raise exception 'La persona no está en el perfil sociodemográfico.';
  end if;

  with vin as (
    select v.id, v.fecha_ingreso, v.fecha_retiro, upper(coalesce(nullif(v.tipo, ''), v_tipo)) as tipo,
           v.cargo, v.area, v.tipo_ingreso,
           row_number() over (order by v.fecha_ingreso desc nulls last, v.id desc) as n
      from perfil_vinculaciones v where v.cedula = v_ced
  ),
  -- fuente, ref, doc_tipo, nombre, detalle, llego, fecha_doc, por, bucket, path, inline, mime, tamano,
  -- vinc (atado a un ingreso), persona (de la persona), quitado_en, quitado_motivo, cuenta (para la
  -- lista de chequeo), formato (se imprime desde el ERP), prio (si el mismo archivo sale dos veces)
  it as (
    -- 1) Papelería de la ficha (sql/215)
    select 'PAPELERIA'::text as fuente, d.id::text as ref, d.tipo as doc_tipo, d.nombre, null::text as detalle,
           d.subido_en as llego, d.fecha_doc, coalesce(nullif(d.subido_nombre, ''), public._carpeta_quien(d.subido_por)) as por,
           'perfil-docs'::text as bucket, d.path, null::text as inline, d.mime, d.tamano,
           d.vinculacion_id as vinc, false as persona, d.quitado_en, d.quitado_motivo,
           (d.quitado_en is null) as cuenta, null::text as formato, 1 as prio
      from perfil_documentos d where d.cedula = v_ced
    union all
    -- 2-3) Antecedentes y soportes de la aprobación del ingreso (sql/166-167), dentro de la vinculación
    select 'SELECCION', v.id || ':' || e.k,
           case when e.k like 'apr\_%' then 'Aprobación de ingreso' else 'Antecedentes' end,
           e.titulo, nullif(v.seleccion -> e.k ->> 'nombre', ''),
           coalesce(public._carpeta_ts(v.seleccion -> e.k ->> 'en'),
                    public._carpeta_ts(v.seleccion ->> (replace(e.k, '_doc', '') || '_en'))),
           null::date,
           public._carpeta_quien(coalesce(v.seleccion -> e.k ->> 'por', v.seleccion ->> (replace(e.k, '_doc', '') || '_por'))),
           'antecedentes', v.seleccion -> e.k ->> 'path', null, null, null::bigint,
           v.id, false, null::timestamptz, null::text, true, null, 2
      from perfil_vinculaciones v
     cross join (values ('procuraduria_doc', 'Antecedentes de la Procuraduría'),
                        ('contraloria_doc', 'Antecedentes de la Contraloría'),
                        ('policia_doc', 'Antecedentes de la Policía'),
                        ('simit_doc', 'Consulta del SIMIT'),
                        ('apr_afi_doc', 'Soporte: aprobación del afiliado'),
                        ('apr_jun_doc', 'Soporte: aprobación de la Junta')) as e(k, titulo)
     where v.cedula = v_ced and jsonb_typeof(v.seleccion -> e.k) = 'object'
       and coalesce(v.seleccion -> e.k ->> 'path', '') <> ''
    union all
    -- 4) Vacaciones: soporte de la aprobación del área (sql/169)
    select 'VAC_SOPORTE', v.id::text, 'Vacaciones',
           'Soporte: aprobación del área (vacaciones radicado ' || v.radicado || ')',
           nullif(v.area_doc ->> 'nombre', ''), coalesce(v.area_en, v.creado_en), v.area_fecha,
           public._carpeta_quien(v.area_por), 'vacaciones', v.area_doc ->> 'path', null, null, null,
           null, false, null, null, true, null, 2
      from vacaciones v
     where v.cedula = v_ced and jsonb_typeof(v.area_doc) = 'object' and coalesce(v.area_doc ->> 'path', '') <> ''
    union all
    -- 5) Acuerdo de vacaciones: soporte de la aprobación del afiliado (sql/227)
    select 'ACUERDO_SOPORTE', a.id::text, 'Vacaciones',
           'Soporte: aprobación del afiliado (acuerdo de vacaciones ' || a.temporada || ')',
           nullif(a.afil_doc ->> 'nombre', ''), coalesce(a.afil_en, a.creado_en), a.afil_fecha,
           public._carpeta_quien(a.afil_por), 'vacaciones', a.afil_doc ->> 'path', null, null, null,
           null, false, null, null, true, null, 2
      from vac_acuerdos a
     where a.cedula = v_ced and jsonb_typeof(a.afil_doc) = 'object' and coalesce(a.afil_doc ->> 'path', '') <> ''
    union all
    -- 7) Soportes de permisos (sql/97, 165): viven dentro de la base
    select 'PERMISO_SOPORTE', s.id::text, 'Permisos y licencias',
           coalesce(nullif(btrim(s.requisito), ''), 'Soporte') || ' (permiso radicado ' || p.radicado || ')',
           concat_ws(' · ', nullif(btrim(p.tipo), ''), 'permiso ' || lower(p.estado)),
           s.creado_en, null, public._carpeta_quien(s.subido_por), null, null, 'permiso:' || s.id,
           s.tipo_mime, s.bytes::bigint, null, false, null, null, true, null, 3
      from permiso_soportes s join permisos p on p.id = s.permiso_id
     where p.cedula = v_ced
    union all
    -- 8) Foto del empleado (sql/151)
    select 'FOTO', v_ced, 'Foto', 'Foto del empleado', null, f.guardado_en, f.tomada_en::date,
           public._carpeta_quien(f.origen), null, null, 'foto', 'image/jpeg', (octet_length(f.foto) * 3 / 4)::bigint,
           null, true, null, null, true, null, 3
      from perfil_fotos f where f.cedula = v_ced
    union all
    -- 9) Firma de la declaración de la hoja de vida (sql/150)
    select 'FIRMA', v_ced, 'Firma', 'Firma de la declaración (hoja de vida)', null, f.guardado_en, f.firmado_en::date,
           public._carpeta_quien(f.origen), null, null, 'firma', 'image/png', (octet_length(f.firma) * 3 / 4)::bigint,
           null, true, null, null, true, null, 3
      from perfil_firmas f where f.cedula = v_ced
    union all
    -- 10) Fotos de la cédula (sql/152): dentro de la base o en el bucket del aspirante
    select 'CEDULA', v_ced || ':' || c.lado, 'Cédula', 'Cédula: ' || c.lado, null, c.guardado_en, c.tomada_en::date,
           public._carpeta_quien(c.origen),
           case when c.dato is null then 'aspirantes' end, case when c.dato is null then c.ruta end,
           case when c.dato is not null then 'cedula_' || c.lado end, 'image/jpeg',
           case when c.dato is not null then (octet_length(c.dato) * 3 / 4)::bigint end,
           null, true, null, null, true, null, 1
      from (select pc.guardado_en, pc.tomada_en, pc.origen, x.lado, x.dato, x.ruta
              from perfil_cedulas pc
             cross join lateral (values ('frente', pc.frente, pc.frente_ruta), ('reverso', pc.reverso, pc.reverso_ruta)) as x(lado, dato, ruta)
             where pc.cedula = v_ced and coalesce(x.dato, x.ruta) is not null) c
    union all
    -- 12) Documentos del aspirante (sql/77): los que subió por el link y los que agregó GH
    select 'ASPIRANTE', a.id || ':' || t.key || ':' || x.ord,
           case t.key when 'cedula' then 'Cédula' when 'licencia' then 'Licencia de conducción'
                      when 'hoja_vida' then 'Hoja de vida' when 'certificados' then 'Certificados laborales y referencias'
                      when 'antecedentes' then 'Antecedentes' when 'psicotecnicas' then 'Pruebas de selección'
                      when 'prueba_manejo' then 'Pruebas de selección' when 'examen_medico' then 'Exámenes médicos'
                      when 'visita_domiciliaria' then 'Visita domiciliaria' when 'contrato' then 'Contrato y otrosíes'
                      else 'Otro' end,
           case t.key when 'cedula' then 'Cédula' when 'licencia' then 'Licencia de conducción'
                      when 'hoja_vida' then 'Hoja de vida' when 'certificados' then 'Certificados'
                      when 'antecedentes' then 'Antecedentes' when 'psicotecnicas' then 'Pruebas psicotécnicas'
                      when 'prueba_manejo' then 'Prueba de manejo' when 'examen_medico' then 'Examen médico'
                      when 'visita_domiciliaria' then 'Visita domiciliaria' when 'contrato' then 'Contrato'
                      else 'Otro documento' end
             || ' (aspirante)' || case when jsonb_array_length(t.value) > 1 then ' ' || x.ord else '' end,
           nullif('Archivo: ' || coalesce(x.v ->> 'nombre', ''), 'Archivo: '),
           coalesce(public._carpeta_ts(x.v ->> 'en'), a.creado_en), null,
           public._carpeta_quien(coalesce(nullif(x.v ->> 'por', ''), 'ASPIRANTE')),
           'aspirantes', x.v ->> 'path', null, null, null, null, false, null, null, true, null, 2
      from aspirantes a
     cross join lateral jsonb_each(case when jsonb_typeof(a.adjuntos) = 'object' then a.adjuntos else '{}'::jsonb end) as t(key, value)
     cross join lateral jsonb_array_elements(case when jsonb_typeof(t.value) = 'array' then t.value else '[]'::jsonb end)
           with ordinality as x(v, ord)
     where a.cedula = v_ced and coalesce(x.v ->> 'path', '') <> ''
    union all
    -- 14) Licencia de conducción que subió operaciones o un despachador (sql/76, 108)
    select 'LICENCIA', l.id || ':' || x.lado, 'Licencia de conducción', 'Licencia de conducción: ' || x.lado,
           concat_ws(' · ', case l.estado when 'APROBADO' then 'aprobada' when 'RECHAZADO' then 'rechazada'
                                          else 'pendiente de revisar' end,
                     case when l.nueva_fecha is not null then 'vence el ' || to_char(l.nueva_fecha, 'DD/MM/YYYY') end),
           l.subido_en, null, public._carpeta_quien(l.subido_por), 'docs-conductores', x.ruta, null, 'image/jpeg', null,
           null, false, null, null, (l.estado <> 'RECHAZADO'), null, 2
      from licencia_actualizaciones l
     cross join lateral (values ('frente', l.archivo_path), ('respaldo', l.archivo_respaldo_path)) as x(lado, ruta)
     where l.cedula = v_ced and coalesce(x.ruta, '') <> ''
    union all
    -- 15) Certificado laboral en PDF (solo los que se guardaron al mandarlos por WhatsApp)
    select 'CERTIFICADO', c.id::text, 'Certificado laboral',
           'Certificado laboral' || coalesce(' ' || nullif(c.consecutivo, ''), ''),
           concat_ws(' · ', case when c.con_salario then 'con salario' else 'sin salario' end,
                     nullif('dirigido a ' || coalesce(nullif(btrim(c.dirigido_a), ''), ''), 'dirigido a ')),
           c.expedido_en, null, public._carpeta_quien(c.expedido_por), 'certificados', c.archivo, null,
           'application/pdf', null, null, false, null, null, true, null, 2
      from certificados_expedidos c where c.cedula = v_ced and coalesce(c.archivo, '') <> ''
    union all
    -- 17) Entregas de actividades (dotación, bonos…) con foto (sql/107)
    select 'ENTREGA', e.id::text, 'Entregas y dotación', 'Entrega: ' || ac.nombre, nullif(btrim(e.observacion), ''),
           e.entregado_en, ac.fecha, public._carpeta_quien(e.registrado_por), 'actividades', e.foto_path, null,
           'image/jpeg', null, null, false, null, null, true, null, 2
      from actividad_entregas e join actividades ac on ac.id = e.actividad_id
     where e.cedula = v_ced and e.anulado_en is null and coalesce(e.foto_path, '') <> ''
    union all
    -- Formatos que arma el ERP (no son archivos: se imprimen con los datos guardados)
    select 'FORMATO', 'hv', 'Formato del ERP', 'Hoja de vida FO-GH-03', 'Se arma con los datos de la ficha',
           null, null, null, null, null, null, null, null, null, true, null, null, false, 'hv', 9
     where v_hay
    union all
    select 'FORMATO', 'vac:' || v.id, 'Formato del ERP',
           'Solicitud de vacaciones FO-GH-82 (radicado ' || v.radicado || ')',
           concat_ws(' · ', 'período ' || v.periodo, lower(v.estado)), v.creado_en, v.fecha_solicitud,
           public._carpeta_quien(coalesce(v.registrada_por, 'EMPLEADO')), null, null, null, null, null,
           null, false, null, null, false, 'vac', 9
      from vacaciones v where v.cedula = v_ced
    union all
    select 'FORMATO', 'perm:' || p.id, 'Formato del ERP',
           'Permiso F-GH-07 (radicado ' || p.radicado || ')', concat_ws(' · ', nullif(btrim(p.tipo), ''), lower(p.estado)),
           p.creado_en, p.fecha_solicitud, null, null, null, null, null, null, null, false, null, null, false, 'perm', 9
      from permisos p where p.cedula = v_ced
    union all
    select 'FORMATO', 'acu:' || a.id, 'Formato del ERP',
           'Acuerdo de vacaciones fraccionadas (' || a.temporada || ')',
           case a.estado when 'ACEPTADO' then 'firmado por la persona' else 'no aceptado' end,
           coalesce(a.respuesta_en, a.creado_en), null, public._carpeta_quien(a.creado_por),
           null, null, null, null, null, null, false, null, null, false, 'acu', 9
      from vac_acuerdos a where a.cedula = v_ced and a.estado in ('ACEPTADO', 'NO_ACEPTADO')
    union all
    select 'FORMATO', 'disc:' || dd.id, 'Formato del ERP',
           initcap(replace(lower(dd.tipo), '_', ' ')) || ' ' || dd.consecutivo, 'Se imprime desde 📂 Disciplinarios',
           dd.generado_en, null, public._carpeta_quien(dd.generado_por), null, null, null, null, null,
           null, false, null, null, false, 'disc', 9
      from disciplinarios_docs dd join disciplinarios di on di.id = dd.proceso_id
     where di.cedula = v_ced
  ),
  -- El mismo archivo puede salir por dos caminos (la cédula del aspirante): se deja uno.
  uno as (
    select distinct on (coalesce(it.bucket || ':' || it.path, it.fuente || ':' || it.ref)) it.*
      from it
     order by coalesce(it.bucket || ':' || it.path, it.fuente || ':' || it.ref), it.prio, it.llego desc nulls last
  ),
  gr as (
    select u.*,
           case when u.persona then 'PERSONA'
                when u.vinc is not null and exists (select 1 from vin where vin.id = u.vinc) then 'V' || u.vinc
                else coalesce((select 'V' || vin.id from vin
                                where vin.fecha_ingreso is not null
                                  and vin.fecha_ingreso - 90 <= coalesce((u.llego at time zone 'America/Bogota')::date, u.fecha_doc,
                                                                         (now() at time zone 'America/Bogota')::date)
                                order by vin.fecha_ingreso desc, vin.id desc limit 1), 'SIN') end as grupo
      from uno u
  ),
  chk as (
    select vin.id, vin.n, r.doc_tipo, r.alcance, r.orden,
           (select count(*) from gr
             where gr.doc_tipo = r.doc_tipo and gr.cuenta
               and (r.alcance = 'PERSONA' or gr.grupo = 'V' || vin.id)) as n_docs
      from vin join perfil_doc_requisitos r on r.tipo_persona = vin.tipo and r.activo
  )
  select jsonb_build_object(
    'cedula', v_ced,
    'tipo', v_tipo,
    'en_perfil', v_hay,
    'ingresos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', vin.id, 'fecha_ingreso', vin.fecha_ingreso, 'fecha_retiro', vin.fecha_retiro, 'tipo', vin.tipo,
        'cargo', vin.cargo, 'area', vin.area, 'tipo_ingreso', vin.tipo_ingreso, 'actual', vin.n = 1) order by vin.n) from vin), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'k', gr.fuente || ':' || gr.ref, 'fuente', gr.fuente, 'ref', gr.ref, 'doc_tipo', gr.doc_tipo,
        'nombre', gr.nombre, 'detalle', gr.detalle, 'llego', gr.llego, 'fecha_doc', gr.fecha_doc, 'por', gr.por,
        'bucket', gr.bucket, 'path', gr.path, 'inline', gr.inline, 'mime', gr.mime, 'tamano', gr.tamano,
        'grupo', gr.grupo, 'fijo', gr.vinc is not null, 'quitado_en', gr.quitado_en, 'quitado_motivo', gr.quitado_motivo,
        'cuenta', gr.cuenta, 'formato', gr.formato)
        order by gr.formato nulls first, gr.llego desc nulls last, gr.nombre) from gr), '[]'::jsonb),
    'checklist', coalesce((select jsonb_agg(jsonb_build_object(
        'grupo', 'V' || chk.id, 'doc_tipo', chk.doc_tipo, 'alcance', chk.alcance, 'n', chk.n_docs)
        order by chk.n, chk.orden, chk.doc_tipo) from chk), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- ---- 5) Lo que vive dentro de la base: se pide uno por uno ----
create or replace function public.perfil_carpeta_archivo(p_cedula text, p_ref text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_ced text := btrim(coalesce(p_cedula, '')); v_dato text; v_mime text; v_nombre text; v_id bigint;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano abre la carpeta de documentos.'; end if;
  if p_ref = 'foto' then
    select foto, 'image/jpeg', 'Foto del empleado' into v_dato, v_mime, v_nombre from perfil_fotos where cedula = v_ced;
  elsif p_ref = 'firma' then
    select firma, 'image/png', 'Firma de la declaración' into v_dato, v_mime, v_nombre from perfil_firmas where cedula = v_ced;
  elsif p_ref = 'cedula_frente' then
    select frente, 'image/jpeg', 'Cédula: frente' into v_dato, v_mime, v_nombre from perfil_cedulas where cedula = v_ced;
  elsif p_ref = 'cedula_reverso' then
    select reverso, 'image/jpeg', 'Cédula: reverso' into v_dato, v_mime, v_nombre from perfil_cedulas where cedula = v_ced;
  elsif coalesce(p_ref, '') ~ '^permiso:[0-9]{1,18}$' then
    v_id := substr(p_ref, 9)::bigint;
    select s.archivo, s.tipo_mime, coalesce(nullif(btrim(s.requisito), ''), 'Soporte del permiso')
      into v_dato, v_mime, v_nombre
      from permiso_soportes s join permisos p on p.id = s.permiso_id
     where s.id = v_id and p.cedula = v_ced;
  else
    raise exception 'Documento no válido.';
  end if;
  if v_dato is null then raise exception 'No se encontró el documento.'; end if;
  return jsonb_build_object('data', v_dato, 'mime',
    coalesce(nullif(v_mime, ''), substring(v_dato from '^data:([^;,]+)'), 'application/octet-stream'), 'nombre', v_nombre);
end $$;

-- ---- 6) Fijar un documento de la papelería a un ingreso (null = que lo ubique la fecha) ----
create or replace function public.perfil_doc_ingreso(p_id bigint, p_vinculacion bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_doc perfil_documentos;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano cambia la papelería.'; end if;
  select * into v_doc from perfil_documentos where id = p_id for update;
  if not found then raise exception 'El documento no existe.'; end if;
  if v_doc.quitado_en is not null then raise exception 'Ese documento ya se quitó.'; end if;
  if p_vinculacion is not null and not exists (
       select 1 from perfil_vinculaciones where id = p_vinculacion and cedula = v_doc.cedula) then
    raise exception 'Ese ingreso no es de esta persona.';
  end if;
  update perfil_documentos
     set vinculacion_id = p_vinculacion,
         editado_por = coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin'), editado_en = now()
   where id = p_id
  returning * into v_doc;
  return jsonb_build_object('ok', true, 'doc', to_jsonb(v_doc));
end $$;

-- ---- 7) Guardar la lista de chequeo (GH la ajusta) ----
-- p_items: [{tipo_persona, doc_tipo, alcance, activo, orden}]. Lo que no venga no se toca.
create or replace function public.perfil_doc_requisitos_guardar(p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; v_n int := 0; v_quien text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano cambia la lista de chequeo.'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'No llegó la lista.';
  end if;
  if jsonb_array_length(p_items) > 80 then raise exception 'La lista es muy larga.'; end if;
  for x in select value from jsonb_array_elements(p_items) loop
    if coalesce(x ->> 'tipo_persona', '') not in ('CONDUCTOR', 'ADMINISTRATIVO') then raise exception 'Tipo de persona no válido.'; end if;
    if length(btrim(coalesce(x ->> 'doc_tipo', ''))) not between 2 and 60 then raise exception 'Tipo de documento no válido.'; end if;
    if coalesce(x ->> 'alcance', 'INGRESO') not in ('INGRESO', 'PERSONA') then raise exception 'Alcance no válido.'; end if;
    if coalesce(x ->> 'activo', 'true') not in ('true', 'false') then raise exception 'Marca no válida.'; end if;
    insert into perfil_doc_requisitos (tipo_persona, doc_tipo, alcance, orden, activo, actualizado_por, actualizado_en)
    values (x ->> 'tipo_persona', btrim(x ->> 'doc_tipo'), coalesce(x ->> 'alcance', 'INGRESO'),
            least(greatest(coalesce(nullif(x ->> 'orden', '')::int, 0), 0), 999), coalesce((x ->> 'activo')::boolean, true),
            v_quien, now())
    on conflict (tipo_persona, doc_tipo) do update
      set alcance = excluded.alcance, orden = excluded.orden, activo = excluded.activo,
          actualizado_por = excluded.actualizado_por, actualizado_en = excluded.actualizado_en
      where (perfil_doc_requisitos.alcance, perfil_doc_requisitos.orden, perfil_doc_requisitos.activo)
            is distinct from (excluded.alcance, excluded.orden, excluded.activo);
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'n', v_n);
end $$;

revoke all on function public.perfil_carpeta(text) from public, anon;
revoke all on function public.perfil_carpeta_archivo(text, text) from public, anon;
revoke all on function public.perfil_doc_ingreso(bigint, bigint) from public, anon;
revoke all on function public.perfil_doc_requisitos_guardar(jsonb) from public, anon;
grant execute on function public.perfil_carpeta(text) to authenticated;
grant execute on function public.perfil_carpeta_archivo(text, text) to authenticated;
grant execute on function public.perfil_doc_ingreso(bigint, bigint) to authenticated;
grant execute on function public.perfil_doc_requisitos_guardar(jsonb) to authenticated;

-- ---- 8) Gestión Humana puede LEER las fotos de las licencias (solo la carpeta licencia/) ----
drop policy if exists carpeta_lic_sel on storage.objects;
create policy carpeta_lic_sel on storage.objects for select to authenticated
  using (bucket_id = 'docs-conductores' and name ~ '^[^/]+/licencia/' and (select public.es_talento_humano()));
