-- ============================================================================
-- 216_sonar_rechazos.sql
-- El MOTIVO por el que SONAR rechaza un despacho queda guardado en la base.
--
-- Por qué: el 27-28/11/2026 al móvil 8152 le reinstalaron su GPS (A3X0) y SONAR le rechazó TODOS los despachos
-- (5 PENDIENTE SONAR, decenas de reintentos). El Id de la app y el de SONAR coincidían, el equipo transmitía y
-- su configuración era igual a la de buses que sí salían. Lo único que decía por qué rechazaba era la
-- respuesta de SONAR, y esa respuesta solo se veía en la pantalla del despachador y en el correo del aviso:
-- en la base no quedaba nada que consultar.
--
-- Cómo: `notificar_error_despacho` (la que ya manda el correo) recibe el motivo y la respuesta de SONAR en cada
-- despacho fallido. Ahora, ANTES del correo, llama a `_sonar_rechazo_registrar`, que guarda una fila por intento
-- en `sonar_rechazos`. Así funciona en el momento para TODAS las versiones de la app que ya están en los
-- celulares (es del servidor), sin publicar nada.
--
-- `notificar_error_despacho` tiene la dirección del aviso escrita adentro y NO puede ir al repositorio (es
-- público): por eso no se reescribe aquí, se le inserta UNA línea leyendo su definición actual en la base.
--
-- Además: `notificar_error_despacho` la podía llamar cualquiera desde internet (anon). La app solo la usa con la
-- sesión abierta; se le quita a anon (regla de sql/123).
--
-- DESHACER (en este orden; si se borra la función nueva primero, el correo deja de salir):
--   1) quitar la línea `perform public._sonar_rechazo_registrar(p_payload);` de notificar_error_despacho
--      (mismo bloque `do` de abajo, con el replace al revés);
--   2) drop function public._sonar_rechazo_registrar(jsonb);  drop table public.sonar_rechazos;
-- ============================================================================
set lock_timeout = '8s';

create table if not exists public.sonar_rechazos (
  id          bigint generated always as identity primary key,
  creado_en   timestamptz not null default now(),
  uid         uuid,                 -- quién despachó (auth.uid)
  email       text,
  tabla       text,                 -- tabla del despacho (laureles, t_130, despachos, …)
  fila_id     text,                 -- id de la fila del despacho
  fecha       date,                 -- fecha del viaje
  hora        text,                 -- hora del viaje
  movil       text,
  mid         text,                 -- GPS con el que se intentó (mId de SONAR)
  itinerario  text,                 -- itinerario de SONAR (It_id)
  ruta        text,
  motivo      text not null,        -- lo que dijo SONAR (description) o el error
  http_status int,
  respuesta   text                  -- respuesta de SONAR, recortada
);
comment on table public.sonar_rechazos is
  'Un renglón por cada despacho que SONAR rechazó, con su motivo (sql/216). Lo escribe notificar_error_despacho.';

create index if not exists sonar_rech_fila_idx on public.sonar_rechazos (tabla, fila_id, creado_en desc);
create index if not exists sonar_rech_uid_idx  on public.sonar_rechazos (uid, creado_en desc);
create index if not exists sonar_rech_mid_idx  on public.sonar_rechazos (mid, creado_en desc);

alter table public.sonar_rechazos enable row level security;
revoke all on public.sonar_rechazos from public, anon, authenticated;
grant select on public.sonar_rechazos to authenticated;   -- se escribe SOLO por la función de abajo

drop policy if exists sonar_rech_sel on public.sonar_rechazos;
create policy sonar_rech_sel on public.sonar_rechazos for select to authenticated
  using ((select public.es_admin()) or (select public.es_auditor()) or uid = (select auth.uid()));

-- Guarda el rechazo. NUNCA lanza (si algo falla, el correo sale igual) y no deja llenar el registro:
-- sin sesión no guarda, y como mucho 200 por persona por hora.
create or replace function public._sonar_rechazo_registrar(p jsonb)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_tabla text; v_fecha date; v_http int;
begin
  if v_uid is null or p is null or jsonb_typeof(p) <> 'object' then return; end if;
  if (select count(*) from public.sonar_rechazos r
       where r.uid = v_uid and r.creado_en > now() - interval '1 hour') >= 200 then
    return;
  end if;
  v_tabla := left(nullif(btrim(p->>'tabla'), ''), 40);
  if v_tabla !~ '^[a-z0-9_]+$' then v_tabla := null; end if;
  begin
    if p->>'fecha' ~ '^\d{4}-\d{2}-\d{2}' then v_fecha := left(p->>'fecha', 10)::date; end if;
  exception when others then v_fecha := null;
  end;
  if p->>'http_status' ~ '^\d{1,3}$' then v_http := (p->>'http_status')::int; end if;

  insert into public.sonar_rechazos (uid, email, tabla, fila_id, fecha, hora, movil, mid, itinerario, ruta,
                                     motivo, http_status, respuesta)
  values (v_uid, left(auth.jwt()->>'email', 120), v_tabla,
          left(nullif(btrim(p->>'despacho_id'), ''), 80), v_fecha,
          left(nullif(btrim(p->>'hora'), ''), 8),
          left(nullif(btrim(p->>'movil'), ''), 60),
          left(nullif(btrim(p->>'mid'), ''), 20),
          left(nullif(btrim(p->>'itinerario'), ''), 20),
          left(nullif(btrim(p->>'ruta'), ''), 60),
          left(coalesce(nullif(btrim(p->>'motivo'), ''),
                        substring(p->>'respuesta' from '<description>([^<]*)</description>'),
                        'SONAR no confirmó el despacho'), 500),
          v_http,
          left(nullif(p->>'respuesta', ''), 2000));
exception when others then
  null;
end $function$;

revoke execute on function public._sonar_rechazo_registrar(jsonb) from public, anon, authenticated;

-- Una sola línea nueva en notificar_error_despacho, sin sacar su definición de la base.
do $do$
declare
  d text; n int;
  ancla constant text := E'\nbegin\n  v_html := concat(';
begin
  d := pg_get_functiondef('public.notificar_error_despacho(jsonb)'::regprocedure);
  if position('_sonar_rechazo_registrar' in d) > 0 then
    raise notice 'notificar_error_despacho ya guarda el rechazo: no se toca';
    return;
  end if;
  n := (length(d) - length(replace(d, ancla, ''))) / length(ancla);
  if n <> 1 then
    raise exception 'notificar_error_despacho cambió: el ancla aparece % veces (se esperaba 1). No se aplica.', n;
  end if;
  d := replace(d, ancla, E'\nbegin\n  -- sql/216: el motivo del rechazo queda en la base (antes solo iba en el correo)\n'
                         || E'  perform public._sonar_rechazo_registrar(p_payload);\n  v_html := concat(');
  execute d;
end $do$;

revoke execute on function public.notificar_error_despacho(jsonb) from public, anon;
grant execute on function public.notificar_error_despacho(jsonb) to authenticated;
