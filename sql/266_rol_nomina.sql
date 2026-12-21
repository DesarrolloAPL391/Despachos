-- 266: ROL «NÓMINA» (la persona que lleva la nómina de Autobuses El Poblado Laureles).
--
-- Lo que pidió el usuario (21/12/2026): «quiero que crees un rol de nómina en el cual va a tener acceso a las
-- vacaciones, empleados solo vista con vista de los documentos, también que tenga la notificación de cuando un
-- empleado ingresa, esto es super importante».
-- Lo que eligió el mismo día: la alerta igual que la de Control (ventana que no se cierra sola, con confirmación),
-- avisos de INGRESOS y RETIROS (eso va en sql/267), y el alcance es SOLO eso:
--   * 🏖️ Vacaciones: lo que ya hacía «Nómina» (marcar «recibido en nómina» y quitarlo). Antes Nómina era una lista
--     de correos (vacaciones_nomina, vacía) más administración; ahora también el rol.
--   * 👥 Empleados: el Perfil sociodemográfico y el historial de vinculaciones en SOLO LECTURA (con salario: es su
--     trabajo), la ficha de cada persona con su foto y su carpeta de documentos (verlos y descargarlos). No crea, no
--     edita, no borra, no sube ni quita documentos, no cambia la foto ni la ⚙️ lista de chequeo.
--   * Nada más: ni despachos, ni mapa, ni parque, ni el resto de Talento humano (aspirantes, disciplinarios,
--     certificados, indicadores…), como la portería y Liquidaciones.
-- Las cuentas las crea solo administración (👤 Usuarios). No tiene turno: entra a cualquier hora.
--
-- En local y SOLO para administración hasta que el usuario diga (regla del 22/10/2026).
-- Se aplica POR PARTES (cada «-- @@» es una petición aparte con lock_timeout). El bloque 5 (cerrar las demás tablas)
-- NO va aquí: se aplica TABLA POR TABLA con su propio programa, como sql/243 (un candado por tabla, con reintentos).
-- El bloque 1 (la lista de roles) va AL FINAL: hasta entonces nadie puede tener el rol, así que nunca existe con las
-- tablas abiertas.

-- @@ 1) El rol ------------------------------------------------------------------------------------------------
alter table public.perfiles drop constraint if exists perfiles_rol_check;
alter table public.perfiles add constraint perfiles_rol_check
  check (rol in ('admin', 'despachador', 'auditor', 'afiliado', 'gestion_humana', 'vigilante', 'coordinador', 'liquidaciones',
                 'gh_comunicaciones', 'nomina'));

-- @@ 2) Quién es de nómina, horario, contexto y creación de la cuenta ------------------------------------------------
create or replace function public.es_nomina()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select exists(select 1 from public.perfiles where id = auth.uid() and rol = 'nomina' and activo); $$;
revoke all on function public.es_nomina() from public, anon;
grant execute on function public.es_nomina() to authenticated;

-- Quién LEE los empleados (Perfil, historial, ficha y documentos): Talento humano (administración, GH y GH y
-- Comunicaciones) y Nómina. Escribir sigue siendo es_talento_humano().
create or replace function public.es_th_lee()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select public.es_talento_humano() or public.es_nomina(); $$;
revoke all on function public.es_th_lee() from public, anon;
grant execute on function public.es_th_lee() to authenticated;

-- Sin turno: entra a cualquier hora. Se cambia la lista de roles sobre la definición VIVA (no se copia la función).
do $do$
declare
  f text; d text;
  viejo text := $$'coordinador','liquidaciones')$$;
  nuevo text := $$'coordinador','liquidaciones','nomina')$$;
begin
  foreach f in array array['public.en_horario()', 'public.mi_acceso_horario()'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position($$'nomina'$$ in d) > 0 then continue; end if;   -- ya estaba
    if (length(d) - length(replace(d, viejo, ''))) / length(viejo) <> 1 then
      raise exception '% cambió: no se encontró una sola vez la lista de roles', f;
    end if;
    execute replace(d, viejo, nuevo);
  end loop;
end $do$;

-- mi_contexto: sin rutas ni tablas de despacho. La rama va antes de la de liquidaciones.
do $do$
declare
  d text := pg_get_functiondef('public.mi_contexto()'::regprocedure);
  ancla text := E'  -- LIQUIDACIONES (sql/243)';
begin
  if position('''nomina''' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, ancla, ''))) / length(ancla) <> 1 then
    raise exception 'mi_contexto cambió: no se encontró una sola vez la rama de liquidaciones';
  end if;
  d := replace(d, ancla,
    E'  -- NÓMINA (sql/266): vacaciones, los empleados en solo lectura y sus ingresos y retiros. Sin rutas ni turno.\n'
    || E'  if v_rol = ''nomina'' then\n'
    || E'    return jsonb_build_object(''email'',v_email,''rol'',''nomina'',''nombre'',v_nombre,\n'
    || E'      ''rutas'',''[]''::jsonb,''ids'',''[]''::jsonb,''tablas'',''[]''::jsonb,''grupos'',''[]''::jsonb);\n'
    || E'  end if;\n' || ancla);
  execute d;
end $do$;

-- Crear la cuenta: acepta el rol y SOLO administración lo crea.
do $do$
declare
  d text := pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure);
  par text[][] := array[
    array[$$'liquidaciones','gh_comunicaciones') then$$, $$'liquidaciones','gh_comunicaciones','nomina') then$$],
    array[$$/liquidaciones/gh_comunicaciones)'$$, $$/liquidaciones/gh_comunicaciones/nomina)'$$],
    array[$$'liquidaciones','gh_comunicaciones') and not$$, $$'liquidaciones','gh_comunicaciones','nomina') and not$$]];
  i int;
begin
  if position($$'nomina'$$ in d) > 0 then return; end if;   -- ya estaba
  for i in 1 .. array_length(par, 1) loop
    if (length(d) - length(replace(d, par[i][1], ''))) / length(par[i][1]) <> 1 then
      raise exception 'admin_crear_usuario cambió: no se encontró una sola vez «%»', par[i][1];
    end if;
    d := replace(d, par[i][1], par[i][2]);
  end loop;
  execute d;
end $do$;

-- @@ 3) Vacaciones: Nómina es también el rol -----------------------------------------------------------------------
-- es_vac_nomina() abre todo lo de Nómina en vacaciones: vacaciones_estado (es_nomina), vacaciones_nomina_recibir y
-- _quitar, la lectura de la tabla y de aprobaciones_log (es_vac_ver) y los soportes del bucket 'vacaciones'.
create or replace function public.es_vac_nomina()
returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select public.es_admin() or public.es_nomina() or exists (
    select 1 from public.vacaciones_nomina n where lower(n.email) = lower(coalesce(auth.email(), '')));
$function$;

-- @@ 4) Los empleados en SOLO LECTURA, con su carpeta de documentos ---------------------------------------------------
-- Lectura directa de las tablas del Perfil que usa la ficha (las de escribir siguen con es_talento_humano()).
do $do$
declare t text;
begin
  foreach t in array array['perfilsociodemografico', 'perfil_vinculaciones', 'perfil_fotos', 'perfil_cedulas',
                           'perfil_firmas', 'perfil_documentos', 'perfil_doc_requisitos'] loop
    execute format('drop policy if exists nomina_lee on public.%I', t);
    execute format('create policy nomina_lee on public.%I for select to authenticated using ((select public.es_nomina()))', t);
  end loop;
end $do$;

-- La 🗂️ carpeta de documentos de la ficha (sql/228): la ve también Nómina. Solo LEEN: no cambian nada.
do $do$
declare
  f text; d text;
  par text[][] := array[
    array['public.perfil_carpeta(text)', $$if not public.es_talento_humano() then raise exception 'Solo Talento humano ve$$,
                                         $$if not public.es_th_lee() then raise exception 'Solo Talento humano y Nómina ven$$],
    array['public.perfil_carpeta_archivo(text,text)', $$if not public.es_talento_humano() then raise exception 'Solo Talento humano abre$$,
                                                      $$if not public.es_th_lee() then raise exception 'Solo Talento humano y Nómina abren$$]];
  i int;
begin
  for i in 1 .. array_length(par, 1) loop
    d := pg_get_functiondef(par[i][1]::regprocedure);
    if position('es_th_lee()' in d) > 0 then continue; end if;   -- ya estaba
    if (length(d) - length(replace(d, par[i][2], ''))) / length(par[i][2]) <> 1 then
      raise exception '% cambió: no se encontró una sola vez la puerta de Talento humano', par[i][1];
    end if;
    execute replace(d, par[i][2], par[i][3]);
  end loop;
end $do$;

-- Los archivos de esa carpeta: Nómina los puede VER y descargar (no subir, cambiar ni borrar). Son los mismos depósitos
-- que lee Talento humano; 'vacaciones' ya lo abre es_vac_ver().
drop policy if exists nomina_lee_docs on storage.objects;
create policy nomina_lee_docs on storage.objects for select to authenticated
  using ((select public.es_nomina())
         and (bucket_id in ('perfil-docs', 'aspirantes', 'antecedentes', 'certificados', 'actividades')
              or (bucket_id = 'docs-conductores' and name ~ '^[^/]+/licencia/')));

-- Y en el almacenamiento NO escribe en ningún lado (solo lee lo de arriba y los soportes de vacaciones).
drop policy if exists nomina_solo_lee on storage.objects;
create policy nomina_solo_lee on storage.objects as restrictive for all to authenticated
  using (not (select public.es_nomina())
         or bucket_id in ('perfil-docs', 'aspirantes', 'antecedentes', 'certificados', 'actividades', 'docs-conductores', 'vacaciones'))
  with check (not (select public.es_nomina()));

-- @@ 5) (NO se aplica aquí) Cerrar las demás tablas ------------------------------------------------------------------
-- Igual que Liquidaciones (sql/243): muchas tablas las lee cualquier cuenta que inicie sesión (rutas, conductores,
-- horarios, parque, perfiles de usuario…). En TODAS las tablas que tienen «sin_vigilante», MENOS las que Nómina lee
-- (las 7 del Perfil de arriba, vacaciones y aprobaciones_log), se crea UNA POR UNA, con lock_timeout corto y reintentos
-- (scratchpad nomina_rol/aplicar_266.py):
--   drop policy if exists sin_nomina on public.<tabla>;
--   create policy sin_nomina on public.<tabla> as restrictive for all to authenticated
--     using (not (select public.es_nomina())) with check (not (select public.es_nomina()));
-- En las 9 que sí lee, tres restrictivas que NO lo dejan escribir (por si algún día se abre una política de escritura).
-- Van separadas porque una sola «for all» también le cerraría la lectura:
--   create policy nomina_no_escribe_ins on public.<tabla> as restrictive for insert to authenticated
--     with check (not (select public.es_nomina()));
--   create policy nomina_no_escribe_upd on public.<tabla> as restrictive for update to authenticated
--     using (not (select public.es_nomina())) with check (not (select public.es_nomina()));
--   create policy nomina_no_escribe_del on public.<tabla> as restrictive for delete to authenticated
--     using (not (select public.es_nomina()));
-- Para los demás roles la condición es verdadera y se evalúa una vez por consulta: no les cambia nada.
-- OJO: una tabla nueva con RLS no la recibe sola (lo mismo que sin_vigilante y sin_liquidaciones): agregársela.

-- @@ 6) Comprobación (solo lee) --------------------------------------------------------------------------------------
select jsonb_build_object(
  'rol_en_la_lista', (select pg_get_constraintdef(c.oid) like '%nomina%' from pg_constraint c
                       where c.conrelid = 'public.perfiles'::regclass and c.conname = 'perfiles_rol_check'),
  'horario', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
               and p.proname in ('en_horario', 'mi_acceso_horario') and pg_get_functiondef(p.oid) like '%''nomina''%'),
  'contexto', (select pg_get_functiondef('public.mi_contexto()'::regprocedure) like '%''nomina''%'),
  'crear_cuenta', (select pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure) like '%''nomina''%'),
  'vacaciones', (select pg_get_functiondef('public.es_vac_nomina()'::regprocedure) like '%es_nomina()%'),
  'carpeta', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
               and p.proname in ('perfil_carpeta', 'perfil_carpeta_archivo') and pg_get_functiondef(p.oid) like '%es_th_lee()%'),
  'tablas_que_lee', (select count(*) from pg_policies where schemaname = 'public' and policyname = 'nomina_lee'),
  'storage', (select count(*) from pg_policies where schemaname = 'storage' and policyname in ('nomina_lee_docs', 'nomina_solo_lee')),
  'para_anon', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
                 and p.proname in ('es_nomina', 'es_th_lee') and has_function_privilege('anon', p.oid, 'execute')),
  'tablas_con_sin_vigilante', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_vigilante'),
  'tablas_con_sin_nomina', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_nomina'),
  'tablas_con_nomina_no_escribe', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname like 'nomina_no_escribe%'),
  'cuentas_de_nomina', (select count(*) from public.perfiles where rol = 'nomina')) as comprobacion;
