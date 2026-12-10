-- =====================================================================================
-- ROLLBACK de Tanda ES-1 (supabase_migration_tanda_es1_baja.sql).
-- NO SE CORRIÓ. La migración se corrió en producción el 10/12/2026, prueba 15/15 OK: este
-- rollback no hizo falta. ESTAMOS EN PRODUCCIÓN. Solo si algo se rompe.
-- Si el panel nuevo de ES-1 ya está publicado, primero volvé el panel a la versión anterior:
-- el panel nuevo usa admin_cambiar_estado_socio y, sin ella, dar de baja o reactivar falla.
--
-- Qué hace, en una sola transacción:
--   1) Vuelve book_class a la versión de la Tanda EC, ejecutando tal cual la definición
--      guardada en respaldo.tanda_es1 ('antes: ...'). create or replace conserva dueño y
--      permisos: no hay ningún grant.
--   2) Borra admin_cambiar_estado_socio (si ya no estaba, sigue de largo).
-- Lo que hizo Seba con la función mientras estuvo (bajas, reactivaciones, reservas canceladas
-- con su crédito devuelto) NO se deshace: fueron decisiones suyas, quedan como están.
-- El respaldo queda guardado. Ningún dato se modifica.
--
-- Guardas (si alguna falla, no se hace nada):
--   G1) Existe respaldo.tanda_es1 con book_class antes/después y la función.
--   G2) book_class hoy es la que dejó la ES-1 (huella 'después'); la función, si existe, es la
--       que dejó la migración. Si alguien las cambió después, no se pisa nada.
--   DESPUÉS:
--   G3) book_class volvió a la huella de antes (la de la EC); si solo difiere en espacios, se
--       acepta y se avisa. Ya no tiene la regla de cuenta inactiva.
--   G4) Permisos de book_class iguales a los del respaldo; admin_book_class idéntica; ninguna
--       otra función de la base cambió; la función nueva ya no está.
-- =====================================================================================

begin;

do $rollback$
declare
  c_book  constant oid := 'public.book_class(uuid, date)'::regprocedure;
  c_admin constant oid := 'public.admin_book_class(uuid, uuid, date)'::regprocedure;
  c_fn    constant text := 'public.admin_cambiar_estado_socio(bigint, boolean)';
  v_antes   record;
  v_despues record;
  v_func    record;
  v_admin_antes text;
  v_otras_antes text;
  v_def text;
begin
  -- G1
  if to_regclass('respaldo.tanda_es1') is null then
    raise exception 'Rollback ES-1: no existe respaldo.tanda_es1. No se hizo nada.';
  end if;
  select * into v_antes   from respaldo.tanda_es1 where objeto = 'antes: public.book_class(uuid, date)';
  select * into v_despues from respaldo.tanda_es1 where objeto = 'después: public.book_class(uuid, date)';
  select * into v_func    from respaldo.tanda_es1 where objeto = 'función ' || c_fn;
  if v_antes.huella is null or v_despues.huella is null or v_func.huella is null then
    raise exception 'Rollback ES-1: el respaldo no tiene book_class (antes y después) y la función. No se hizo nada.';
  end if;

  -- G2
  if md5(pg_get_functiondef(c_book)) is distinct from v_despues.huella then
    raise exception 'Rollback ES-1: book_class no es la versión que dejó la ES-1 (huella %, se esperaba %). No se hizo nada.',
      md5(pg_get_functiondef(c_book)), v_despues.huella;
  end if;
  if to_regprocedure(c_fn) is not null
     and md5(pg_get_functiondef(to_regprocedure(c_fn))) <> v_func.huella then
    raise exception 'Rollback ES-1: admin_cambiar_estado_socio no es la que dejó la migración (alguien la cambió después). No se hizo nada.';
  end if;

  -- Fotos para el DESPUÉS.
  select md5(pg_get_functiondef(q.oid)) || '|' || coalesce(q.proacl::text, 'NULL') into v_admin_antes
  from pg_proc q where q.oid = c_admin;
  select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                        ';' order by p.oid))
    into v_otras_antes
  from pg_proc p
  where p.oid <> c_book
    and p.oid is distinct from to_regprocedure(c_fn)::oid
    and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%');

  -- 1) book_class: la versión de la Tanda EC, tal cual.
  execute v_antes.definicion;

  -- 2) La función nueva.
  if to_regprocedure(c_fn) is not null then
    execute 'drop function ' || c_fn;
  else
    raise notice 'Rollback ES-1: admin_cambiar_estado_socio ya estaba borrada.';
  end if;

  -- G3
  v_def := pg_get_functiondef(c_book);
  if md5(v_def) <> v_antes.huella then
    if md5(regexp_replace(v_def, '\s+', '', 'g')) <> md5(regexp_replace(v_antes.definicion, '\s+', '', 'g')) then
      raise exception 'Rollback ES-1: book_class no volvió a la versión de la Tanda EC. Se deshace todo.';
    end if;
    raise notice 'Rollback ES-1: book_class volvió a la versión de la Tanda EC (difiere solo en espacios).';
  end if;
  if position('Tu cuenta está inactiva' in v_def) > 0 then
    raise exception 'Rollback ES-1: book_class sigue con la regla de cuenta inactiva. Se deshace todo.';
  end if;

  -- G4
  if (select coalesce(p.proacl::text, 'NULL') from pg_proc p where p.oid = c_book) <> v_antes.permisos then
    raise exception 'Rollback ES-1: los permisos de book_class no son los del respaldo. Se deshace todo.';
  end if;
  if (select md5(pg_get_functiondef(q.oid)) || '|' || coalesce(q.proacl::text, 'NULL')
      from pg_proc q where q.oid = c_admin) <> v_admin_antes then
    raise exception 'Rollback ES-1: cambió admin_book_class. Se deshace todo.';
  end if;
  if (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                            ';' order by p.oid))
      from pg_proc p
      where p.oid <> c_book
        and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) <> v_otras_antes then
    raise exception 'Rollback ES-1: cambió alguna otra función de la base. Se deshace todo.';
  end if;
  if to_regprocedure(c_fn) is not null then
    raise exception 'Rollback ES-1: quedó admin_cambiar_estado_socio. Se deshace todo.';
  end if;

  raise notice 'Rollback ES-1 aplicado: book_class volvió a la versión de la Tanda EC (huella %) y admin_cambiar_estado_socio se borró.',
    md5(pg_get_functiondef(c_book));
end;
$rollback$;

commit;
