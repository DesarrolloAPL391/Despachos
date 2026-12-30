-- sql/302 · 29/12/2026 · Aviso de obligatoria respuesta al rol taller: el kilometraje del preoperacional ya llega solo desde SONAR (sql/301)
-- Pedido: «cuando ingresen los que tengan el rol taller, en ese tema del taller, puedan ver por medio de un alert que eso ya
-- está funcionando. Eso es supremamente importante.»
--  · Solo para el rol taller (jefe de mantenimiento): en 🔧 Casos del taller cada incidencia del preoperacional dice el kilometraje.
--  · Sale al entrar o al recargar la app, del 29/12/2026 al 12/01/2027, y no se cierra sin marcar la casilla y aceptar.
--    Quién aceptó y quién falta: ⚙️ Administración → 📢 Avisos al personal.
--  · Solo inserta el aviso (codigo único, on conflict do update): reejecutarlo no lo duplica ni borra los acuses.
set lock_timeout = '5s';

insert into public.avisos (codigo, icono, titulo, cuerpo, puntos, confirmacion, boton, roles, desde, hasta, activo, creado_por)
values (
  'KM-SONAR-PREOP-2026-12',
  '🛰️',
  'El kilometraje del preoperacional ya llega solo desde SONAR',
  'Desde el 30 de diciembre de 2026, en la inspección preoperacional el conductor ya no escribe el kilometraje: '
  || 'se toma automáticamente del odómetro del GPS de cada bus en SONAR.',
  jsonb_build_array(
    '🔧 Dónde lo ven: en Casos del taller, cada incidencia del preoperacional trae el kilometraje al lado de la fecha y el conductor.',
    '🕑 SONAR se consulta todos los días en la madrugada (2:00 a. m.) y al mediodía (11:00 a. m.), y otra vez un minuto después de enviada cada preoperacional, para que quede el kilometraje de ese momento.',
    '📏 Es el odómetro del GPS en SONAR, no el del tablero del bus: los dos pueden ser distintos. Si se necesita que coincida con el tablero, se calibra en SONAR con el proveedor.',
    '✍️ Si un bus no tiene lectura de SONAR de los últimos 3 días, al conductor le sale la casilla para escribirlo él mismo (opcional), como antes.',
    '⚠️ Si ven un kilometraje que no cuadra con el bus, avísenle a administración para revisar el GPS de ese bus en SONAR.'
  ),
  'Entendí que el kilometraje del preoperacional ahora llega automáticamente desde SONAR.',
  'Entendido',
  array['taller'],
  date '2026-12-29',
  date '2027-01-12',
  true,
  'sql/302'
)
on conflict (codigo) do update set
  icono = excluded.icono, titulo = excluded.titulo, cuerpo = excluded.cuerpo, puntos = excluded.puntos,
  confirmacion = excluded.confirmacion, boton = excluded.boton, roles = excluded.roles,
  desde = excluded.desde, hasta = excluded.hasta, activo = excluded.activo;

-- comprobación (solo conteos)
select a.id, a.codigo, a.activo, a.desde, a.hasta,
  (select count(1) from public.perfiles p where p.activo and public._aviso_para(a.roles, p.rol, p.email)) as destinatarios,
  (select count(1) from public.aviso_acuses x where x.aviso_id = a.id) as acuses
from public.avisos a where a.codigo = 'KM-SONAR-PREOP-2026-12';
