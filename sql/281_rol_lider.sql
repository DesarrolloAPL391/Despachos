-- 281: ROL «LÍDER» (los líderes de área del organigrama que no tienen otra cuenta en el ERP).
--
-- Pedido del usuario (23/12/2026): los líderes (las cajas rojas del organigrama, sql/280) aprueban las vacaciones y los
-- permisos de su equipo CON SU PROPIA CUENTA. Cuatro no tenían cuenta (asistente de gerencia, contabilidad, director
-- operativo y seguridad vial). Este rol es para ellos: SOLO ve ✅ Mi equipo (lo que le toca aprobar) y 🏢 Organigrama.
-- Nada más: ni despachos, ni mapa, ni parque, ni la tabla del perfil. Como Taller (sql/274) y Nómina (sql/266).
-- Lo que aprueba NO sale del rol: sale de la caja del organigrama en la que Gestión Humana pone su correo. Por eso un
-- líder que ya tiene cuenta (monitor, taller, Gestión Humana) aprueba con la que tiene, sin este rol.
-- Las cuentas las crea solo administración (👤 Usuarios). No tiene turno: entra a cualquier hora.
--
-- Se aplica POR PARTES (cada «-- @@» es una petición aparte con lock_timeout). El bloque 4 (cerrar las demás tablas)
-- NO va aquí: se aplica TABLA POR TABLA con su propio programa (scratchpad organi/aplicar_280.py), como sql/274. El
-- bloque 1 (la lista de roles) va AL FINAL: hasta entonces nadie puede tener el rol, así que nunca existe con las tablas
-- abiertas.

-- @@ 1) El rol ------------------------------------------------------------------------------------------------
alter table public.perfiles drop constraint if exists perfiles_rol_check;
alter table public.perfiles add constraint perfiles_rol_check
  check (rol in ('admin', 'despachador', 'auditor', 'afiliado', 'gestion_humana', 'vigilante', 'coordinador', 'liquidaciones',
                 'gh_comunicaciones', 'nomina', 'taller', 'lider'));

-- @@ 2) Quién es líder, horario, contexto y creación de la cuenta ------------------------------------------------
create or replace function public.es_rol_lider()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select exists(select 1 from public.perfiles where id = auth.uid() and rol = 'lider' and activo); $$;
revoke all on function public.es_rol_lider() from public, anon;
grant execute on function public.es_rol_lider() to authenticated;

-- Sin turno: entra a cualquier hora. Se cambia la lista de roles sobre la definición VIVA (no se copia la función).
do $do$
declare
  f text; d text;
  viejo text := $$'coordinador','liquidaciones','nomina','taller')$$;
  nuevo text := $$'coordinador','liquidaciones','nomina','taller','lider')$$;
begin
  foreach f in array array['public.en_horario()', 'public.mi_acceso_horario()'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position($$'lider'$$ in d) > 0 then continue; end if;   -- ya estaba
    if (length(d) - length(replace(d, viejo, ''))) / length(viejo) <> 1 then
      raise exception '% cambió: no se encontró una sola vez la lista de roles', f;
    end if;
    execute replace(d, viejo, nuevo);
  end loop;
end $do$;

-- mi_contexto: sin rutas ni tablas de despacho. La rama va antes de la de Taller.
do $do$
declare
  d text := pg_get_functiondef('public.mi_contexto()'::regprocedure);
  ancla text := E'  -- TALLER (sql/274)';
begin
  if position('''lider''' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, ancla, ''))) / length(ancla) <> 1 then
    raise exception 'mi_contexto cambió: no se encontró una sola vez la rama de Taller';
  end if;
  d := replace(d, ancla,
    E'  -- LÍDER (sql/281): un líder de área del organigrama. Solo ✅ Mi equipo y 🏢 Organigrama. Sin rutas ni turno.\n'
    || E'  if v_rol = ''lider'' then\n'
    || E'    return jsonb_build_object(''email'',v_email,''rol'',''lider'',''nombre'',v_nombre,\n'
    || E'      ''rutas'',''[]''::jsonb,''ids'',''[]''::jsonb,''tablas'',''[]''::jsonb,''grupos'',''[]''::jsonb);\n'
    || E'  end if;\n' || ancla);
  execute d;
end $do$;

-- Crear la cuenta: acepta el rol y SOLO administración lo crea.
do $do$
declare
  d text := pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure);
  par text[][] := array[
    array[$$'liquidaciones','gh_comunicaciones','nomina','taller') then$$, $$'liquidaciones','gh_comunicaciones','nomina','taller','lider') then$$],
    array[$$/liquidaciones/gh_comunicaciones/nomina/taller)'$$, $$/liquidaciones/gh_comunicaciones/nomina/taller/lider)'$$],
    array[$$'liquidaciones','gh_comunicaciones','nomina','taller') and not$$, $$'liquidaciones','gh_comunicaciones','nomina','taller','lider') and not$$]];
  i int;
begin
  if position($$'lider'$$ in d) > 0 then return; end if;   -- ya estaba
  for i in 1 .. array_length(par, 1) loop
    if (length(d) - length(replace(d, par[i][1], ''))) / length(par[i][1]) <> 1 then
      raise exception 'admin_crear_usuario cambió: no se encontró una sola vez «%»', par[i][1];
    end if;
    d := replace(d, par[i][1], par[i][2]);
  end loop;
  execute d;
end $do$;

-- @@ 3) El almacenamiento: no ve ni escribe nada (los soportes de los permisos van por org_permiso_soporte) -----------
drop policy if exists lider_sin_archivos on storage.objects;
create policy lider_sin_archivos on storage.objects as restrictive for all to authenticated
  using (not (select public.es_rol_lider())) with check (not (select public.es_rol_lider()));

-- @@ 4) (NO se aplica aquí) Cerrar las demás tablas ------------------------------------------------------------------
-- Igual que Taller (sql/274): muchas tablas las lee cualquier cuenta que inicie sesión. En TODAS las que tienen
-- «sin_vigilante» se crea UNA POR UNA, con lock_timeout corto y reintentos (scratchpad organi/aplicar_280.py):
--   drop policy if exists sin_lider on public.<tabla>;
--   create policy sin_lider on public.<tabla> as restrictive for all to authenticated
--     using (not (select public.es_rol_lider())) with check (not (select public.es_rol_lider()));
-- El líder no lee ninguna tabla directo: todo lo suyo va por funciones (org_estado, org_mi_equipo, org_ver,
-- org_permiso_soporte, vacaciones_decidir, permiso_decidir).
-- Para los demás roles la condición es verdadera y se evalúa una vez por consulta: no les cambia nada.
-- OJO: una tabla nueva con RLS no la recibe sola (lo mismo que sin_vigilante, sin_nomina y sin_taller): agregársela.

-- @@ 5) Comprobación (solo lee) --------------------------------------------------------------------------------------
select jsonb_build_object(
  'rol_en_la_lista', (select pg_get_constraintdef(c.oid) like '%lider%' from pg_constraint c
                       where c.conrelid = 'public.perfiles'::regclass and c.conname = 'perfiles_rol_check'),
  'horario', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
               and p.proname in ('en_horario', 'mi_acceso_horario') and pg_get_functiondef(p.oid) like '%''lider''%'),
  'contexto', (select pg_get_functiondef('public.mi_contexto()'::regprocedure) like '%''lider''%'),
  'crear_cuenta', (select pg_get_functiondef('public.admin_crear_usuario(text,text,text,text)'::regprocedure) like '%''lider''%'),
  'storage', (select count(*) from pg_policies where schemaname = 'storage' and policyname = 'lider_sin_archivos'),
  'para_anon', (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
                 and p.proname = 'es_rol_lider' and has_function_privilege('anon', p.oid, 'execute')),
  'tablas_con_sin_vigilante', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_vigilante'),
  'tablas_con_sin_lider', (select count(distinct tablename) from pg_policies where schemaname = 'public' and policyname = 'sin_lider'),
  'cuentas_de_lider', (select count(*) from public.perfiles where rol = 'lider')) as comprobacion;
