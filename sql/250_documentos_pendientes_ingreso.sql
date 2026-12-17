-- 250: DOCUMENTOS ESCANEADOS AL CREAR UN EMPLEADO (17/12/2026).
-- Pedido: "cuando Gestión Humana y Comunicaciones vaya a crear un empleado, que le dé un recordatorio de que tiene
-- que montar los documentos escaneados (de los que ya tenemos el conocimiento de qué son). Eso es súper importante."
-- Y sobre el rol: "sí, dáselo, lo deben de tener" (crear empleados y subirles los documentos).
--
-- Hasta hoy (sql/244) el rol «Gestión Humana y Comunicaciones» veía el Perfil completo pero no creaba a nadie con
-- «Nuevo» ni subía papelería. Desde el 01/11/2026 entraron 37 personas y ninguna tiene un documento en la carpeta.
--
--   1) Perfil sociodemográfico: el rol CREA empleados («Nuevo»). Editar y borrar la ficha siguen cerrados, y el
--      historial de vinculaciones igual (lo llena la base sola al crear, retirar o reingresar).
--   2) Foto de la ficha: la sube y la cambia (es la de su carnet); quitarla, no.
--   3) Papelería: sube el archivo al depósito y lo registra, le cambia el nombre, lo quita (con motivo, queda el
--      rastro) y lo fija a un ingreso. La ⚙️ lista de chequeo (qué documento se pide) sigue siendo de Gestión Humana.
--   4) perfil_docs_pendientes(p_desde): quiénes entraron desde esa fecha y qué les falta de la lista de chequeo de su
--      ingreso. Usa la misma carpeta de la ficha (perfil_carpeta, sql/228): lo que diga la ficha dice el recordatorio.
--
-- Probado en rollback 70/70 (scratchpad/docrec/p_250.sql; sin el cambio fallan justo las 12 del rol). Se aplica bloque por
-- bloque con lock_timeout (scratchpad/docrec/aplicar_250.py). Pantalla: banco 59/59 (recorrer_docrec.mjs).
--
-- DESHACER: volver a crear ghc_no_crea en perfilsociodemografico; ghc_no_crea y ghc_no_edita en perfil_fotos;
-- ghc_no_sube_papeleria en storage.objects (como en sql/244); volver a poner el bloque «if public.es_gh_comunicaciones()»
-- en perfil_doc_registrar, perfil_doc_editar, perfil_doc_quitar y perfil_doc_ingreso; drop function
-- public.perfil_docs_pendientes(date).

set lock_timeout = '5s';

-- @@ 1) Crear empleados en el Perfil (solo crear) -----------------------------------------------------------------------
drop policy if exists ghc_no_crea on public.perfilsociodemografico;

-- @@ 2) La foto de la ficha: subir y cambiar (el guardado es un upsert: crear + cambiar) --------------------------------
drop policy if exists ghc_no_crea on public.perfil_fotos;
drop policy if exists ghc_no_edita on public.perfil_fotos;

-- @@ 3a) El archivo al depósito de la papelería ---------------------------------------------------------------------------
drop policy if exists ghc_no_sube_papeleria on storage.objects;

-- @@ 3b) Las 4 funciones de la papelería: se quita el bloque que puso sql/244 (sobre la definición VIVA). La de la lista
-- de chequeo (perfil_doc_requisitos_guardar) lo conserva.
do $do$
declare
  f text; d text;
  viejo text := 'if not public.es_talento_humano() then raise exception';
  bloque text := E'if public.es_gh_comunicaciones() then   -- sql/244\n'
              || E'    raise exception ''Gestión Humana y Comunicaciones solo consulta la papelería.'';\n'
              || E'  end if;\n'
              || E'  if not public.es_talento_humano() then raise exception';
begin
  foreach f in array array['public.perfil_doc_registrar(text,text,text,date,text,text,text,bigint)',
                           'public.perfil_doc_editar(bigint,text,text,date)',
                           'public.perfil_doc_quitar(bigint,text)',
                           'public.perfil_doc_ingreso(bigint,bigint)'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position('es_gh_comunicaciones' in d) = 0 then continue; end if;   -- ya estaba quitado
    if (length(d) - length(replace(d, bloque, ''))) / length(bloque) <> 1 then
      raise exception '% cambió: no se encontró una sola vez el bloque de sql/244', f;
    end if;
    execute replace(d, bloque, viejo);
  end loop;
end $do$;

-- @@ 4) Documentos pendientes de los ingresos ----------------------------------------------------------------------------
-- Una fila por persona con algo pendiente: su último ingreso (el «actual» de la carpeta) empezó desde p_desde (null =
-- todos) y la persona está ACTIVA o ese ingreso sigue abierto y es de los últimos 90 días (el reingreso queda
-- INACTIVO hasta que lo activan, sql/143, y es justo cuando hay que pedirle los papeles).
create or replace function public.perfil_docs_pendientes(p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  p     record;
  r     jsonb;
  v_chk jsonb;
  v_out jsonb := '[]'::jsonb;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public.es_talento_humano() then raise exception 'Solo Talento humano ve los documentos pendientes.'; end if;
  for p in
    select ps.cedula, ps.nombre, ps.tipo, ps.cargo, ps.area, ps.estado, v.id as vinc, v.fecha_ingreso
      from perfilsociodemografico ps
      join lateral (select vv.id, vv.fecha_ingreso, vv.fecha_retiro from perfil_vinculaciones vv
                     where vv.cedula = ps.cedula
                     order by vv.fecha_ingreso desc nulls last, vv.id desc limit 1) v on true
     where (p_desde is null or v.fecha_ingreso >= p_desde)
       and (ps.estado = 'ACTIVO' or (v.fecha_retiro is null and v.fecha_ingreso >= v_hoy - 90))
  loop
    r := public.perfil_carpeta(p.cedula);
    select coalesce(jsonb_agg(c), '[]'::jsonb) into v_chk
      from jsonb_array_elements(r -> 'checklist') c where c ->> 'grupo' = 'V' || p.vinc;
    continue when jsonb_array_length(v_chk) = 0
               or not exists (select 1 from jsonb_array_elements(v_chk) c where (c ->> 'n')::int = 0);
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'cedula', p.cedula, 'nombre', p.nombre, 'tipo', p.tipo, 'cargo', p.cargo, 'area', p.area, 'estado', p.estado,
      'fecha_ingreso', p.fecha_ingreso, 'total', jsonb_array_length(v_chk),
      'tiene', (select coalesce(jsonb_agg(c ->> 'doc_tipo'), '[]'::jsonb) from jsonb_array_elements(v_chk) c where (c ->> 'n')::int > 0),
      'faltan', (select coalesce(jsonb_agg(c ->> 'doc_tipo'), '[]'::jsonb) from jsonb_array_elements(v_chk) c where (c ->> 'n')::int = 0)));
  end loop;
  return jsonb_build_object('desde', p_desde, 'personas', v_out);
end $$;
revoke all on function public.perfil_docs_pendientes(date) from public, anon;
grant execute on function public.perfil_docs_pendientes(date) to authenticated;

-- @@ 5) Comprobación ------------------------------------------------------------------------------------------------------
select jsonb_build_object(
  'ghc_crea_perfil', not exists (select 1 from pg_policies where tablename = 'perfilsociodemografico' and policyname = 'ghc_no_crea'),
  'ghc_sigue_sin_editar_perfil', (select count(*) from pg_policies where tablename = 'perfilsociodemografico' and policyname in ('ghc_no_edita', 'ghc_no_borra')),
  'ghc_sigue_sin_tocar_vinculaciones', (select count(*) from pg_policies where tablename = 'perfil_vinculaciones' and policyname like 'ghc_no_%'),
  'foto_solo_sin_borrar', (select array_agg(policyname order by policyname) from pg_policies where tablename = 'perfil_fotos' and policyname like 'ghc_no_%'),
  'deposito_abierto', not exists (select 1 from pg_policies where schemaname = 'storage' and policyname = 'ghc_no_sube_papeleria'),
  'funciones_abiertas', (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname = 'public' and p.proname in ('perfil_doc_registrar', 'perfil_doc_editar', 'perfil_doc_quitar', 'perfil_doc_ingreso')
                            and pg_get_functiondef(p.oid) not like '%es_gh_comunicaciones%'),
  'lista_sigue_de_gh', (select pg_get_functiondef('public.perfil_doc_requisitos_guardar(jsonb)'::regprocedure) like '%es_gh_comunicaciones%'),
  'pendientes_para_anon', has_function_privilege('anon', 'public.perfil_docs_pendientes(date)', 'execute'),
  'pendientes_para_sesion', has_function_privilege('authenticated', 'public.perfil_docs_pendientes(date)', 'execute')) as comprobacion;
