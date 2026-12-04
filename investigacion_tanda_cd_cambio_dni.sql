-- =====================================================================================
-- TANDA CD (cambio de DNI de un socio con cuenta) -- DIAGNÓSTICO (SOLO LECTURA).
-- Son SELECT: no modifican nada. Correr DE A UNA (el editor muestra solo la última grilla)
-- y pasarme el resultado de cada una ANTES de que escriba la migración.
--
-- Para qué: Seba va a poder cambiarle el DNI a un socio que ya tiene cuenta, desde el panel,
-- con una Edge Function nueva (admin-cambiar-dni) que usa auth.admin.updateUserById para el
-- login y una transacción SQL para profiles.dni + socios.dni. Antes hay que saber:
--   Q1  huellas de las funciones que se tocan o se usan (validar_dni_socio = DNI-C,
--       handle_socio_dni_upsert, is_admin, handle_new_user)
--   Q2  TODOS los triggers de socios, profiles, auth.users y auth.identities (si algo copia
--       el email o la metadata del login a profiles, cambia el orden de los pasos)
--   Q3  en qué otras columnas vive el DNI o el login de la cuenta de test (copias que el
--       cambio no actualizaría)
--   Q4  índices únicos y tipos de id/dni/email en socios y profiles
--   Q5  si hoy se cumple "login = <dni>@greenfit.com" en todas las cuentas de socio
--   Q6  la cuenta de test 44537978 y tres DNIs de prueba libres
--   Q7  nombres libres para las funciones nuevas, permisos por defecto, pg_net y respaldo
--   Q8  qué puede cambiar un socio de su propio profile (políticas y permisos de columna)
-- Ojo: Q3 busca 44537978 como número entero, para NO contar la cuenta "A A" (445379789).
-- =====================================================================================


-- ============================================================
-- QUERY 1 -- HUELLAS de producción (van en las guardas de la migración).
-- validar_dni_socio tiene que ser la versión DNI-C (security_definer = true y en la
-- definición aparece socios_dni_con_cuenta). Pasame también las definiciones completas.
-- ============================================================
select p.oid::regprocedure::text                                       as funcion,
       md5(regexp_replace(pg_get_functiondef(p.oid), '\s+', '', 'g'))  as huella_sin_espacios,
       coalesce(p.proacl::text, '(por defecto)')                       as permisos,
       pg_get_userbyid(p.proowner)                                     as duenio,
       p.prosecdef                                                     as security_definer,
       coalesce(array_to_string(p.proconfig, ','), '')                 as config,
       pg_get_functiondef(p.oid)                                       as definicion
from pg_proc p
where p.pronamespace = 'public'::regnamespace
  and p.proname in ('validar_dni_socio', 'handle_socio_dni_upsert', 'is_admin', 'handle_new_user')
order by 1;


-- ============================================================
-- QUERY 2 -- TODOS los triggers de socios, profiles, auth.users y auth.identities.
-- Lo importante: si hay alguno en auth.users con UPDATE que toque profiles (dni/email),
-- el paso 1 (cambiar el login) ya movería cosas fuera de la transacción del paso 2.
-- La definición sale solo para los que no son de socios (esos ya los conocemos).
-- ============================================================
select t.tgrelid::regclass::text                                       as tabla,
       t.tgname                                                        as trigger,
       case when t.tgtype & 2 = 2 then 'BEFORE'
            when t.tgtype & 64 = 64 then 'INSTEAD OF' else 'AFTER' end as momento,
       concat_ws(' OR ',
         case when t.tgtype & 4 = 4 then 'INSERT' end,
         case when t.tgtype & 16 = 16 then 'UPDATE' end,
         case when t.tgtype & 8 = 8 then 'DELETE' end,
         case when t.tgtype & 32 = 32 then 'TRUNCATE' end)             as eventos,
       (select string_agg(a.attname, ', ') from pg_attribute a
         where a.attrelid = t.tgrelid and a.attnum = any (t.tgattr))   as solo_si_cambia,
       case t.tgenabled when 'O' then 'activo' when 'D' then 'DESACTIVADO'
            else t.tgenabled::text end                                 as estado,
       t.tgfoid::regprocedure::text                                    as funcion,
       pg_get_functiondef(t.tgfoid) ~* 'dni|email'                     as toca_dni_o_email,
       case when t.tgrelid <> 'public.socios'::regclass
            then pg_get_functiondef(t.tgfoid) end                      as definicion
from pg_trigger t
where t.tgrelid in ('public.socios'::regclass, 'public.profiles'::regclass,
                    'auth.users'::regclass, 'auth.identities'::regclass)
  and not t.tgisinternal
order by tabla, momento, t.tgname;


-- ============================================================
-- QUERY 3 -- Dónde más aparece el DNI 44537978 (o su login) en public: cuenta las filas de
-- CADA columna de texto/json/array de cada tabla que lo mencionan como número entero.
-- Muestra las columnas con alguna fila y, aunque den 0, las que se llaman *dni* o *mail*.
-- Esperado: solo socios.dni, profiles.dni y profiles.email. Cualquier otra es una copia
-- que el cambio de DNI dejaría vieja.
-- ============================================================
with columnas as (
  select c.table_name, c.column_name, c.data_type
  from information_schema.columns c
  join information_schema.tables t
    on t.table_schema = c.table_schema and t.table_name = c.table_name
  where c.table_schema = 'public'
    and t.table_type = 'BASE TABLE'
    and c.data_type in ('text', 'character varying', 'character', 'json', 'jsonb', 'ARRAY')
), conteo as (
  select table_name, column_name, data_type,
         (xpath('/row/n/text()', query_to_xml(format(
            'select count(*) as n from public.%I where %I::text ~ %L',
            table_name, column_name, '(^|\D)44537978(\D|$)'), false, true, '')))[1]::text::bigint as filas
  from columnas
)
select table_name as tabla, column_name as columna, data_type as tipo,
       filas as filas_que_mencionan_44537978
from conteo
where filas > 0 or column_name ~* 'dni|mail'
order by filas desc, tabla, columna;


-- ============================================================
-- QUERY 4 -- Índices (únicos o no) y tipos de las columnas que usa el cambio.
-- ============================================================
select i.indrelid::regclass::text   as tabla,
       'índice'                     as que,
       pg_get_indexdef(i.indexrelid) as detalle
from pg_index i
where i.indrelid in ('public.socios'::regclass, 'public.profiles'::regclass)
union all
select c.table_name, 'columna',
       c.column_name || ' ' || c.data_type || case when c.is_nullable = 'NO' then ' not null' else '' end
from information_schema.columns c
where c.table_schema = 'public'
  and c.table_name in ('socios', 'profiles')
  and c.column_name in ('id', 'dni', 'email', 'role', 'active')
order by 1, 2, 3;


-- ============================================================
-- QUERY 5 -- ¿Hoy se cumple "login = <dni>@greenfit.com" en las cuentas de socio?
-- Esperado: todo en 0 salvo cuentas_de_socio. Si algo no da 0, pasame también la 5b.
-- ============================================================
select count(*)                                                                    as cuentas_de_socio,
       count(*) filter (where u.email is distinct from p.dni || '@greenfit.com')   as login_distinto_al_dni,
       count(*) filter (where p.email is distinct from u.email)                    as email_de_profile_distinto_al_login,
       count(*) filter (where (u.raw_user_meta_data->>'dni') is distinct from p.dni) as metadata_dni_distinto,
       count(*) filter (where i.id is null)                                        as sin_identidad_email,
       count(*) filter (where i.id is not null
                          and (i.identity_data->>'email') is distinct from u.email) as identidad_con_otro_email,
       count(*) filter (where not exists (select 1 from socios s where s.dni = p.dni)) as sin_ficha,
       (select count(*) from (select dni from profiles where dni is not null
                              group by dni having count(*) > 1) d)                as dnis_repetidos_en_profiles
from profiles p
join auth.users u on u.id = p.id
left join auth.identities i on i.user_id = u.id and i.provider = 'email'
where p.role = 'socio';

-- QUERY 5b -- (solo si la 5 no dio 0) las cuentas raras, máximo 30, admins incluidos.
select p.id, p.role, p.dni, p.full_name,
       u.email                          as login,
       p.email                          as email_profile,
       u.raw_user_meta_data->>'dni'     as dni_metadata
from profiles p
join auth.users u on u.id = p.id
where p.dni is not null
  and (u.email is distinct from p.dni || '@greenfit.com' or p.email is distinct from u.email)
order by p.role, p.dni
limit 30;


-- ============================================================
-- QUERY 6 -- La cuenta de test y los DNIs de prueba.
-- clave_es_el_dni: si hoy la clave de la cuenta de test es su DNI (solo true/false). Define
-- si la prueba de punta a punta puede usar "Reiniciar la clave" sin dejarte otra clave.
-- Los tres DNIs de prueba tienen que dar fichas=0 / cuentas=0 / logins=0.
-- ============================================================
select 'ficha' as que, s.id::text as id, s.dni::text as dni, null::text as login, null::text as extra
from socios s where s.dni = '44537978'
union all
select 'cuenta', p.id::text, p.dni, p.email,
       'role=' || coalesce(p.role, 'null') || ' / activo=' || coalesce(p.active::text, 'null')
from profiles p where p.dni = '44537978'
union all
select 'login', u.id::text, u.raw_user_meta_data->>'dni', u.email,
       'confirmado=' || (u.email_confirmed_at is not null)::text
       || ' / clave_es_el_dni=' || (u.encrypted_password = crypt('44537978', u.encrypted_password))::text
from auth.users u where u.email = '44537978@greenfit.com'
union all
select 'identidad', i.user_id::text, null, i.identity_data->>'email', 'provider_id=' || i.provider_id
from auth.identities i
join auth.users u on u.id = i.user_id
where u.email = '44537978@greenfit.com' and i.provider = 'email'
union all
select 'DNI de prueba', null, d, null,
       'fichas=' || (select count(*) from socios s where regexp_replace(coalesce(s.dni, ''), '\D', '', 'g') = d)
       || ' / cuentas=' || (select count(*) from profiles p where p.dni = d)
       || ' / logins=' || (select count(*) from auth.users u where u.email = d || '@greenfit.com')
from unnest(array['99999961', '99999962', '99999963']) d;


-- ============================================================
-- QUERY 7 -- Nombres libres para las funciones nuevas, permisos por defecto de funciones
-- (después de la Tanda DP), is_admin() para authenticated, pg_net y el esquema respaldo.
-- ============================================================
select 'nombre libre: ' || f as que,
       (not exists (select 1 from pg_proc p
                    where p.proname = f and p.pronamespace = 'public'::regnamespace))::text as valor
from unnest(array['cambio_dni_chequear', 'cambio_dni_aplicar']) f
union all
select 'permisos por defecto de funciones (' || d.defaclrole::regrole::text || ' en '
       || case when d.defaclnamespace = 0 then 'todas' else d.defaclnamespace::regnamespace::text end || ')',
       d.defaclacl::text
from pg_default_acl d
where d.defaclobjtype = 'f'
union all
select 'authenticated puede ejecutar is_admin()',
       has_function_privilege('authenticated', 'public.is_admin()', 'EXECUTE')::text
union all
select 'cola de pg_net', coalesce(to_regclass('net.http_request_queue')::text, 'NO EXISTE')
union all
select 'respaldo.funciones', coalesce(to_regclass('respaldo.funciones')::text, 'NO EXISTE');


-- ============================================================
-- QUERY 8 -- ¿Qué puede cambiar un socio de su propio profile? Políticas de profiles y
-- columnas que authenticated puede actualizar. (Si un socio puede cambiarse dni o email
-- él mismo, es un agujero anterior a esta tanda: lo anoto aparte, no lo mezclo.)
-- ============================================================
select 'política'                                                   as que,
       pol.polname || ' (' || pol.polcmd::text || ') roles='
       || case when 0 = any (pol.polroles) then 'public'
               else (select string_agg(r.rolname, ',') from pg_roles r where r.oid = any (pol.polroles)) end
                                                                    as detalle,
       pg_get_expr(pol.polqual, pol.polrelid)                       as usando,
       pg_get_expr(pol.polwithcheck, pol.polrelid)                  as con_chequeo
from pg_policy pol
where pol.polrelid = 'public.profiles'::regclass
union all
select 'columnas que authenticated puede actualizar',
       string_agg(cp.column_name, ', ' order by cp.column_name),
       null, null
from information_schema.column_privileges cp
where cp.table_schema = 'public' and cp.table_name = 'profiles'
  and cp.grantee = 'authenticated' and cp.privilege_type = 'UPDATE';


-- ============================================================
-- QUERY 9 -- HUELLAS PARA PEGAR en supabase_migration_tanda_cd_cambio_dni.sql (las mismas
-- expresiones que usan sus guardas). Agregada el 03/12/2026, después de la Tanda PR.
-- "ancla" tiene que dar 1: es el punto donde se inserta la línea nueva de
-- handle_socio_dni_upsert. "tipo de socios.id" tiene que ser integer o bigint.
-- ============================================================
select 'HUELLA_VALIDAR_DNI_SOCIO' as que,
       md5(regexp_replace(pg_get_functiondef(to_regprocedure('public.validar_dni_socio()')), '\s+', '', 'g')) as valor
union all
select 'HUELLA_HANDLE_SOCIO_DNI_UPSERT',
       md5(regexp_replace(pg_get_functiondef(to_regprocedure('public.handle_socio_dni_upsert()')), '\s+', '', 'g'))
union all
select 'HUELLA_TRIGGERS_SOCIOS',
       (select md5(coalesce(string_agg(t.tgrelid::regclass::text || '.' || t.tgname || '|' || t.tgtype::text || '|'
                                       || t.tgenabled::text || '|' || t.tgfoid::regprocedure::text || '|'
                                       || coalesce(array_to_string(t.tgattr::int2[], ','), '') || '|'
                                       || md5(regexp_replace(pg_get_functiondef(t.tgfoid), '\s+', '', 'g')),
                                       ';' order by t.tgrelid::regclass::text, t.tgname), '-'))
        from pg_trigger t
        where t.tgrelid = 'public.socios'::regclass and not t.tgisinternal)
union all
select 'HUELLA_TRIGGERS_AUTH',
       (select md5(coalesce(string_agg(t.tgrelid::regclass::text || '.' || t.tgname || '|' || t.tgtype::text || '|'
                                       || t.tgenabled::text || '|' || t.tgfoid::regprocedure::text || '|'
                                       || coalesce(array_to_string(t.tgattr::int2[], ','), '') || '|'
                                       || md5(regexp_replace(pg_get_functiondef(t.tgfoid), '\s+', '', 'g')),
                                       ';' order by t.tgrelid::regclass::text, t.tgname), '-'))
        from pg_trigger t
        where t.tgrelid in ('auth.users'::regclass, 'auth.identities'::regclass) and not t.tgisinternal)
union all
select 'tipo de socios.id',
       (select c.data_type from information_schema.columns c
        where c.table_schema = 'public' and c.table_name = 'socios' and c.column_name = 'id')
union all
select 'ancla en handle_socio_dni_upsert (tiene que ser 1)',
       (select ((length(p.prosrc) - length(replace(p.prosrc, 'select decrypted_secret into v_service_key', '')))
                / length('select decrypted_secret into v_service_key'))::text
        from pg_proc p where p.oid = to_regprocedure('public.handle_socio_dni_upsert()'));
