-- 177: el VIGILANTE (portería, sql/176) no lee ni escribe ninguna tabla directo.
--
-- Probado el 09/11/2026 con el rol real (set role authenticated): una cuenta de vigilante, sin rutas
-- ni tablas, igual veía 24 tablas abiertas a cualquier autenticado —conductores_sonar con cédula y
-- celular, parque_automotor con los datos del dueño, horarios y correos de despachadores, auditores…—
-- y podía crear filas en el Resumen por fuera de la pantalla. El vigilante trabaja SOLO con las
-- funciones de sql/176 (security definer), así que en TODAS las tablas con RLS se le cierra el acceso
-- con una política RESTRICTIVE. Para los demás roles la condición siempre es verdadera y se evalúa una
-- vez por consulta (envuelta en select, ver sql/56): no les cambia nada.
--
-- OJO AL APLICAR: crear una política toma un candado EXCLUSIVO de la tabla. Este bloque en UNA sola
-- transacción toma el de las 138 tablas a la vez y se cruza con la app en uso (en la prueba del 09/11
-- dio "deadlock detected"). Por eso se aplica TABLA POR TABLA, cada una en su propia transacción y con
-- lock_timeout corto, reintentando las que no alcancen el candado (scratchpad/aplicar_176.py).
-- Una tabla nueva con RLS no la recibe sola: volver a correrlo para esa tabla.
--
-- Por cada tabla:
--   set lock_timeout = '3s';
--   drop policy if exists sin_vigilante on public.<tabla>;
--   create policy sin_vigilante on public.<tabla> as restrictive for all to authenticated
--     using (not (select public.es_vigilante())) with check (not (select public.es_vigilante()));
--
-- Equivalente en un bloque (SOLO para una base sin uso, p. ej. una copia de pruebas):
do $$
declare t record;
begin
  for t in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity loop
    execute format('drop policy if exists sin_vigilante on public.%I', t.relname);
    execute format('create policy sin_vigilante on public.%I as restrictive for all to authenticated '
                   'using (not (select public.es_vigilante())) with check (not (select public.es_vigilante()))', t.relname);
  end loop;
end $$;

-- Queda abierta, sin RLS, recuperacion_despachos (cualquier autenticado la lee). No se toca aquí:
-- es de antes y la usan otros roles. Ver con el usuario.
