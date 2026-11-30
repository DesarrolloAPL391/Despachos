-- =====================================================================================================
-- 222 · FONDO DE CESANTÍAS en el perfil del personal
-- La página CESANTIAS del Power BI de Gestión Humana no tenía de dónde sacar el dato: ni la hoja de personal
-- ni el ERP lo guardaban. Desde aquí llega por tres caminos:
--   1) la hoja de personal de GH: si le agregan la columna «FONDO DE CESANTIAS» la sincronización la trae
--      (si la celda viene vacía NO borra lo que ya haya en el ERP);
--   2) la ficha del Perfil (la edita Gestión Humana);
--   3) el link de actualización de datos del empleado (lo aprueba Gestión Humana, como los demás campos).
-- Las funciones que ya existen se cambian EN EL SERVIDOR (replace sobre pg_get_functiondef) y se comprueba que
-- cada reemplazo encontró su texto exactamente una vez: si alguien las cambió, falla en vez de dañarlas.
-- =====================================================================================================
set lock_timeout = '5s';

-- ---- 1) la columna ----
alter table public.perfilsociodemografico add column if not exists fondo_cesantias text;
comment on column public.perfilsociodemografico.fondo_cesantias is
  'Fondo de cesantías (PORVENIR, PROTECCIÓN, COLFONDOS, SKANDIA, FONDO NACIONAL DEL AHORRO, NO APLICA). sql/222';

-- ---- 2) el nombre del fondo como lo escriba la hoja → el de la lista del ERP ----
create or replace function public._perfil_cesantias(v text)
returns text language sql immutable set search_path = public as $$
  with x as (select btrim(regexp_replace(translate(upper(coalesce(v, '')), 'ÁÉÍÓÚÜÑ', 'AEIOUUN'), '\s+', ' ', 'g')) t)
  select case
    when t in ('', '-', '--', '#N/D', '#N/A', 'N.A', 'SIN DATO', 'NINGUNO') then null
    when t in ('NA', 'N/A', 'NO APLICA', 'NO TIENE') then 'NO APLICA'
    when t like '%PORVENIR%' then 'PORVENIR'
    when t like '%PROTECCION%' then 'PROTECCIÓN'
    when t like '%COLFONDOS%' then 'COLFONDOS'
    when t like '%SKANDIA%' or t like '%OLD MUTUAL%' then 'SKANDIA'
    when t = 'FNA' or t like '%FONDO NACIONAL%' then 'FONDO NACIONAL DEL AHORRO'
    else left(t, 80)
  end from x
$$;
revoke all on function public._perfil_cesantias(text) from public, anon, authenticated;

-- ---- 3) el empleado lo puede mandar desde el link (la lista de campos de autogestión) ----
do $$
declare d text; n text; s text := '''eps'',''afp'',';
begin
  d := pg_get_functiondef('public.perfil_campos_autogestion()'::regprocedure);
  if position('fondo_cesantias' in d) > 0 then return; end if;
  if (length(d) - length(replace(d, s, ''))) / length(s) <> 1 then
    raise exception 'perfil_campos_autogestion: no encontré «eps,afp» una sola vez';
  end if;
  n := replace(d, s, s || '''fondo_cesantias'',');
  execute n;
end $$;

-- ---- 4) la sincronización con la hoja de personal (perfil_sync, sql/133) ----
do $$
declare
  d text; n text;
  p text[][] := array[
    -- la columna de la hoja (cualquiera de esos encabezados; csv_a_json ya los pasó por _norm_cab)
    array['as motivo_restriccion',
          'as motivo_restriccion,' || chr(10) || '           public._perfil_cesantias(coalesce(j->>''FONDO DE CESANTIAS'', j->>''FONDO CESANTIAS'', j->>''CESANTIAS'')) as fondo_cesantias'],
    -- las altas
    array['estado_restriccion, motivo_restriccion)', 'estado_restriccion, motivo_restriccion, fondo_cesantias)'],
    array['o.estado_restriccion, o.motivo_restriccion', 'o.estado_restriccion, o.motivo_restriccion, o.fondo_cesantias'],
    -- los cambios: manda la hoja, pero vacía no borra
    array['motivo_restriccion = coalesce(o.motivo_restriccion, p.motivo_restriccion),',
          'motivo_restriccion = coalesce(o.motivo_restriccion, p.motivo_restriccion),' || chr(10) || '        fondo_cesantias = coalesce(o.fondo_cesantias, p.fondo_cesantias),']];
  i int;
begin
  d := pg_get_functiondef('public.perfil_sync(boolean)'::regprocedure);
  if position('fondo_cesantias' in d) > 0 then return; end if;
  n := d;
  for i in 1 .. array_length(p, 1) loop
    if (length(n) - length(replace(n, p[i][1], ''))) / length(p[i][1]) <> 1 then
      raise exception 'perfil_sync: el texto % no está una sola vez', i;
    end if;
    n := replace(n, p[i][1], p[i][2]);
  end loop;
  execute n;
end $$;

reset lock_timeout;
