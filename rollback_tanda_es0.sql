-- =====================================================================================
-- ROLLBACK de Tanda ES-0 (supabase_migration_tanda_es0_franjas.sql).
-- La migración se corrió en producción el 04/12/2026 (prueba: 19 OK, 0 FALLA, 0 SALTEADO).
-- ESTE ROLLBACK NO SE CORRIÓ. ESTAMOS EN PRODUCCIÓN. Antes de correrlo, volvé el panel a la versión
-- anterior (el panel nuevo usa admin_guardar_disciplina: sin ella, Guardar en Disciplinas falla).
--
-- Dos partes, cada una en su propia transacción:
--   PARTE A (siempre): borra admin_guardar_disciplina. La FK queda en RESTRICT (es el estado
--           seguro: la base no borra reservas en cadena).
--   PARTE B (solo si RESTRICT rompió algo): vuelve bookings_class_id_fkey a ON DELETE CASCADE,
--           exactamente como estaba. OJO: reabre el agujero (borrar una clase vuelve a llevarse
--           sus reservas). Para correrla, cambiá false por true en "volver_fk" acá abajo.
--
-- Lo que hizo Seba con la función mientras estuvo (franjas sacadas, reservas canceladas con su
-- crédito devuelto) NO se deshace: fueron decisiones suyas, quedan como están. Con el panel
-- viejo, una disciplina con una franja sacada muestra esa franja sin días y no deja guardar
-- hasta quitarla (lo mismo que pasa hoy con la "Kick").
--
-- Guardas (si alguna falla, esa parte no hace nada):
--   A1) Existe el respaldo con la función.
--   A2) Hoy la función es la que dejó la migración (huella del respaldo).
--   A3) DESPUÉS: no quedó la función; la FK y todas las demás funciones, iguales.
--   B1) El respaldo tiene la FK de antes y la de después.
--   B2) Hoy la FK es la que dejó la migración (RESTRICT, huella del respaldo).
--   B3) DESPUÉS: la FK quedó idéntica a la de antes (huella del respaldo); las demás FK de
--       classes, bookings y disciplines, iguales.
-- =====================================================================================

drop table if exists pg_temp._rb_opciones;
create temp table _rb_opciones as
select false as volver_fk;   -- PARTE B: cambiar a true solo si hay que volver la FK a CASCADE.

-- Estado de la FK, en texto: la MISMA expresión que la migración (pg_temp.es0_fk).
drop function if exists pg_temp.rb_es0_fk();
create function pg_temp.rb_es0_fk() returns text
language sql stable as $f$
  select string_agg(format('%s|%s(%s)->%s(%s)|del=%s|upd=%s|match=%s|diferible=%s|validada=%s',
                           k.conname, k.conrelid::regclass::text,
                           (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
                            where a.attrelid = k.conrelid and a.attnum = any (k.conkey)),
                           k.confrelid::regclass::text,
                           (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
                            where a.attrelid = k.confrelid and a.attnum = any (k.confkey)),
                           k.confdeltype, k.confupdtype, k.confmatchtype, k.condeferrable, k.convalidated),
                    ';' order by k.oid)
  from pg_constraint k
  where k.conrelid = 'public.bookings'::regclass and k.contype = 'f'
    and k.conkey = array[(select a.attnum from pg_attribute a
                          where a.attrelid = 'public.bookings'::regclass and a.attname = 'class_id')]::int2[]
$f$;

-- Las otras FK que apuntan a classes, bookings o disciplines (misma expresión que la migración).
drop function if exists pg_temp.rb_es0_otras_fk();
create function pg_temp.rb_es0_otras_fk() returns text
language sql stable as $f$
  select md5(coalesce(string_agg(format('%s.%s|%s|%s|%s|%s|%s|%s|%s|%s|%s',
                                        n.nspname, c.relname, k.conname, k.confrelid::regclass::text,
                                        k.confdeltype, k.confupdtype, k.confmatchtype, k.condeferrable,
                                        k.convalidated, k.conkey::text, k.confkey::text),
                                 ';' order by n.nspname, c.relname, k.conname), '-'))
  from pg_constraint k
  join pg_class c on c.oid = k.conrelid
  join pg_namespace n on n.oid = c.relnamespace
  where k.contype = 'f'
    and k.confrelid in ('public.classes'::regclass, 'public.bookings'::regclass, 'public.disciplines'::regclass)
    and not (k.conrelid = 'public.bookings'::regclass and k.conname = 'bookings_class_id_fkey')
$f$;


-- ═════════════════════════════════════════════════════════════════════════════════════
-- PARTE A -- borrar admin_guardar_disciplina
-- ═════════════════════════════════════════════════════════════════════════════════════
begin;

create temp table _rb_antes on commit drop as
select pg_temp.rb_es0_fk() as fk,
       (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                              ';' order by p.oid))
        from pg_proc p
        where p.oid is distinct from to_regprocedure('public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)')::oid
          and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) as otras;

do $parte_a$
declare
  c_fn constant text := 'public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)';
  v_huella text;
begin
  -- A1
  if to_regclass('respaldo.tanda_es0') is null then
    raise exception 'Rollback ES-0 (A): no existe respaldo.tanda_es0. No se hizo nada.';
  end if;
  select huella into v_huella from respaldo.tanda_es0 where objeto = 'función ' || c_fn;
  if v_huella is null then
    raise exception 'Rollback ES-0 (A): el respaldo no tiene la función. No se hizo nada.';
  end if;

  -- A2 (si ya estaba borrada, sigue de largo: así se puede volver a correr para la PARTE B)
  if to_regprocedure(c_fn) is null then
    raise notice 'Rollback ES-0 (A): la función ya estaba borrada. Nada que hacer en la parte A.';
    return;
  end if;
  if md5(pg_get_functiondef(to_regprocedure(c_fn))) <> v_huella then
    raise exception 'Rollback ES-0 (A): la función no es la que dejó la migración (alguien la cambió después). No se hizo nada.';
  end if;

  -- Volver.
  execute 'drop function ' || c_fn;

  -- A3
  if to_regprocedure(c_fn) is not null then
    raise exception 'Rollback ES-0 (A): quedó la función. Se deshace todo.';
  end if;
  raise notice 'Rollback ES-0 (A) aplicado: admin_guardar_disciplina borrada. La FK sigue en RESTRICT.';
end;
$parte_a$;

do $parte_a_despues$
declare
  a record;
begin
  select * into a from _rb_antes;
  if pg_temp.rb_es0_fk() <> a.fk then
    raise exception 'Rollback ES-0 (A): cambió la FK. Se deshace todo.';
  end if;
  if (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                            ';' order by p.oid))
      from pg_proc p
      where p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) <> a.otras then
    raise exception 'Rollback ES-0 (A): cambió alguna otra función de la base. Se deshace todo.';
  end if;
end;
$parte_a_despues$;

commit;


-- ═════════════════════════════════════════════════════════════════════════════════════
-- PARTE B -- volver bookings_class_id_fkey a ON DELETE CASCADE (solo con volver_fk = true)
-- ═════════════════════════════════════════════════════════════════════════════════════
begin;

create temp table _rb_b_antes on commit drop as
select pg_temp.rb_es0_otras_fk() as otras_fk;

do $parte_b$
declare
  v_antes record;
  v_despues record;
begin
  if not (select volver_fk from _rb_opciones) then
    raise notice 'Rollback ES-0 (B): salteada (volver_fk = false). La FK sigue en RESTRICT.';
    return;
  end if;

  -- B1
  select * into v_antes from respaldo.tanda_es0 where objeto = 'antes: FK bookings_class_id_fkey';
  select * into v_despues from respaldo.tanda_es0 where objeto = 'después: FK bookings_class_id_fkey';
  if v_antes.huella is null or v_despues.huella is null then
    raise exception 'Rollback ES-0 (B): el respaldo no tiene la FK de antes y de después. No se hizo nada.';
  end if;
  if position('|del=c|' in v_antes.definicion) = 0 then
    raise exception 'Rollback ES-0 (B): el respaldo de antes no dice CASCADE (%). No se hizo nada.', v_antes.definicion;
  end if;

  -- B2
  if md5(coalesce(pg_temp.rb_es0_fk(), '')) <> v_despues.huella then
    raise exception 'Rollback ES-0 (B): la FK de hoy no es la que dejó la migración (%). No se hizo nada.',
      coalesce(pg_temp.rb_es0_fk(), 'no existe');
  end if;

  -- Volver: mismo nombre, mismas columnas, ON DELETE CASCADE como antes.
  alter table public.bookings
    drop constraint bookings_class_id_fkey,
    add constraint bookings_class_id_fkey
      foreign key (class_id) references public.classes (id) on delete cascade;

  -- B3
  if md5(pg_temp.rb_es0_fk()) <> v_antes.huella then
    raise exception 'Rollback ES-0 (B): la FK no quedó idéntica a la de antes (%). Se deshace todo.', pg_temp.rb_es0_fk();
  end if;
  if pg_temp.rb_es0_otras_fk() <> (select otras_fk from _rb_b_antes) then
    raise exception 'Rollback ES-0 (B): cambió otra FK de classes, bookings o disciplines. Se deshace todo.';
  end if;

  raise notice 'Rollback ES-0 (B) aplicado: bookings_class_id_fkey vuelve a ON DELETE CASCADE. OJO: borrar una clase vuelve a borrar sus reservas.';
end;
$parte_b$;

commit;

drop function if exists pg_temp.rb_es0_fk();
drop function if exists pg_temp.rb_es0_otras_fk();
drop table if exists pg_temp._rb_opciones;
