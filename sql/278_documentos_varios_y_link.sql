-- 278: 📎 DOCUMENTOS QUE SE SUBEN VARIAS VECES (cada uno con su fecha) y DOCUMENTOS POR EL LINK PERSONAL 🔗.
--
-- Pedido (23/12/2026): "hay unos documentos que debemos de pedir varias veces, por ejemplo, los certificados de
-- estudio, si es otros documentos que se puedan montar varios y con la fecha. Eso también va para el tema del link,
-- para que las personas que se vayan a entrar a la compañía puedan ingresar esos documentos desde el link."
-- Decisiones del usuario (23/12, AskUserQuestion): el link es el PERSONAL 🔗 (actualizar-datos.html?t=…, el que
-- Gestión Humana manda por WhatsApp); de una vez quedan «varios» los certificados de estudio, los certificados
-- laborales, las capacitaciones y los exámenes médicos.
--
--   * perfil_doc_requisitos (la ⚙️ lista de chequeo) tiene dos marcas nuevas:
--       varios  — de ese tipo se suben varios, cada uno con SU fecha (para ese tipo la fecha es obligatoria).
--       en_link — lo sube la persona desde su link personal (lo demás lo sigue subiendo Gestión Humana:
--                 contrato, exámenes, afiliaciones…). Puede estar en el link aunque no sea obligatorio (sale «opcional»).
--     perfil_doc_requisitos_guardar guarda las dos; si no vienen (la pantalla vieja), quedan como estaban.
--   * perfil_doc_registrar / perfil_doc_editar (la ficha): en un tipo «varios» de esa persona la fecha es obligatoria.
--   * perfil_carpeta: el cuerpo pasa a _perfil_carpeta (sin control de quién) para que el link también cuente lo que
--     ya hay; perfil_carpeta sigue igual por fuera (mismo control, misma respuesta) y la lista de chequeo trae
--     varios y en_link.
--   * Link personal:
--       - perfil_hv_enlace_abrir, con la clave buena, devuelve también `docs`: lo que la persona sube por el link
--         (tipo, si son varios, si lo pide la empresa, cuántos tenemos y los que subió con este link). Solo tipos y
--         cuentas: nunca los archivos ni sus nombres, salvo los que subió con este mismo link.
--       - Los archivos van al bucket privado perfil-docs en e/<token>/<uuid>.<ext>. anon solo puede SUBIR ahí (no
--         leer, cambiar ni borrar) si el link está vigente, ya se abrió con la clave buena, no se ha enviado, no está
--         bloqueado y lleva menos de 40 archivos (_perfil_enlace_subida_ok).
--       - perfil_hv_enlace_doc registra el archivo en la papelería de la persona (la misma tabla de la ficha) con el
--         nombre que arma el sistema («Certificados de estudio - Bachiller (15/12/2010)») y «subió: la persona, por
--         su link personal». Entra a su carpeta de una vez; Gestión Humana lo ve, lo renombra o lo quita como siempre.
--       - perfil_hv_enlace_doc_quitar: la persona quita uno que subió con ESTE link (no se borra: queda el rastro).
--       - Con la clave mala no hay excepción: el intento queda contado (como perfil_hv_enlace_enviar).
--
-- Deshacer:
--   drop policy if exists perfil_docs_enlace_ins on storage.objects;
--   drop function if exists public.perfil_hv_enlace_doc(uuid, text, text, text, date, text, text),
--     public.perfil_hv_enlace_doc_quitar(uuid, text, bigint), public._hv_enlace_docs(text, text, uuid),
--     public._perfil_enlace_subida_ok(text), public._perfil_doc_varios(text, text);
--   perfil_carpeta, perfil_doc_registrar, perfil_doc_editar, perfil_doc_requisitos_guardar y perfil_hv_enlace_abrir:
--     volver a sus definiciones de antes (las vivas del 23/12 están en el scratchpad docvar/vivo);
--   drop function if exists public._perfil_carpeta(text);
--   alter table public.perfil_doc_requisitos drop column if exists varios, drop column if exists en_link;

set lock_timeout = '5s';

-- ---- 1) Las dos marcas de la lista de chequeo ----
alter table public.perfil_doc_requisitos add column if not exists varios  boolean not null default false;
alter table public.perfil_doc_requisitos add column if not exists en_link boolean not null default false;

-- Valores iniciales (23/12): los cuatro «varios» que escogió el usuario y lo que la persona trae por el link.
-- Si a un tipo de persona le falta la fila (los certificados de estudio no estaban para conductores; capacitaciones no
-- estaba para nadie), se crea SIN volverse obligatoria (activo = false), con el «vale» y el orden que ya tenga el otro tipo.
insert into public.perfil_doc_requisitos (tipo_persona, doc_tipo, alcance, orden, activo, actualizado_por)
select v.tp, d.doc,
       coalesce((select r.alcance from public.perfil_doc_requisitos r where r.doc_tipo = d.doc order by r.activo desc limit 1), d.alc),
       coalesce((select r.orden from public.perfil_doc_requisitos r where r.doc_tipo = d.doc order by r.activo desc limit 1), d.ord),
       false, 'sql/278'
  from (values ('CONDUCTOR'), ('ADMINISTRATIVO')) as v(tp)
 cross join (values ('Hoja de vida', 'INGRESO', 2), ('Certificados de estudio', 'PERSONA', 3),
                    ('Certificados laborales y referencias', 'INGRESO', 5), ('Exámenes médicos', 'INGRESO', 7),
                    ('Certificación bancaria', 'PERSONA', 11), ('Capacitaciones y cursos', 'PERSONA', 14)) as d(doc, alc, ord)
on conflict (tipo_persona, doc_tipo) do nothing;
update public.perfil_doc_requisitos set varios = true, actualizado_por = 'sql/278', actualizado_en = now()
 where doc_tipo in ('Certificados de estudio', 'Certificados laborales y referencias', 'Capacitaciones y cursos', 'Exámenes médicos')
   and not varios;
-- En el link: lo que la persona trae (no lo que hace la empresa: contrato, exámenes, afiliaciones, pruebas, antecedentes).
-- La cédula, la foto y la firma ya tienen su propio paso en el link.
update public.perfil_doc_requisitos set en_link = true, actualizado_por = 'sql/278', actualizado_en = now()
 where doc_tipo in ('Hoja de vida', 'Licencia de conducción', 'Certificados de estudio', 'Certificados laborales y referencias',
                    'Certificación bancaria', 'Capacitaciones y cursos')
   and not en_link;

-- ---- 2) ¿De este tipo se suben varios para esta persona? (según su tipo: conductor o administrativo) ----
create or replace function public._perfil_doc_varios(p_cedula text, p_tipo text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from perfil_doc_requisitos r
                  where r.doc_tipo = btrim(coalesce(p_tipo, '')) and r.varios
                    and r.tipo_persona = coalesce((select upper(nullif(p.tipo, '')) from perfilsociodemografico p
                                                    where p.cedula = btrim(coalesce(p_cedula, ''))), r.tipo_persona));
$$;

-- ---- 3) La carpeta: el cuerpo va a _perfil_carpeta (sin control de quién) y la lista de chequeo trae varios/en_link ----
CREATE OR REPLACE FUNCTION public._perfil_carpeta(p_cedula text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ced  text := btrim(coalesce(p_cedula, ''));
  v_tipo text;
  v_hay  boolean;
  r      jsonb;
begin
  -- Sin control de quién: lo llaman perfil_carpeta (Talento humano y Nómina) y el link personal (sql/278).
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
    select vin.id, vin.n, r.doc_tipo, r.alcance, r.orden, r.varios, r.en_link,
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
        'grupo', 'V' || chk.id, 'doc_tipo', chk.doc_tipo, 'alcance', chk.alcance, 'n', chk.n_docs,
        'varios', chk.varios, 'en_link', chk.en_link)
        order by chk.n, chk.orden, chk.doc_tipo) from chk), '[]'::jsonb)
  ) into r;
  return r;
end $function$;

create or replace function public.perfil_carpeta(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_th_lee() then raise exception 'Solo Talento humano y Nómina ven la carpeta de documentos.'; end if;
  return public._perfil_carpeta(p_cedula);
end $$;

-- ---- 4) Fecha obligatoria en los tipos «varios» (la ficha) ----
CREATE OR REPLACE FUNCTION public.perfil_doc_registrar(p_cedula text, p_tipo text, p_nombre text, p_fecha date, p_path text, p_archivo text DEFAULT NULL::text, p_mime text DEFAULT NULL::text, p_tamano bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_nombre text; v_meta jsonb; v_doc perfil_documentos;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano sube la papelería.'; end if;
  if not exists (select 1 from perfilsociodemografico where cedula = p_cedula) then
    raise exception 'La persona no está en el perfil sociodemográfico.';
  end if;
  if length(btrim(coalesce(p_tipo, ''))) not between 2 and 60 then raise exception 'Elige el tipo de documento.'; end if;
  v_nombre := public._perfil_doc_nombre(p_nombre);
  if not public._perfil_doc_fecha_ok(p_fecha) then raise exception 'La fecha del documento no es válida.'; end if;
  if p_fecha is null and public._perfil_doc_varios(p_cedula, p_tipo) then
    raise exception 'Pon la fecha del documento: de «%» se suben varios y cada uno va con su fecha.', btrim(p_tipo);
  end if;
  if coalesce(p_path, '') !~ '^d/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|png|webp|docx|xlsx)$' then
    raise exception 'Ruta del documento no válida.';
  end if;
  select metadata into v_meta from storage.objects where bucket_id = 'perfil-docs' and name = p_path;
  if not found then raise exception 'El documento no se subió. Intenta de nuevo.'; end if;
  if exists (select 1 from perfil_documentos where path = p_path) then raise exception 'Ese archivo ya está registrado.'; end if;
  if exists (select 1 from perfil_documentos where cedula = p_cedula and quitado_en is null
             and lower(btrim(nombre)) = lower(v_nombre)) then
    raise exception 'Esta persona ya tiene un documento llamado «%»: ponle un nombre que los distinga (por ejemplo con la fecha o el año).', v_nombre;
  end if;
  insert into perfil_documentos (cedula, tipo, nombre, fecha_doc, path, archivo, mime, tamano, subido_por, subido_nombre)
  values (p_cedula, btrim(p_tipo), v_nombre, p_fecha, p_path, left(nullif(btrim(coalesce(p_archivo, '')), ''), 200),
          coalesce(v_meta ->> 'mimetype', p_mime),
          coalesce(nullif(v_meta ->> 'size', '')::bigint, p_tamano),
          coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin'),
          (select nombre from perfiles where id = auth.uid()))
  returning * into v_doc;
  return jsonb_build_object('ok', true, 'doc', to_jsonb(v_doc));
end $function$;

CREATE OR REPLACE FUNCTION public.perfil_doc_editar(p_id bigint, p_tipo text, p_nombre text, p_fecha date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_nombre text; v_doc perfil_documentos;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano cambia la papelería.'; end if;
  select * into v_doc from perfil_documentos where id = p_id for update;
  if not found then raise exception 'El documento no existe.'; end if;
  if v_doc.quitado_en is not null then raise exception 'Ese documento ya se quitó.'; end if;
  if length(btrim(coalesce(p_tipo, ''))) not between 2 and 60 then raise exception 'Elige el tipo de documento.'; end if;
  v_nombre := public._perfil_doc_nombre(p_nombre);
  if not public._perfil_doc_fecha_ok(p_fecha) then raise exception 'La fecha del documento no es válida.'; end if;
  if p_fecha is null and public._perfil_doc_varios(v_doc.cedula, p_tipo) then
    raise exception 'Pon la fecha del documento: de «%» se suben varios y cada uno va con su fecha.', btrim(p_tipo);
  end if;
  if exists (select 1 from perfil_documentos where cedula = v_doc.cedula and id <> p_id and quitado_en is null
             and lower(btrim(nombre)) = lower(v_nombre)) then
    raise exception 'Esta persona ya tiene un documento llamado «%»: ponle un nombre que los distinga (por ejemplo con la fecha o el año).', v_nombre;
  end if;
  update perfil_documentos
     set tipo = btrim(p_tipo), nombre = v_nombre, fecha_doc = p_fecha,
         editado_por = coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin'), editado_en = now()
   where id = p_id
  returning * into v_doc;
  return jsonb_build_object('ok', true, 'doc', to_jsonb(v_doc));
end $function$;

-- ---- 5) La lista de chequeo guarda las dos marcas ----
CREATE OR REPLACE FUNCTION public.perfil_doc_requisitos_guardar(p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x jsonb; v_n int := 0; v_ant perfil_doc_requisitos; v_varios boolean; v_link boolean; v_quien text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
begin
  -- sql/258: Gestión Humana y Comunicaciones también la cambia (antes solo la consultaba, sql/244)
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
    if coalesce(x ->> 'varios', 'false') not in ('true', 'false') or coalesce(x ->> 'en_link', 'false') not in ('true', 'false') then
      raise exception 'Marca no válida.';
    end if;
    -- sql/278: varios (cada uno con su fecha) y en_link (lo sube la persona por su link). Si no vienen, quedan como estaban.
    select * into v_ant from perfil_doc_requisitos where tipo_persona = x ->> 'tipo_persona' and doc_tipo = btrim(x ->> 'doc_tipo');
    v_varios := case when x ? 'varios' then (x ->> 'varios')::boolean else coalesce(v_ant.varios, false) end;
    v_link := case when x ? 'en_link' then (x ->> 'en_link')::boolean else coalesce(v_ant.en_link, false) end;
    insert into perfil_doc_requisitos (tipo_persona, doc_tipo, alcance, orden, activo, varios, en_link, actualizado_por, actualizado_en)
    values (x ->> 'tipo_persona', btrim(x ->> 'doc_tipo'), coalesce(x ->> 'alcance', 'INGRESO'),
            least(greatest(coalesce(nullif(x ->> 'orden', '')::int, 0), 0), 999), coalesce((x ->> 'activo')::boolean, true),
            v_varios, v_link, v_quien, now())
    on conflict (tipo_persona, doc_tipo) do update
      set alcance = excluded.alcance, orden = excluded.orden, activo = excluded.activo,
          varios = excluded.varios, en_link = excluded.en_link,
          actualizado_por = excluded.actualizado_por, actualizado_en = excluded.actualizado_en
      where (perfil_doc_requisitos.alcance, perfil_doc_requisitos.orden, perfil_doc_requisitos.activo,
             perfil_doc_requisitos.varios, perfil_doc_requisitos.en_link)
            is distinct from (excluded.alcance, excluded.orden, excluded.activo, excluded.varios, excluded.en_link);
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'n', v_n);
end $function$;

-- ---- 6) Link personal: ¿puede subir archivos este link? (lo usa la política del bucket, con el rol anon) ----
-- Vigente, ya abierto con la clave buena (abierto_en lo pone _hv_enlace_validar), sin enviar, sin bloquear y con
-- menos de 40 archivos.
create or replace function public._perfil_enlace_subida_ok(p_token text)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  if not exists (select 1 from perfil_hv_enlaces e
                  where e.token = p_token::uuid and e.vence_en > now() and e.usado_en is null
                    and e.intentos < 5 and e.abierto_en is not null) then
    return false;
  end if;
  return (select count(*) from storage.objects
           where bucket_id = 'perfil-docs' and name like 'e/' || p_token || '/%') < 40;
end $$;

-- anon solo SUBE (no lee, no cambia, no borra), solo en e/<token>/<uuid>.<ext> y solo fotos o PDF.
drop policy if exists perfil_docs_enlace_ins on storage.objects;
create policy perfil_docs_enlace_ins on storage.objects for insert to anon
  with check (bucket_id = 'perfil-docs'
    and name ~ '^e/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|png|webp)$'
    and public._perfil_enlace_subida_ok(split_part(name, '/', 2)));

-- ---- 7) Lo que la persona sube por el link: qué se le pide, cuántos tenemos y lo que subió con ESTE link ----
-- Cuenta igual que la lista de chequeo de la carpeta («una vez»: todo; «cada ingreso»: lo del ingreso actual).
create or replace function public._hv_enlace_docs(p_cedula text, p_tipo text, p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ca jsonb;
  v_g  text;
  r    jsonb;
begin
  begin
    v_ca := public._perfil_carpeta(p_cedula);
  exception when others then
    v_ca := '{}'::jsonb;    -- si la carpeta falla, el link sigue (sin las cuentas)
  end;
  select 'V' || (x ->> 'id') into v_g
    from jsonb_array_elements(coalesce(v_ca -> 'ingresos', '[]'::jsonb)) x
   where (x ->> 'actual')::boolean limit 1;
  with req as (
    select distinct on (rq.doc_tipo) rq.doc_tipo, rq.varios, rq.activo, rq.alcance, rq.orden
      from perfil_doc_requisitos rq
     where rq.en_link and rq.tipo_persona = coalesce(upper(nullif(p_tipo, '')), rq.tipo_persona)
     order by rq.doc_tipo, rq.activo desc, rq.orden
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'doc_tipo', req.doc_tipo, 'varios', req.varios, 'pide', req.activo,
      'n', (select count(*) from jsonb_array_elements(coalesce(v_ca -> 'items', '[]'::jsonb)) it
             where it ->> 'doc_tipo' = req.doc_tipo and coalesce((it ->> 'cuenta')::boolean, false)
               and it ->> 'quitado_en' is null
               and (req.alcance = 'PERSONA' or v_g is null or it ->> 'grupo' = v_g)),
      'subidos', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'nombre', d.nombre, 'fecha_doc', d.fecha_doc)
                                            order by d.subido_en)
                             from perfil_documentos d
                            where d.cedula = p_cedula and d.tipo = req.doc_tipo and d.quitado_en is null
                              and d.path like 'e/' || p_token::text || '/%'), '[]'::jsonb))
      order by req.activo desc, req.orden, req.doc_tipo), '[]'::jsonb)
    into r from req;
  return r;
end $$;

-- ---- 7b) Registrar un archivo subido por el link (después de subirlo al bucket) ----
create or replace function public.perfil_hv_enlace_doc(p_token uuid, p_clave text, p_tipo text, p_detalle text,
  p_fecha date, p_path text, p_archivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p        public.perfilsociodemografico;
  v_req    public.perfil_doc_requisitos;
  v_meta   jsonb;
  v_det    text := left(btrim(regexp_replace(coalesce(p_detalle, ''), '[\s<>"]+', ' ', 'g')), 40);
  v_hoy    date := (now() at time zone 'America/Bogota')::date;
  v_base   text;
  v_nombre text;
  v_k      int := 1;
  v_doc    public.perfil_documentos;
begin
  p := public._hv_enlace_validar(p_token, p_clave);
  -- Sin excepción: así el intento fallido queda contado (una excepción lo desharía)
  if p.id is null then return jsonb_build_object('ok', false, 'motivo', 'Ese dato no coincide. Vuelve a abrir el enlace.'); end if;
  select rq.* into v_req from perfil_doc_requisitos rq
   where rq.doc_tipo = btrim(coalesce(p_tipo, '')) and rq.en_link
     and rq.tipo_persona = coalesce(upper(nullif(p.tipo, '')), rq.tipo_persona)
   order by rq.activo desc limit 1;
  if v_req.doc_tipo is null then raise exception 'Ese documento no se sube por este enlace.'; end if;
  if v_req.varios then
    if p_fecha is null then raise exception 'Pon la fecha del documento (la que dice el papel).'; end if;
    if p_fecha < date '1950-01-01' or p_fecha > v_hoy then
      raise exception 'Revisa la fecha del documento: no puede ser después de hoy.';
    end if;
  elsif not public._perfil_doc_fecha_ok(p_fecha) then
    raise exception 'La fecha del documento no es válida.';
  end if;
  if coalesce(p_path, '') !~ ('^e/' || p_token::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|png|webp)$') then
    raise exception 'Ruta del documento no válida.';
  end if;
  select metadata into v_meta from storage.objects where bucket_id = 'perfil-docs' and name = p_path;
  if not found then raise exception 'El documento no se subió. Intenta de nuevo.'; end if;
  if exists (select 1 from perfil_documentos where path = p_path) then raise exception 'Ese archivo ya está registrado.'; end if;
  if (select count(*) from perfil_documentos where path like 'e/' || p_token::text || '/%') >= 40 then
    raise exception 'Ya subiste muchos documentos con este enlace. Lleva los demás a Gestión Humana.';
  end if;
  -- El nombre lo arma el sistema (la persona no tiene que inventarlo): tipo, qué es y la fecha.
  v_base := v_req.doc_tipo
         || case when v_det ~ '[A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]' then ' - ' || v_det else '' end
         || case when p_fecha is not null then ' (' || to_char(p_fecha, 'DD/MM/YYYY') || ')'
                 else ' (por su link, ' || to_char(v_hoy, 'DD/MM/YYYY') || ')' end;
  v_nombre := v_base;
  while exists (select 1 from perfil_documentos where cedula = p.cedula and quitado_en is null
                 and lower(btrim(nombre)) = lower(v_nombre)) loop
    v_k := v_k + 1;
    v_nombre := v_base || ' ' || v_k;
  end loop;
  v_nombre := public._perfil_doc_nombre(v_nombre);
  insert into perfil_documentos (cedula, tipo, nombre, fecha_doc, path, archivo, mime, tamano, subido_por, subido_nombre)
  values (p.cedula, v_req.doc_tipo, v_nombre, p_fecha, p_path, left(nullif(btrim(coalesce(p_archivo, '')), ''), 200),
          v_meta ->> 'mimetype', nullif(v_meta ->> 'size', '')::bigint, 'ENLACE', 'la persona, por su link personal')
  returning * into v_doc;
  return jsonb_build_object('ok', true, 'doc', jsonb_build_object('id', v_doc.id, 'tipo', v_doc.tipo,
    'nombre', v_doc.nombre, 'fecha_doc', v_doc.fecha_doc));
end $$;

-- ---- 7c) La persona quita uno que subió con ESTE link (no se borra: queda el rastro, como en la ficha) ----
create or replace function public.perfil_hv_enlace_doc_quitar(p_token uuid, p_clave text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.perfilsociodemografico;
begin
  p := public._hv_enlace_validar(p_token, p_clave);
  if p.id is null then return jsonb_build_object('ok', false, 'motivo', 'Ese dato no coincide. Vuelve a abrir el enlace.'); end if;
  update perfil_documentos
     set quitado_en = now(), quitado_por = 'ENLACE', quitado_motivo = 'La persona lo quitó desde su link personal'
   where id = p_id and cedula = p.cedula and quitado_en is null and path like 'e/' || p_token::text || '/%';
  if not found then raise exception 'Ese documento ya no se puede quitar desde aquí.'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---- 8) Al abrir el link con la clave buena, también lo de los documentos ----
CREATE OR REPLACE FUNCTION public.perfil_hv_enlace_abrir(p_token uuid, p_clave text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  e      public.perfil_hv_enlaces;
  p      public.perfilsociodemografico;
  v_nom  text;
  v_dat  jsonb;
  v_quedan int;
begin
  select * into e from perfil_hv_enlaces where token = p_token;
  if e.token is null or e.vence_en < now() then
    return jsonb_build_object('ok', false, 'motivo', 'Este enlace ya no sirve (venció o no existe). Pide uno nuevo a Gestión Humana.');
  end if;
  select * into p from perfilsociodemografico where cedula = e.cedula;
  -- "Juan" de "GOMEZ PEREZ JUAN CARLOS": en Colombia van primero los dos apellidos
  v_nom := initcap(coalesce((regexp_split_to_array(btrim(p.nombre), '\s+'))[case when array_length(regexp_split_to_array(btrim(p.nombre), '\s+'), 1) >= 3 then 3 else 1 end], ''));
  if e.usado_en is not null then
    return jsonb_build_object('ok', true, 'enviado', true, 'nombre_pila', v_nom);
  end if;
  if p_clave is null then
    return jsonb_build_object('ok', true, 'nombre_pila', v_nom, 'vence_en', e.vence_en);
  end if;

  p := public._hv_enlace_validar(p_token, p_clave);
  if p.id is null then
    select 5 - intentos into v_quedan from perfil_hv_enlaces where token = p_token;
    return jsonb_build_object('ok', false, 'clave_mala', true,
      'motivo', case when v_quedan > 0 then format('Ese dato no coincide. Te quedan %s intento(s).', v_quedan)
                     else 'Este enlace se bloqueó por seguridad. Pide uno nuevo a Gestión Humana.' end);
  end if;

  -- Solo lo que la persona misma puede actualizar (nunca salario ni datos laborales) + la referencia
  -- laboral vieja, para prellenar el primer empleo.
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into v_dat
    from jsonb_each(to_jsonb(p))
   where (key = any (public.perfil_campos_autogestion())
          or key in ('ref_empresa', 'ref_cargo', 'ref_telefono_jefe', 'ref_fecha_ingreso', 'ref_fecha_retiro'))
     and jsonb_typeof(value) <> 'null';
  return jsonb_build_object('ok', true, 'nombre_pila', v_nom, 'nombre', p.nombre, 'tipo', p.tipo,
    'cedula_fin', right(p.cedula, 4), 'datos', v_dat,
    'tiene_foto', exists (select 1 from perfil_fotos where cedula = p.cedula),
    'tiene_firma', exists (select 1 from perfil_firmas where cedula = p.cedula),
    'tiene_cedula', exists (select 1 from perfil_cedulas where cedula = p.cedula),
    'docs', public._hv_enlace_docs(p.cedula, p.tipo, p_token));
end $function$;

-- ---- 9) Permisos: lo interno, cerrado; lo del link, para anon (cada función valida el link y la clave por dentro) ----
revoke all on function public._perfil_carpeta(text) from public, anon, authenticated;
revoke all on function public._perfil_doc_varios(text, text) from public, anon, authenticated;
revoke all on function public._hv_enlace_docs(text, text, uuid) from public, anon, authenticated;
revoke all on function public._perfil_enlace_subida_ok(text) from public, anon, authenticated;
grant execute on function public._perfil_enlace_subida_ok(text) to anon;   -- la evalúa la política del bucket (rol anon)
revoke all on function public.perfil_hv_enlace_doc(uuid, text, text, text, date, text, text) from public, anon, authenticated;
revoke all on function public.perfil_hv_enlace_doc_quitar(uuid, text, bigint) from public, anon, authenticated;
grant execute on function public.perfil_hv_enlace_doc(uuid, text, text, text, date, text, text) to anon, authenticated;
grant execute on function public.perfil_hv_enlace_doc_quitar(uuid, text, bigint) to anon, authenticated;
revoke all on function public.perfil_carpeta(text) from public, anon;
grant execute on function public.perfil_carpeta(text) to authenticated;
