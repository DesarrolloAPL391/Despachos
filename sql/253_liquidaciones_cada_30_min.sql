-- 253: la hoja de LIQUIDACIONES se trae también DE DÍA, cada 30 minutos de 9:00 a 15:00 (hora Colombia), todos los días
-- (17/12/2026).
--
-- Pedido del usuario (17/12): la liquidación ya estaba montada en la hoja, pero «Mis consignaciones» no mostraba el día, y
-- un conductor no podía entrar con su cédula y el bus que manejó («no está refrescada la base»). Causa: la hoja solo se
-- traía a las 5:40 y a las 6:10 (sql/138-140), y la liquidación del día anterior se monta en la mañana, después de esa hora:
-- lo nuevo no entraba hasta el día siguiente. «Mis consignaciones» deja entrar con la cédula y un bus que aparezca en SUS
-- liquidaciones (_colilla_quien): si el día con ese bus todavía no está en la base, dice que no coinciden.
--
-- Cómo: los mismos dos pasos de siempre (pg_net es asíncrono, Google tarda más de dos minutos en armar el CSV):
-- 1) liquidaciones_pedir() lanza la descarga a las 9:00, 9:30, ... 14:30 y 15:00 (UTC 14:00 a 20:00).
-- 2) liq-procesar, que ya corría cada 5 min de 5:00 a 6:55, corre también cada 5 min de 9:00 a 15:55. Si no hay descarga
--    nueva responde «ya se había procesado» en milisegundos; si la hay, la carga (solo escribe las filas que cambian).
-- Lo de la madrugada (5:40 y 6:10) sigue igual.
-- Deshacer: select cron.unschedule('liq-pedir-dia'); select cron.unschedule('liq-pedir-dia-15h');
--           select cron.alter_job((select jobid from cron.job where jobname = 'liq-procesar'), schedule => '*/5 10-11 * * *');

select cron.schedule('liq-pedir-dia', '0,30 14-19 * * *', 'select public.liquidaciones_pedir()');
select cron.schedule('liq-pedir-dia-15h', '0 20 * * *', 'select public.liquidaciones_pedir()');
select cron.alter_job((select jobid from cron.job where jobname = 'liq-procesar'), schedule => '*/5 10-11,14-20 * * *');
