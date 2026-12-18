-- sql/258 · Gestión Humana y Comunicaciones maneja el Perfil sociodemográfico igual que Gestión Humana (17/12/2026)
--
-- Pedido: «Gestión humana tiene que contratar, tiene que editar, tiene que hacer todas las cosas organizadas…
-- en el usuario que le dimos a la persona no la deja ni siquiera agregar nada al perfil sociodemográfico».
-- sql/244 dejó el Perfil de solo lectura para el rol y sql/250 le abrió crear empleados y la papelería.
-- Ahora también: editar la ficha, editar y agregar vinculaciones en el historial, y la ⚙️ Lista de chequeo.
-- Sigue sin BORRAR (ghc_no_borra en perfilsociodemografico, perfil_vinculaciones y perfil_fotos): en la app
-- solo el administrador borra, igual que para Gestión Humana.
--
-- Se aplica tabla por tabla (lock_timeout). Deshacer: volver a crear las 3 políticas restrictivas
--   create policy ghc_no_edita on public.perfilsociodemografico as restrictive for update to authenticated
--     using (not (select public.es_gh_comunicaciones()));
--   (y ghc_no_edita / ghc_no_crea [for insert ... with check] en perfil_vinculaciones)
-- y devolver el bloque «if public.es_gh_comunicaciones() then raise ...» a perfil_doc_requisitos_guardar.

-- 1) Ficha de la persona
set lock_timeout = '4s';
drop policy if exists ghc_no_edita on public.perfilsociodemografico;
reset lock_timeout;

-- 2) Historial de vinculaciones
set lock_timeout = '4s';
drop policy if exists ghc_no_edita on public.perfil_vinculaciones;
drop policy if exists ghc_no_crea on public.perfil_vinculaciones;
reset lock_timeout;

-- 3) ⚙️ Lista de chequeo de la papelería
CREATE OR REPLACE FUNCTION public.perfil_doc_requisitos_guardar(p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x jsonb; v_n int := 0; v_quien text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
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
end $function$;
