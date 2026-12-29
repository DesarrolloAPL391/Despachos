-- sql/300 · 29/12/2026 · Aviso de obligatoria respuesta: ya está el 🔳 código QR personal en el Perfil (v452)
-- Pedido: «Hazle saber por medio de una notificación, algo que le permita darle aceptar a gestión humana y a la de los
-- comunicados, los que tengan que ver con el perfil demográfico, que ya se cuenta con el código QR».
--  · Para los roles gestion_humana y gh_comunicaciones (quienes manejan el Perfil sociodemográfico) y nomina (lo ve en
--    solo lectura; agregado el mismo 29/12 a pedido: «incluye a nómina»).
--  · Sale al entrar o al recargar la app, del 29/12/2026 al 12/01/2027, y no se cierra sin marcar la casilla y aceptar.
--    Quién aceptó y quién falta: ⚙️ Administración → 📢 Avisos al personal.
--  · Solo inserta el aviso (codigo único, on conflict do update): reejecutarlo no lo duplica ni borra los acuses.
set lock_timeout = '5s';

insert into public.avisos (codigo, icono, titulo, cuerpo, puntos, confirmacion, boton, roles, desde, hasta, activo, creado_por)
values (
  'QR-PERFIL-2026-12',
  '🔳',
  'Ya está el código QR personal de cada persona',
  'En 👥 Perfil sociodemográfico, cada persona, conductor o administrativo, ya tiene su código QR personal. '
  || 'El código lleva el nombre tal como está en la ficha.',
  jsonb_build_array(
    '🔳 Para verlo: abran la ficha de la persona y toquen «🔳 Ver código QR». En la lista del Perfil también está el botón 🔳 en cada fila.',
    '⬇️ Con «Descargar PNG» se baja la imagen con el logo, el nombre, el tipo y el código QR, lista para imprimir o enviar.',
    '📌 Es fijo: no cambia ni vence. Solo cambia si se corrige el nombre en la ficha; por eso, antes de imprimirlo, revisen que el nombre esté bien escrito.',
    '🪪 En los conductores es el mismo código del carnet: lo leen el despacho, la portería y el taller.',
    '✅ Las personas que se registren desde hoy también lo tienen apenas se guardan en el Perfil.'
  ),
  'Entendí dónde ver y descargar el código QR personal de cada persona.',
  'Entendido',
  array['gestion_humana', 'gh_comunicaciones', 'nomina'],
  date '2026-12-29',
  date '2027-01-12',
  true,
  'sql/300'
)
on conflict (codigo) do update set
  icono = excluded.icono, titulo = excluded.titulo, cuerpo = excluded.cuerpo, puntos = excluded.puntos,
  confirmacion = excluded.confirmacion, boton = excluded.boton, roles = excluded.roles,
  desde = excluded.desde, hasta = excluded.hasta, activo = excluded.activo;

-- comprobación (solo conteos)
select a.id, a.codigo, a.activo, a.desde, a.hasta,
  (select count(1) from public.perfiles p where p.activo and public._aviso_para(a.roles, p.rol, p.email)) as destinatarios,
  (select count(1) from public.aviso_acuses x where x.aviso_id = a.id) as acuses
from public.avisos a where a.codigo = 'QR-PERFIL-2026-12';
