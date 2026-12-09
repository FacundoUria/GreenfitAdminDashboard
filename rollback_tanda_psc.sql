-- =====================================================================================
-- ROLLBACK de supabase_migration_tanda_psc_pendientes_cubiertos.sql. NO SE CORRIÓ.
-- La migración se corrió en producción el 09/12/2026, prueba 22/22 OK: este rollback no hizo falta.
--
-- admin_socios_pendientes_de_cargar() vuelve EXACTAMENTE a la definición que guardó la
-- migración en respaldo.psc_funciones (la de Pendientes-UP). OJO: con esto vuelven los falsos
-- positivos tipo Leo Ortiz (socio con lo de su ficha ya cargado, pero creado antes del día del
-- último pago).
-- Se borra solo respaldo.psc_funciones; el esquema respaldo y lo demás quedan.
--
-- Solo una función: ningún UPDATE/DELETE/INSERT sobre datos.
--
-- Guardas (si alguna falla, no se aplica nada):
--   1) ANTES: existe el respaldo con 1 fila y la función sigue con la huella que dejó la
--      migración (si alguien la cambió después, frena).
--   2) DESPUÉS: huella EXACTA = la de antes de la migración, y sin espacios = la de
--      Pendientes-UP (8cda04917dba702ca97fcf3b917a4614); permisos y atributos iguales.
-- =====================================================================================

begin;

set local lock_timeout = '5s';

do $guarda$
declare
  b record;
begin
  if to_regclass('respaldo.psc_funciones') is null then
    raise exception 'Rollback PSC: no existe respaldo.psc_funciones (¿no se aplicó?). No se aplicó nada.';
  end if;
  if (select count(*) from respaldo.psc_funciones) <> 1 then
    raise exception 'Rollback PSC: el respaldo no tiene exactamente 1 fila. No se aplicó nada.';
  end if;
  select * into b from respaldo.psc_funciones;
  if to_regprocedure(b.funcion) is null
     or md5(regexp_replace(pg_get_functiondef(to_regprocedure(b.funcion)), '\s+', '', 'g')) <> b.huella_nueva_sin_espacios then
    raise exception 'Rollback PSC: la función ya no es la que dejó la migración (o no existe). No se aplicó nada.';
  end if;
end;
$guarda$;

do $restaurar$
begin
  execute (select definicion_antes from respaldo.psc_funciones);
end;
$restaurar$;

do $verifica$
declare
  b record;
  p record;
begin
  select * into b from respaldo.psc_funciones;
  select * into p from pg_proc where oid = to_regprocedure(b.funcion);

  if md5(pg_get_functiondef(p.oid)) <> b.huella_antes then
    raise exception 'Rollback PSC: la función no volvió exacta a la versión de antes. No se aplicó nada.';
  end if;
  if md5(regexp_replace(pg_get_functiondef(p.oid), '\s+', '', 'g')) <> '8cda04917dba702ca97fcf3b917a4614' then
    raise exception 'Rollback PSC: la función no quedó con la huella de Pendientes-UP. No se aplicó nada.';
  end if;
  if coalesce(p.proacl::text, '(por defecto)') <> b.permisos
     or p.prosecdef <> b.security_definer
     or p.provolatile <> b.volatilidad
     or coalesce(array_to_string(p.proconfig, ','), '') <> b.config then
    raise exception 'Rollback PSC: cambiaron permisos o atributos. No se aplicó nada.';
  end if;

  raise notice 'Rollback PSC aplicado: admin_socios_pendientes_de_cargar con su huella exacta de antes (%).', b.huella_antes;
end;
$verifica$;

drop table respaldo.psc_funciones;

commit;
