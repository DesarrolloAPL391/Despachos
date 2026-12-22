-- 274: ROL «TALLER» (el jefe de mantenimiento de Autobuses El Poblado Laureles).
--
-- Lo que pidió el usuario (22/12/2026): «con lo de taller y las preoperacionales, las incidencias las va a revisar taller».
-- Lo que eligió el mismo día:
--   * Quién revisa: una cuenta del JEFE DE MANTENIMIENTO con un rol nuevo «Taller», que solo ve el grupo 🛠️ Taller:
--     las incidencias del preoperacional (sql/275) y los 🔧 Casos del taller (sql/271): diagnóstico, orden de trabajo,
--     pedido y entrega de repuestos (hasta que compras tenga su cuenta), trabajos hechos y «listo para salir».
--   * La LLEGADA y la SALIDA no: esas las registra portería desde su link (sql/272). En el ERP siguen solo para
--     administración (por si una se quedó sin registrar). Las cuentas de portería (🔑) también son solo de administración.
--   * Nada más: ni despachos, ni mapa, ni parque, ni Talento humano, ni la tabla del preoperacional con las fotos de los
--     conductores, como Nómina y Liquidaciones.
-- Las cuentas las crea solo administración (👤 Usuarios). No tiene turno: entra a cualquier hora.
--
-- Se aplica POR PARTES (cada «-- @@» es una petición aparte con lock_timeout). El bloque 4 (cerrar las demás tablas)
-- NO va aquí: se aplica TABLA POR TABLA con su propio programa, como sql/266. El bloque 1 (la lista de roles) va AL
-- FINAL: hasta entonces nadie puede tener el rol, así que nunca existe con las tablas abiertas.

-- @@ 1) El rol ------------------------------------------------------------------------------------------------
alter table public.perfiles drop constraint if exists perfiles_rol_check;
alter table public.perfiles add constraint perfiles_rol_check
  check (rol in ('admin', 'despachador', 'auditor', 'afiliado', 'gestion_humana', 'vigilante', 'coordinador', 'liquidaciones',
                 'gh_comunicaciones', 'nomina', 'taller'));

-- @@ 2) Quién es del taller, horario, contexto y creación de la cuenta ------------------------------------------------
create or replace function public.es_taller()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select exists(select 1 from public.perfiles where id = auth.uid() and rol = 'taller' and activo); $$;
revoke all on function public.es_taller() from public, anon;
grant execute on function public.es_taller() to authenticated;

-- Sin turno: entra a cualquier hora. Se cambia la lista de roles sobre la definición VIVA (no se copia la función).
do $do$
declare
  f text; d text;
  viejo text := $$'coordinador','liquidaciones','nomina')$$;
  nuevo text := $$'coordinador','liquidaciones','nomina','taller')$$;
begin
  foreach f in array array['public.en_horario()', 'public.mi_acceso_horario()'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position($$'taller'$$ in d) > 0 then continue; end if;   -- ya estaba
    if (length(d) - length(replace(d, viejo, ''))) / length(viejo) <> 1 then
      raise exception '% cambió: no se encontró una sola vez la lista de roles', f;
    end if;
    execute replace(d, viejo, nuevo);
  end loop;
end $do$;

-- mi_contexto: sin rutas ni tablas de despacho. La rama va antes de la de Nómina.
do $do$
declare
  d text := pg_get_functiondef('public.mi_contexto()'::regprocedure);
  ancla text := E'  -- NÓMINA (sql/266)';
begin
  if position('''taller''' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, ancla, ''))) / length(ancla) <> 1 then
    raise exception 'mi_contexto cambió: no se encontró una sola vez la rama de Nómina';
  end if;
  d := replace(d, ancla,
    E'  -- TALLER (sql/274): el jefe de mantenimiento. Solo 🛠️ Taller (casos e incidencias del preoperacional). Sin rutas ni turno.\n'
    || E'  if v_rol = ''taller'' then\n'
    || E'    return jsonb_build_object(''email'',v_email,''rol'',''taller'',''nombre'',v_nombre,\n'
    || E'      ''rutas'',''[]''::jsonb,''ids'',''[]''::jsonb,''tablas'',''[]''::jsonb,''grupos'',''[]''::jsonb);\n'
    || E'  end if;\n' || ancla);
  execute d;
end $do$;

-- Crear la cuenta: acepta el rol y SOLO administración lo crea.
do $do$
declare
  d text := pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure);
  par text[][] := array[
    array[$$'liquidaciones','gh_comunicaciones','nomina') then$$, $$'liquidaciones','gh_comunicaciones','nomina','taller') then$$],
    array[$$/liquidaciones/gh_comunicaciones/nomina)'$$, $$/liquidaciones/gh_comunicaciones/nomina/taller)'$$],
    array[$$'liquidaciones','gh_comunicaciones','nomina') and not$$, $$'liquidaciones','gh_comunicaciones','nomina','taller') and not$$]];
  i int;
begin
  if position($$'taller'$$ in d) > 0 then return; end if;   -- ya estaba
  for i in 1 .. array_length(par, 1) loop
    if (length(d) - length(replace(d, par[i][1], ''))) / length(par[i][1]) <> 1 then
      raise exception 'admin_crear_usuario cambió: no se encontró una sola vez «%»', par[i][1];
    end if;
    d := replace(d, par[i][1], par[i][2]);
  end loop;
  execute d;
end $do$;

-- @@ 3) Lo que hace el taller -----------------------------------------------------------------------------------------
-- Los 🔧 Casos del taller (sql/271): administración y el taller. También ve las fotos de los casos (es_tcaso_ve, sql/272).
create or replace function public._tcaso_puede()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select public.es_admin() or public.es_taller(); $$;
revoke all on function public._tcaso_puede() from public, anon, authenticated;

-- La LLEGADA y la SALIDA en el ERP siguen solo para administración: las registra portería desde su link.
do $do$
declare
  d text := pg_get_functiondef('public.taller_caso_anotar(bigint,text,jsonb)'::regprocedure);
  ancla text := E'  v_firma := public._tcaso_firma();\n';
begin
  if position('las registra portería desde su link' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, ancla, ''))) / length(ancla) <> 1 then
    raise exception 'taller_caso_anotar cambió: no se encontró una sola vez la firma';
  end if;
  d := replace(d, ancla,
    E'  -- sql/274: la llegada y la salida las registra portería desde su link; en el ERP, solo administración\n'
    || E'  if v_paso in (''LLEGADA'', ''SALIDA'') and not (select public.es_admin()) then\n'
    || E'    return jsonb_build_object(''ok'', false, ''error'', ''La llegada y la salida las registra portería desde su link.'');\n'
    || E'  end if;\n' || ancla);
  execute d;
end $do$;

-- En el almacenamiento solo VE las fotos de los casos (es_tcaso_ve) y no escribe en ningún lado.
drop policy if exists taller_solo_lee on storage.objects;
create policy taller_solo_lee on storage.objects as restrictive for all to authenticated
  using (not (select public.es_taller()) or bucket_id = 'taller-casos')
  with check (not (select public.es_taller()));

-- @@ 4) (NO se aplica aquí) Cerrar las demás tablas ------------------------------------------------------------------
-- Igual que Nómina (sql/266): muchas tablas las lee cualquier cuenta que inicie sesión. En TODAS las que tienen
-- «sin_vigilante» se crea UNA POR UNA, con lock_timeout corto y reintentos (scratchpad taller_rol/aplicar_274.py):
--   drop policy if exists sin_taller on public.<tabla>;
--   create policy sin_taller on public.<tabla> as restrictive for all to authenticated
--     using (not (select public.es_taller())) with check (not (select public.es_taller()));
-- El taller no lee ninguna tabla directo: todo lo suyo va por funciones (taller_casos_*, taller_preop_*).
-- Para los demás roles la condición es verdadera y se evalúa una vez por consulta: no les cambia nada.
-- OJO: una tabla nueva con RLS no la recibe sola (lo mismo que sin_vigilante y sin_nomina): agregársela.

-- @@ 5) Comprobación (solo lee) --------------------------------------------------------------------------------------
select jsonb_build_object(
  'rol_en_la_lista', (select pg_get_constraintdef(c.oid) like '%taller%' from pg_constraint c
                       where c.conrelid = 'public.perfiles'::regclass and c.conname = 'perfiles_rol_check'),
  'horario', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
               and p.proname in ('en_horario', 'mi_acceso_horario') and pg_get_functiondef(p.oid) like '%''taller''%'),
  'contexto', (select pg_get_functiondef('public.mi_contexto()'::regprocedure) like '%''taller''%'),
  'crear_cuenta', (select pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure) like '%''taller''%'),
  'casos', (select pg_get_functiondef('public._tcaso_puede()'::regprocedure) like '%es_taller()%'),
  'llegada_salida_solo_admin', (select pg_get_functiondef('public.taller_caso_anotar(bigint,text,jsonb)'::regprocedure) like '%las registra portería desde su link%'),
  'storage', (select count(*) from pg_policies where schemaname = 'storage' and policyname = 'taller_solo_lee'),
  'para_anon', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
                 and p.proname in ('es_taller', '_tcaso_puede') and has_function_privilege('anon', p.oid, 'execute')),
  'tablas_con_sin_vigilante', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_vigilante'),
  'tablas_con_sin_taller', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_taller'),
  'cuentas_de_taller', (select count(*) from public.perfiles where rol = 'taller')) as comprobacion;
