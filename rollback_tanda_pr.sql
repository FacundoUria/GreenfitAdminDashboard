-- =====================================================================================
-- ROLLBACK de Tanda PR (supabase_migration_tanda_pr_proteger_profiles.sql).
-- NO SE CORRIÓ (la Tanda PR está aplicada desde el 03/12/2026 y la prueba dio 19 OK).
-- ESTAMOS EN PRODUCCIÓN. Solo si algo se rompe por el trigger.
-- OJO: vuelve a abrir el agujero (un socio puede cambiarse role, active, credits, dni, email, id,
-- full_name y created_at).
--
-- Borra el trigger profiles_proteger_campos y la función proteger_campos_de_profiles().
-- La Tanda PR no cambió ninguna otra cosa: no hay nada más que devolver. Ningún dato se
-- modifica (el respaldo queda guardado).
--
-- Guardas (si alguna falla, no se hace nada):
--   G1) Existe el respaldo con la función y el trigger.
--   G2) Hoy la función y el trigger son los que dejó la migración (huellas del respaldo). Si
--       alguien los cambió después, no se pisa nada.
--   G3) Ningún otro trigger usa la función.
--   DESPUÉS:
--   G4) No quedan ni el trigger ni la función.
--   G5) Los demás triggers, las políticas y los permisos de profiles, y todas las demás
--       funciones de la base, quedaron iguales.
-- =====================================================================================

begin;

create temp table _rb_antes on commit drop as
select
  (select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|' || t.tgfoid::text,
                                  ';' order by t.tgname), '-'))
   from pg_trigger t
   where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal
     and t.tgname <> 'profiles_proteger_campos') as triggers,
  (select md5(coalesce(string_agg(pol.polname || '|' || pol.polcmd::text || '|' || pol.polpermissive::text || '|'
                                  || pol.polroles::text || '|' || coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || '|'
                                  || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''),
                                  ';' order by pol.polname), '-'))
   from pg_policy pol
   where pol.polrelid = 'public.profiles'::regclass) as politicas,
  (select md5(coalesce(c.relacl::text, 'NULL') || '|' || c.relrowsecurity::text || '|' || c.relforcerowsecurity::text
              || '|' || coalesce((select string_agg(a.attname || '=' || coalesce(a.attacl::text, 'NULL'), ';' order by a.attnum)
                                  from pg_attribute a
                                  where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped), '-'))
   from pg_class c
   where c.oid = 'public.profiles'::regclass) as permisos_tabla,
  (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                         ';' order by p.oid))
   from pg_proc p
   where p.oid is distinct from to_regprocedure('public.proteger_campos_de_profiles()')::oid
     and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) as otras;

do $rollback$
declare
  v_fn text;
  v_tg text;
  v_mal text;
begin
  -- G1
  if to_regclass('respaldo.tanda_pr_profiles') is null then
    raise exception 'Rollback Tanda PR: no existe respaldo.tanda_pr_profiles. No se hizo nada.';
  end if;
  select huella into v_fn from respaldo.tanda_pr_profiles where objeto = 'función public.proteger_campos_de_profiles()';
  select huella into v_tg from respaldo.tanda_pr_profiles where objeto = 'trigger profiles_proteger_campos';
  if v_fn is null or v_tg is null then
    raise exception 'Rollback Tanda PR: el respaldo no tiene la función y el trigger. No se hizo nada.';
  end if;

  -- G2
  if to_regprocedure('public.proteger_campos_de_profiles()') is null
     or md5(pg_get_functiondef(to_regprocedure('public.proteger_campos_de_profiles()'))) <> v_fn then
    raise exception 'Rollback Tanda PR: la función no existe o no es la que dejó la migración. No se hizo nada.';
  end if;
  if not exists (select 1 from pg_trigger t
                 where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos'
                   and md5(pg_get_triggerdef(t.oid)) = v_tg) then
    raise exception 'Rollback Tanda PR: el trigger no existe o no es el que dejó la migración. No se hizo nada.';
  end if;

  -- G3
  select string_agg(t.tgrelid::regclass::text || '.' || t.tgname, ', ') into v_mal
  from pg_trigger t
  where t.tgfoid = to_regprocedure('public.proteger_campos_de_profiles()')
    and not (t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos');
  if v_mal is not null then
    raise exception 'Rollback Tanda PR: otros triggers usan la función: %. No se hizo nada.', v_mal;
  end if;

  -- Volver.
  drop trigger profiles_proteger_campos on public.profiles;
  drop function public.proteger_campos_de_profiles();

  -- G4
  if to_regprocedure('public.proteger_campos_de_profiles()') is not null
     or exists (select 1 from pg_trigger t
                where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos') then
    raise exception 'Rollback Tanda PR: quedó el trigger o la función. Se deshace todo.';
  end if;

  raise notice 'Rollback Tanda PR aplicado: sin trigger ni función. OJO: el socio vuelve a poder cambiarse role, active, credits, dni, email, id, full_name y created_at.';
end;
$rollback$;

-- G5
do $despues$
declare
  a record;
begin
  select * into a from _rb_antes;
  if (select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|' || t.tgfoid::text,
                                     ';' order by t.tgname), '-'))
      from pg_trigger t
      where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal) <> a.triggers
     or (select md5(coalesce(string_agg(pol.polname || '|' || pol.polcmd::text || '|' || pol.polpermissive::text || '|'
                                        || pol.polroles::text || '|' || coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || '|'
                                        || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''),
                                        ';' order by pol.polname), '-'))
         from pg_policy pol
         where pol.polrelid = 'public.profiles'::regclass) <> a.politicas
     or (select md5(coalesce(c.relacl::text, 'NULL') || '|' || c.relrowsecurity::text || '|' || c.relforcerowsecurity::text
                    || '|' || coalesce((select string_agg(x.attname || '=' || coalesce(x.attacl::text, 'NULL'), ';' order by x.attnum)
                                        from pg_attribute x
                                        where x.attrelid = c.oid and x.attnum > 0 and not x.attisdropped), '-'))
         from pg_class c
         where c.oid = 'public.profiles'::regclass) <> a.permisos_tabla then
    raise exception 'Rollback Tanda PR: cambió otro trigger, una política o los permisos de profiles. Se deshace todo.';
  end if;
  if (select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                            ';' order by p.oid))
      from pg_proc p
      where p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')) <> a.otras then
    raise exception 'Rollback Tanda PR: cambió alguna otra función de la base. Se deshace todo.';
  end if;
end;
$despues$;

commit;
