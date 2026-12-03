-- =====================================================================================
-- INVESTIGACIÓN Tanda PR (protección de profiles). SOLO LECTURA: todo es SELECT.
-- Correr de a una en el SQL Editor y pasar el resultado.
-- Corrida en producción el 03/12/2026: sin triggers en profiles; solo las políticas
-- profiles_select_own_or_admin y profiles_update_own_or_admin; escriben profiles solo
-- handle_new_user() y sincronizar_telefono_a_profile (las dos DEFINER).
-- HUELLA_TRIGGERS 336d5ebc5436534e61d16e63ddfca327 (= ningún trigger),
-- HUELLA_POLITICAS 97bc54e31b715881b787536576ec3a68.
-- =====================================================================================


-- QUERY PR-1 -- Columnas de profiles, RLS y permisos de tabla.
-- "nota": PROTEGER = las que la Tanda PR le bloquea al socio; "la PWA la edita" = las que
-- escribe hoy la app (Mis datos y foto). Las que no tienen nota no las escribe nadie desde la app.
select que, n, detalle, nota
from (
  select 'columna' as que,
         c.ordinal_position::int as n,
         c.column_name || ' ' || c.data_type
           || case when c.is_nullable = 'NO' then ' not null' else '' end
           || coalesce(' default ' || c.column_default, '') as detalle,
         case when c.column_name in ('id', 'role', 'active', 'credits', 'dni', 'email', 'full_name', 'created_at') then 'PROTEGER'
              when c.column_name in ('phone', 'domicilio', 'emergency_contact_name', 'emergency_contact_phone',
                                     'medical_notes', 'avatar_url') then 'la PWA la edita'
              else '' end as nota
  from information_schema.columns c
  where c.table_schema = 'public' and c.table_name = 'profiles'
  union all
  select 'rls', null,
         'activo=' || c.relrowsecurity::text || ' / forzado=' || c.relforcerowsecurity::text, null
  from pg_class c
  where c.oid = 'public.profiles'::regclass
  union all
  select 'permiso de tabla', null,
         g.grantee || ': ' || string_agg(g.privilege_type, ', ' order by g.privilege_type), null
  from information_schema.role_table_grants g
  where g.table_schema = 'public' and g.table_name = 'profiles'
    and g.grantee in ('anon', 'authenticated', 'service_role', 'PUBLIC')
  group by g.grantee
) x
order by que, n, detalle;


-- QUERY PR-2 -- Todas las políticas de profiles (no solo UPDATE: también INSERT y DELETE).
select pol.polname                                                    as politica,
       case pol.polcmd when 'r' then 'SELECT' when 'a' then 'INSERT' when 'w' then 'UPDATE'
                       when 'd' then 'DELETE' when '*' then 'ALL' end as comando,
       case when pol.polpermissive then 'permissive' else 'restrictive' end as tipo,
       case when 0 = any (pol.polroles) then 'public'
            else (select string_agg(r.rolname, ',' order by r.rolname)
                  from pg_roles r where r.oid = any (pol.polroles)) end as roles,
       pg_get_expr(pol.polqual, pol.polrelid)                         as usando,
       pg_get_expr(pol.polwithcheck, pol.polrelid)                    as con_chequeo
from pg_policy pol
where pol.polrelid = 'public.profiles'::regclass
order by comando, politica;


-- QUERY PR-3 -- Triggers de profiles, con su función completa.
-- Lo que importa: si algún BEFORE UPDATE modifica una columna protegida.
select t.tgname                                                        as trigger,
       case when t.tgtype & 2 = 2 then 'BEFORE'
            when t.tgtype & 64 = 64 then 'INSTEAD OF' else 'AFTER' end as momento,
       concat_ws(' OR ',
         case when t.tgtype & 4 = 4 then 'INSERT' end,
         case when t.tgtype & 16 = 16 then 'UPDATE' end,
         case when t.tgtype & 8 = 8 then 'DELETE' end,
         case when t.tgtype & 32 = 32 then 'TRUNCATE' end)             as eventos,
       case when t.tgtype & 1 = 1 then 'por fila' else 'por sentencia' end as nivel,
       case t.tgenabled when 'O' then 'activo' when 'D' then 'DESACTIVADO'
            else t.tgenabled::text end                                 as estado,
       t.tgfoid::regprocedure::text                                    as funcion,
       case when p.prosecdef then 'DEFINER' else 'INVOKER' end         as corre_como,
       p.prosrc ~* '\mnew\.(id|role|active|credits|dni|email|full_name|created_at)\M' as toca_new_protegida,
       pg_get_functiondef(t.tgfoid)                                    as definicion
from pg_trigger t
join pg_proc p on p.oid = t.tgfoid
where t.tgrelid = 'public.profiles'::regclass
  and not t.tgisinternal
order by momento, t.tgname;


-- QUERY PR-4 -- Funciones que escriben profiles (UPDATE, INSERT o DELETE), y quién las puede llamar.
-- Una INVOKER que authenticated puede ejecutar y que cambia una columna protegida se rompería
-- con el trigger (corre como el socio). Una DEFINER no (corre como su dueño).
select p.oid::regprocedure::text                                      as funcion,
       case when p.prosecdef then 'DEFINER' else 'INVOKER' end        as corre_como,
       pg_get_userbyid(p.proowner)                                    as duenio,
       has_function_privilege('anon', p.oid, 'EXECUTE')               as anon,
       has_function_privilege('authenticated', p.oid, 'EXECUTE')      as authenticated,
       has_function_privilege('service_role', p.oid, 'EXECUTE')       as service_role,
       (select string_agg(c, ', ' order by c)
        from unnest(array['role', 'active', 'credits', 'dni', 'email', 'full_name', 'created_at']) c
        where p.prosrc ~* ('\m' || c || '\M'))                        as menciona,
       -- {0,250}: los regex de Postgres aceptan como máximo 255 repeticiones.
       substring(p.prosrc from '(?i)((update|insert\s+into|delete\s+from)\s+(public\.)?profiles\M[^;]{0,250})')
                                                                      as sentencia
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname not in ('pg_catalog', 'information_schema')
  and n.nspname not like 'pg\_temp%'
  and n.nspname not like 'pg\_toast%'
  and p.prolang not in (select l.oid from pg_language l where l.lanname in ('c', 'internal'))
  and p.prosrc ~* '(update|insert\s+into|delete\s+from)\s+(public\.)?profiles\M'
order by corre_como, funcion;


-- QUERY PR-5 -- is_admin, cuentas que no son socio, cuenta de test, nombres libres y las dos
-- HUELLAS que hay que pegar en la migración.
select 'is_admin: security definer' as que,
       (select p.prosecdef::text from pg_proc p where p.oid = to_regprocedure('public.is_admin()')) as valor
union all
select 'is_admin: authenticated la puede ejecutar',
       case when to_regprocedure('public.is_admin()') is null then 'NO EXISTE'
            else has_function_privilege('authenticated', 'public.is_admin()', 'EXECUTE')::text end
union all
select 'is_admin: definición',
       case when to_regprocedure('public.is_admin()') is null then 'NO EXISTE'
            else pg_get_functiondef(to_regprocedure('public.is_admin()')) end
union all
select 'cuentas con role distinto de socio',
       coalesce((select string_agg(p.id::text || ' ' || coalesce(p.role, 'null') || ' ' || coalesce(p.full_name, ''),
                                   ' | ' order by p.id)
                 from profiles p where p.role is distinct from 'socio'), 'ninguna')
union all
select 'cuenta de test 44537978',
       coalesce((select string_agg(p.id::text || ' role=' || coalesce(p.role, 'null')
                                   || ' activo=' || coalesce(p.active::text, 'null'), ' | ')
                 from profiles p where p.dni = '44537978'), 'NO EXISTE')
union all
select 'libres para la prueba: dni 99999971 / email pr-prueba@greenfit.invalid',
       (not exists (select 1 from profiles where dni = '99999971'))::text || ' / '
       || (not exists (select 1 from profiles where email = 'pr-prueba@greenfit.invalid'))::text
union all
select 'nombre libre: función proteger_campos_de_profiles()',
       (to_regprocedure('public.proteger_campos_de_profiles()') is null)::text
union all
select 'nombre libre: trigger profiles_proteger_campos',
       (not exists (select 1 from pg_trigger t
                    where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos'))::text
union all
select 'nombre libre: respaldo.tanda_pr_profiles',
       (to_regclass('respaldo.tanda_pr_profiles') is null)::text
union all
select 'HUELLA_TRIGGERS (pegar en la migración)',
       (select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|'
                                       || t.tgfoid::regprocedure::text || '|'
                                       || md5(regexp_replace(pg_get_functiondef(t.tgfoid), '\s+', '', 'g')),
                                       ';' order by t.tgname), '-'))
        from pg_trigger t
        where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal
          and t.tgname <> 'profiles_proteger_campos')
union all
select 'HUELLA_POLITICAS (pegar en la migración)',
       (select md5(coalesce(string_agg(pol.polname || '|' || pol.polcmd::text || '|' || pol.polpermissive::text || '|'
                                       || pol.polroles::text || '|' || coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || '|'
                                       || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''),
                                       ';' order by pol.polname), '-'))
        from pg_policy pol
        where pol.polrelid = 'public.profiles'::regclass);
