-- =====================================================================================
-- ROLLBACK de Tanda CD (supabase_migration_tanda_cd_cambio_dni.sql).
-- NO SE CORRIÓ (la Tanda CD está aplicada desde el 03/12/2026 y la prueba dio 28 OK, 0 FALLA,
-- 1 SALTEADO). ESTAMOS EN PRODUCCIÓN. Solo si algo se rompe con el cambio de DNI.
--
-- Antes de correrlo:
--   1) Volver el panel al commit anterior (Seba vuelve a ver "Este socio ya tiene cuenta...").
--   2) Borrar la Edge Function:  supabase functions delete admin-cambiar-dni
--   (Si quedara la Edge Function sin este SQL revertido, no pasa nada grave: sin las funciones
--   nuevas falla en el chequeo, antes de tocar el login.)
--
-- Qué hace:
--   - handle_socio_dni_upsert vuelve a la definición de antes (la del respaldo, sin la línea
--     "si ya hay una cuenta con este DNI, no se pide otra").
--   - Borra cambio_dni_chequear y cambio_dni_aplicar.
--   - validar_dni_socio (DNI-C) no se tocó en la tanda y no se toca acá.
--   - Ningún dato se modifica. Los DNIs que ya se cambiaron quedan cambiados (ficha, cuenta y
--     login coherentes entre sí); el rollback no los vuelve atrás.
--   - El respaldo queda guardado. Para volver a aplicar la migración, antes hay que renombrar
--     respaldo.tanda_cd_funciones (la guarda G5 de la migración lo exige).
--
-- Guardas (si alguna falla, no se hace nada):
--   G1) Existe el respaldo con las tres funciones y la definición de antes.
--   G2) Hoy las tres son las que dejó la migración (huella y permisos del respaldo). Si alguien
--       las cambió después, no se pisa nada.
--   G3) Ningún trigger usa las funciones nuevas.
--   DESPUÉS:
--   G4) handle_socio_dni_upsert es exactamente la de antes (huella y permisos); no quedan las
--       funciones nuevas.
--   G5) validar_dni_socio, los triggers de socios y todas las demás funciones de la base,
--       iguales.
-- =====================================================================================

begin;

create temp table _rb_antes on commit drop as
select
  (select md5(regexp_replace(pg_get_functiondef(to_regprocedure('public.validar_dni_socio()')), '\s+', '', 'g'))) as validar,
  (select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|' || t.tgfoid::text,
                                  ';' order by t.tgname), '-'))
   from pg_trigger t
   where t.tgrelid = 'public.socios'::regclass and not t.tgisinternal) as triggers_socios,
  (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                         ';' order by p.oid))
   from pg_proc p
   where p.oid is distinct from to_regprocedure('public.handle_socio_dni_upsert()')::oid
     and p.proname not in ('cambio_dni_chequear', 'cambio_dni_aplicar')
     and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) as otras;

do $rollback$
declare
  r record;
  v_mal text;
begin
  -- G1
  if to_regclass('respaldo.tanda_cd_funciones') is null then
    raise exception 'Rollback Tanda CD: no existe respaldo.tanda_cd_funciones. No se hizo nada.';
  end if;
  if (select count(*) from respaldo.tanda_cd_funciones
      where funcion in ('public.handle_socio_dni_upsert()',
                        'public.cambio_dni_chequear(uuid, bigint, text)',
                        'public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)')
        and huella_nueva is not null and permisos_despues is not null) <> 3
     or not exists (select 1 from respaldo.tanda_cd_funciones
                    where funcion = 'public.handle_socio_dni_upsert()'
                      and definicion_antes is not null and huella_antes is not null and permisos_antes is not null) then
    raise exception 'Rollback Tanda CD: el respaldo no tiene las tres funciones completas. No se hizo nada.';
  end if;

  -- G2
  for r in select * from respaldo.tanda_cd_funciones loop
    if to_regprocedure(r.funcion) is null
       or md5(pg_get_functiondef(to_regprocedure(r.funcion))) <> r.huella_nueva
       or (select coalesce(p.proacl::text, 'NULL') from pg_proc p where p.oid = to_regprocedure(r.funcion)) <> r.permisos_despues then
      raise exception 'Rollback Tanda CD: % no existe o no es la que dejó la migración (definición o permisos). No se hizo nada.', r.funcion;
    end if;
  end loop;

  -- G3
  select string_agg(t.tgrelid::regclass::text || '.' || t.tgname, ', ') into v_mal
  from pg_trigger t
  where t.tgfoid in (to_regprocedure('public.cambio_dni_chequear(uuid, bigint, text)'),
                     to_regprocedure('public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)'));
  if v_mal is not null then
    raise exception 'Rollback Tanda CD: hay triggers que usan las funciones nuevas: %. No se hizo nada.', v_mal;
  end if;

  -- Volver.
  execute (select definicion_antes from respaldo.tanda_cd_funciones where funcion = 'public.handle_socio_dni_upsert()');
  drop function public.cambio_dni_chequear(uuid, bigint, text);
  drop function public.cambio_dni_aplicar(uuid, bigint, uuid, text, text);

  -- G4
  select * into r from respaldo.tanda_cd_funciones where funcion = 'public.handle_socio_dni_upsert()';
  if md5(pg_get_functiondef(to_regprocedure('public.handle_socio_dni_upsert()'))) <> r.huella_antes
     or (select coalesce(p.proacl::text, 'NULL') from pg_proc p
         where p.oid = to_regprocedure('public.handle_socio_dni_upsert()')) <> r.permisos_antes then
    raise exception 'Rollback Tanda CD: handle_socio_dni_upsert no quedó igual a la de antes. Se deshace todo.';
  end if;
  if exists (select 1 from pg_proc p
             where p.pronamespace = 'public'::regnamespace and p.proname in ('cambio_dni_chequear', 'cambio_dni_aplicar')) then
    raise exception 'Rollback Tanda CD: quedó alguna de las funciones nuevas. Se deshace todo.';
  end if;

  raise notice 'Rollback Tanda CD aplicado: handle_socio_dni_upsert como antes, sin cambio_dni_chequear ni cambio_dni_aplicar. El DNI de un socio con cuenta vuelve a no poder cambiarse desde el panel.';
end;
$rollback$;

-- G5
do $despues$
declare
  a record;
begin
  select * into a from _rb_antes;
  if md5(regexp_replace(pg_get_functiondef(to_regprocedure('public.validar_dni_socio()')), '\s+', '', 'g')) <> a.validar then
    raise exception 'Rollback Tanda CD: cambió validar_dni_socio. Se deshace todo.';
  end if;
  if (select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|' || t.tgfoid::text,
                                     ';' order by t.tgname), '-'))
      from pg_trigger t
      where t.tgrelid = 'public.socios'::regclass and not t.tgisinternal) <> a.triggers_socios then
    raise exception 'Rollback Tanda CD: cambiaron los triggers de socios. Se deshace todo.';
  end if;
  if (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                            ';' order by p.oid))
      from pg_proc p
      where p.oid is distinct from to_regprocedure('public.handle_socio_dni_upsert()')::oid
        and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) <> a.otras then
    raise exception 'Rollback Tanda CD: cambió alguna otra función de la base. Se deshace todo.';
  end if;
end;
$despues$;

commit;
