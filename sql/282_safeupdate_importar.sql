-- 282: «UPDATE requires a WHERE clause» al importar infracciones y accidentes desde la app.
--
-- Síntoma (23/12/2026): 🚓 Infracciones → Importar, con «INFRACIONES DEL MES DE NOVIEMBRE 2026.xlsx», sale
-- «No se pudo leer: UPDATE requires a WHERE clause» y no sube nada.
-- Causa: las peticiones de la app entran por PostgREST con el rol authenticator, que tiene
-- session_preload_libraries = supautils, safeupdate. safeupdate frena TODO UPDATE o DELETE sin WHERE, también los que van
-- dentro de una función. infracciones_importar (sql/211) y accidentes_importar (sql/212) marcan el estado inicial de su
-- tabla temporal con un UPDATE sin WHERE. Las tres cargas del 04/12 se hicieron desde la consola (cargado_por =
-- postgres), que no carga safeupdate: por eso nunca había salido. Esta es la primera importación desde la app.
-- Revisadas TODAS las funciones de public: además de esas dos, solo org_activar (sql/280, del mismo día) tenía uno.
--
-- Arreglo: el WHERE que ya era verdad para todas las filas (estado is null recién insertadas; org_config tiene una sola
-- fila, id = true). Se cambia sobre la definición VIVA, sin copiar las funciones.

do $do$
declare
  f text; d text; i int;
  par text[][] := array[
    array['public.infracciones_importar(text,jsonb,text,boolean)',
          E'      when tipo_comparendo is null then ''ERROR: sin tipo de comparendo''\n    end;',
          E'      when tipo_comparendo is null then ''ERROR: sin tipo de comparendo''\n    end\n   where estado is null;  -- safeupdate (sql/282)'],
    array['public.accidentes_importar(jsonb,text,boolean)',
          E'      when placa is null then ''ERROR: sin placa''\n    end;',
          E'      when placa is null then ''ERROR: sin placa''\n    end\n   where estado is null;  -- safeupdate (sql/282)'],
    array['public.org_activar(boolean)',
          'cambiado_en = now(), cambiado_por = v_yo;',
          'cambiado_en = now(), cambiado_por = v_yo where id;  -- safeupdate (sql/282)']];
begin
  for i in 1 .. array_length(par, 1) loop
    f := par[i][1];
    d := pg_get_functiondef(f::regprocedure);
    if position('safeupdate (sql/282)' in d) > 0 or position('where id;' in d) > 0 then continue; end if;   -- ya estaba
    if (length(d) - length(replace(d, par[i][2], ''))) / length(par[i][2]) <> 1 then
      raise exception '% cambió: no se encontró una sola vez «%»', f, par[i][2];
    end if;
    execute replace(d, par[i][2], par[i][3]);
  end loop;
end $do$;

-- Comprobación (solo lee): no debe quedar ninguno sin WHERE en estas tres.
select jsonb_build_object(
  'infracciones', position('where estado is null;  -- safeupdate' in pg_get_functiondef('public.infracciones_importar(text,jsonb,text,boolean)'::regprocedure)) > 0,
  'accidentes', position('where estado is null;  -- safeupdate' in pg_get_functiondef('public.accidentes_importar(jsonb,text,boolean)'::regprocedure)) > 0,
  'org_activar', position('where id;' in pg_get_functiondef('public.org_activar(boolean)'::regprocedure)) > 0) as comprobacion;
