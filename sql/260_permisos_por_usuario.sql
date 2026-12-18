-- =====================================================================
-- 260 · Permisos por usuario en 👤 Usuarios: Ver y Descargar Excel (18/12/2026)
-- =====================================================================
-- Pedido: un usuario de operaciones pide acceso a las tablas y los despachos. «Que en el
-- mismo módulo de administración de usuarios se pueda habilitar ver, descargar… para que el
-- ERP sea más dinámico». Decisiones del usuario (18/12):
--   · por USUARIO (con «Copiar permisos de…» en la pantalla), no por plantillas;
--   · casillas: VER y DESCARGAR EXCEL (nada de crear, editar, borrar ni verificar);
--   · nadie despacha ni cancela por tener permiso: escribir sigue igual que hoy;
--   · primera entrega: Despachos, Auditoría SONAR, Resumen y las tablas de puesto.
--
-- Qué hace:
--   · perfil_permisos (perfil, tabla, ver, descargar, quién y cuándo lo dio).
--   · tiene_permiso(tabla, acción): la usa la RLS.
--   · Política de LECTURA perm_ver en las 12 tablas: quien tenga «ver» lee TODAS las filas.
--     Solo se agrega una política de select: insertar, editar y borrar no cambian.
--     Las restricciones que ya existen siguen mandando (son restrictivas): sesión única
--     (require_sesion_vigente) y el turno del despachador (require_en_horario; operaciones,
--     seguridad vial, auditores y coordinador ya están por fuera del turno).
--   · setup_tabla_puesto: una tabla de puesto NUEVA también queda con perm_ver.
--   · permisos_listar() y permisos_guardar(email, filas): solo el administrador.
--     Se le dan permisos solo a despachador (incluye operaciones y seguridad vial), auditor,
--     coordinador, gestion_humana y gh_comunicaciones. El administrador ya ve todo; afiliado,
--     vigilante y liquidaciones tienen su propia app.
--
-- Se aplica por bloques: el bloque 1 de una vez y luego UNA tabla por petición (lock_timeout).
-- Deshacer: drop policy perm_ver en las 12 tablas; drop table perfil_permisos; drop de las 3
-- funciones; setup_tabla_puesto sin las 2 líneas de perm_ver.
-- =====================================================================

-- ===================== BLOQUE 1: tabla, funciones =====================
set lock_timeout = '4s';

create table if not exists public.perfil_permisos (
  perfil_id   uuid not null references public.perfiles(id) on delete cascade,
  tabla       text not null,
  ver         boolean not null default true,
  descargar   boolean not null default false,
  otorgado_por text,
  otorgado_en timestamptz not null default now(),
  primary key (perfil_id, tabla),
  constraint perfil_permisos_descargar_con_ver check (not descargar or ver)
);
alter table public.perfil_permisos enable row level security;
-- Supabase le da TODO a authenticated en las tablas nuevas: se deja solo leer
-- (los permisos se guardan únicamente con permisos_guardar, que es del admin).
revoke all on public.perfil_permisos from public, anon, authenticated;
grant select on public.perfil_permisos to authenticated;

drop policy if exists pperm_admin on public.perfil_permisos;
create policy pperm_admin on public.perfil_permisos for select to authenticated
  using ((select public.es_admin()));
drop policy if exists pperm_propio on public.perfil_permisos;
create policy pperm_propio on public.perfil_permisos for select to authenticated
  using (perfil_id = (select auth.uid()));
drop policy if exists sin_liquidaciones on public.perfil_permisos;
create policy sin_liquidaciones on public.perfil_permisos as restrictive for all to authenticated
  using (not (select public.es_liquidaciones()));
drop policy if exists sin_vigilante on public.perfil_permisos;
create policy sin_vigilante on public.perfil_permisos as restrictive for all to authenticated
  using (not (select public.es_vigilante()));

-- ¿La cuenta que entra tiene ese permiso sobre esa tabla? (cuenta activa; descargar exige ver)
create or replace function public.tiene_permiso(p_tabla text, p_accion text default 'ver')
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
      from public.perfil_permisos pp
      join public.perfiles p on p.id = pp.perfil_id and p.activo
     where pp.perfil_id = auth.uid()
       and pp.tabla = p_tabla
       and case lower(coalesce(p_accion, 'ver'))
             when 'ver' then pp.ver
             when 'descargar' then pp.ver and pp.descargar
             else false end);
$$;
revoke all on function public.tiene_permiso(text, text) from public, anon;
grant execute on function public.tiene_permiso(text, text) to authenticated, service_role;

-- Las tablas que se pueden prestar (primera entrega)
create or replace function public._permisos_tablas()
returns text[]
language sql
stable
security definer
set search_path = public
as $$
  select array['despachos', 'despachos_sonar', 'resumen']
      || coalesce((select array_agg(t.tabla order by t.tabla) from public.tablas_despacho t where t.activo), '{}');
$$;
revoke all on function public._permisos_tablas() from public, anon, authenticated;

-- Todos los permisos dados, con el correo de cada cuenta (para la pantalla 👤 Usuarios)
create or replace function public.permisos_listar()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;
  return jsonb_build_object('ok', true,
    'tablas', to_jsonb(public._permisos_tablas()),
    'permisos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'email', lower(p.email), 'rol', p.rol, 'tabla', pp.tabla, 'ver', pp.ver,
               'descargar', pp.descargar, 'otorgado_por', pp.otorgado_por, 'otorgado_en', pp.otorgado_en)
             order by lower(p.email), pp.tabla)
        from public.perfil_permisos pp
        join public.perfiles p on p.id = pp.perfil_id), '[]'::jsonb));
end $$;
revoke all on function public.permisos_listar() from public, anon;
grant execute on function public.permisos_listar() to authenticated, service_role;

-- Reemplaza TODOS los permisos de una cuenta por los que llegan.
-- p_filas = [{tabla, ver, descargar}]; descargar sin ver se guarda como ver + descargar.
create or replace function public.permisos_guardar(p_email text, p_filas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_p record;
  v_validas text[] := public._permisos_tablas();
  v_malas text;
  v_n int := 0;
begin
  if not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;
  select id, rol, activo into v_p from public.perfiles
   where lower(btrim(email)) = lower(btrim(coalesce(p_email, ''))) limit 1;
  if v_p.id is null then
    return jsonb_build_object('ok', false, 'error', 'No existe una cuenta con ese correo.');
  end if;
  if v_p.rol not in ('despachador', 'auditor', 'coordinador', 'gestion_humana', 'gh_comunicaciones') then
    return jsonb_build_object('ok', false, 'error', case v_p.rol
      when 'admin' then 'El administrador ya ve todo: no necesita permisos.'
      else 'A este rol no se le dan permisos de tablas (tiene su propia pantalla).' end);
  end if;
  if p_filas is null or jsonb_typeof(p_filas) <> 'array' then
    return jsonb_build_object('ok', false, 'error', 'No llegaron los permisos.');
  end if;
  select string_agg(distinct f->>'tabla', ', ') into v_malas
    from jsonb_array_elements(p_filas) f
   where coalesce(f->>'tabla', '') <> '' and not ((f->>'tabla') = any(v_validas));
  if v_malas is not null then
    return jsonb_build_object('ok', false, 'error', 'Esas tablas no se pueden prestar: ' || v_malas);
  end if;

  delete from public.perfil_permisos where perfil_id = v_p.id;
  insert into public.perfil_permisos (perfil_id, tabla, ver, descargar, otorgado_por)
  select v_p.id, x.tabla, true, bool_or(x.descargar), lower(coalesce(auth.email(), 'admin'))
    from (select f->>'tabla' as tabla,
                 coalesce((f->>'ver')::boolean, false) as ver,
                 coalesce((f->>'descargar')::boolean, false) as descargar
            from jsonb_array_elements(p_filas) f) x
   where x.tabla = any(v_validas) and (x.ver or x.descargar)
   group by x.tabla;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'guardados', v_n, 'activo', v_p.activo);
end $$;
revoke all on function public.permisos_guardar(text, jsonb) from public, anon;
grant execute on function public.permisos_guardar(text, jsonb) to authenticated, service_role;

-- Una tabla de puesto NUEVA también queda con la lectura por permiso
do $do$
declare
  v_def text := pg_get_functiondef('public.setup_tabla_puesto'::regproc);
  v_old text := $o$execute format('grant all on public.%I to authenticated', p_tabla);$o$;
  v_new text := $n$execute format('drop policy if exists perm_ver on public.%I', p_tabla);
  execute format('create policy perm_ver on public.%I for select to authenticated using ((select public.tiene_permiso(%L, %L)))', p_tabla, p_tabla, 'ver');
  execute format('grant all on public.%I to authenticated', p_tabla);$n$;
begin
  if position('perm_ver' in v_def) > 0 then
    raise notice 'setup_tabla_puesto ya tiene perm_ver';
  elsif (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'setup_tabla_puesto: el renglón del grant no aparece exactamente 1 vez';
  else
    execute replace(v_def, v_old, v_new);
  end if;
end $do$;

reset lock_timeout;

-- ===================== BLOQUE 2: lectura por permiso, UNA tabla por petición =====================
-- (cada renglón se manda solo, con set lock_timeout = '4s'; si se vence, se reintenta)
-- drop policy if exists perm_ver on public.despachos;       create policy perm_ver on public.despachos       for select to authenticated using ((select public.tiene_permiso('despachos', 'ver')));
-- drop policy if exists perm_ver on public.despachos_sonar; create policy perm_ver on public.despachos_sonar for select to authenticated using ((select public.tiene_permiso('despachos_sonar', 'ver')));
-- drop policy if exists perm_ver on public.resumen;         create policy perm_ver on public.resumen         for select to authenticated using ((select public.tiene_permiso('resumen', 'ver')));
-- y una por cada tabla de puesto activa (laureles, t_130, t_132a, t_133_133d, t_135_sab, t_136ii,
-- t_193, t_287, t_313): create policy perm_ver on public.<tabla> for select to authenticated
--   using ((select public.tiene_permiso('<tabla>', 'ver')));
