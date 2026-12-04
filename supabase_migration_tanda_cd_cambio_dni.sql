-- =====================================================================================
-- TANDA CD -- Seba puede cambiarle el DNI a un socio que ya tiene cuenta en la app.
-- Corrida en producción el 03/12/2026 (prueba: 28 OK, 0 FALLA, 1 SALTEADO, c13 esperado).
-- Prueba de punta a punta desde el panel con la cuenta de test: OK (ida y vuelta de DNI, foto
-- 3 = foto 1 salvo "login actualizado", la app entra con los dos DNIs, caso negativo OK).
-- Huellas usadas al correrla el 03/12/2026: validar_dni_socio abd962eed6e0203e46ce4c79a58dd462 · handle_socio_dni_upsert 622f0d324af3b3619155828f8cd698b4 · triggers socios 5c7c401d679c290c0c5d2779730f88df · triggers auth c0e6500c71c01fe1e95309b628d7220c. Respaldo en respaldo.tanda_cd_funciones.
-- (En este archivo quedan los PEGAR_ a propósito: si se vuelve a usar, las huellas se sacan
-- otra vez con la QUERY 9 de investigacion_tanda_cd_cambio_dni.sql.)
--
-- Cómo funciona el cambio (lo orquesta la Edge Function admin-cambiar-dni, solo admin):
--   0) cambio_dni_chequear: formato 6-10 dígitos, y el DNI nuevo no es de ninguna otra ficha,
--      cuenta ni login. Si lo es: "Ese DNI ya tiene una cuenta. Avisale a Facundo." y no se
--      toca nada.
--   1) El login pasa a <DNI nuevo>@greenfit.com con auth.admin.updateUserById (API oficial;
--      nada se escribe a mano en auth.users ni en auth.identities).
--   2) cambio_dni_aplicar, en UNA transacción: profiles.dni (y profiles.email si era el login
--      viejo) y después socios.dni. Exige que el paso 1 esté hecho.
--   3) Si el paso 2 falla, la Edge Function vuelve el login al DNI viejo y avisa.
--   4) Si está tildado "Reiniciar la clave al DNI nuevo", la clave pasa a ser el DNI nuevo.
-- El socio conserva su id: créditos, reservas, rutinas, XP e historial cuelgan de profiles.id.
-- consentimientos_socio.dni_declarado NO se toca: es el registro de lo que firmó.
--
-- Esta migración hace tres cosas:
--   A) handle_socio_dni_upsert: una línea nueva. Si ya hay una cuenta con el DNI nuevo, no pide
--      otra. Se inserta en la definición de PRODUCCIÓN, antes de leer la clave del Vault; el
--      resto queda igual letra por letra.
--   B) cambio_dni_chequear(p_admin_id, p_socio_id, p_dni_nuevo) -> jsonb. Solo lectura.
--   C) cambio_dni_aplicar(p_admin_id, p_socio_id, p_user_id, p_dni_viejo, p_dni_nuevo) -> jsonb.
--   B y C: SECURITY DEFINER, search_path=public, EXECUTE solo para service_role (ni PUBLIC, ni
--   anon, ni authenticated: si Seba pudiera llamar aplicar directo, se saltearía el paso 1).
--   No se llaman admin_* a propósito (regla: nunca sacarle authenticated a una admin_*).
--   Adentro, además: solo con JWT de service_role o conexión directa sin JWT (SQL Editor), y
--   p_admin_id tiene que ser admin.
--
-- DNI-C (validar_dni_socio) NO SE TOCA: aplicar mueve la cuenta ANTES que la ficha, así que
-- cuando DNI-C mira ya no hay ninguna cuenta con el DNI viejo y deja pasar el cambio; para
-- cualquier otro camino (panel común, Table Editor, importación) DNI-C sigue igual.
-- Tanda PR: aplicar corre como postgres (SECURITY DEFINER), así que el trigger
-- profiles_proteger_campos lo deja cambiar profiles.dni y email.
--
-- Guardas (si alguna falla, no se aplica nada):
--   G0) Corre como postgres; las cuatro huellas de la QUERY 9 están pegadas.
--   G1) validar_dni_socio es la de DNI-C (huella) y tiene socios_dni_con_cuenta.
--   G2) handle_socio_dni_upsert: huella de producción; el ancla aparece 1 vez; todavía no
--       tiene la línea nueva.
--   G3) Triggers de socios iguales a la QUERY 9; están socios_validar_dni (BEFORE INSERT OR
--       UPDATE) y on_socio_dni_upsert (AFTER), activos y con sus funciones.
--   G4) Triggers de auth.users y auth.identities iguales a la QUERY 9.
--   G5) Nombres libres: cambio_dni_chequear, cambio_dni_aplicar, respaldo.tanda_cd_funciones.
--   G6) Columnas: socios.id (integer o bigint), socios.dni/nombre/apellido; profiles.id/dni/
--       email/role; auth.users.email; auth.identities.user_id/identity_data.
--   DESPUÉS:
--   G7) handle_socio_dni_upsert = producción + la línea, exacto; mismos permisos, dueño,
--       security definer y config.
--   G8) Las dos funciones nuevas: DEFINER, de postgres, search_path=public; service_role sí,
--       anon, authenticated y PUBLIC no.
--   G9) validar_dni_socio igual; la lista de triggers de socios y de auth igual; ninguna otra
--       función de la base cambió.
--   G10) Humo (se deshace): chequear para el socio de test con un DNI libre da ok; con el JWT
--       de un socio da 42501.
--
-- Respaldo: respaldo.tanda_cd_funciones (definición, huella y permisos de antes y de después).
-- Prueba:   prueba_tanda_cd.sql (DESPUÉS de esta migración), y después la prueba de punta a
--           punta con la cuenta de test (foto_tanda_cd.sql antes y después).
-- Rollback: rollback_tanda_cd.sql.
-- =====================================================================================

begin;

create temp table _cd on commit drop as
select 'PEGAR_HUELLA_VALIDAR_DNI_SOCIO'::text         as huella_validar,         -- QUERY 9
       'PEGAR_HUELLA_HANDLE_SOCIO_DNI_UPSERT'::text   as huella_upsert,          -- QUERY 9
       'PEGAR_HUELLA_TRIGGERS_SOCIOS'::text           as huella_triggers_socios, -- QUERY 9
       'PEGAR_HUELLA_TRIGGERS_AUTH'::text             as huella_triggers_auth,   -- QUERY 9
       'select decrypted_secret into v_service_key'::text as ancla_upsert,
       $bloque$-- NUEVO (Tanda CD): si ya hay una cuenta con este DNI, no se pide otra. Lo usa el
  -- cambio de DNI de un socio con cuenta (cambio_dni_aplicar mueve profiles.dni ANTES que
  -- socios.dni), y evita una cuenta duplicada si un profile ya tiene este DNI con otro login.
  if exists (select 1 from public.profiles p where p.dni = NEW.dni) then
    return NEW;
  end if;

  $bloque$::text as bloque_upsert;

-- Huellas (las mismas expresiones que la QUERY 9).
create function pg_temp.cd_huella_funcion(p_oid oid) returns text
language sql stable as $f$
  select md5(regexp_replace(pg_get_functiondef(p_oid), '\s+', '', 'g'))
$f$;

create function pg_temp.cd_huella_triggers(p_tablas regclass[], p_con_cuerpo boolean) returns text
language sql stable as $f$
  select md5(coalesce(string_agg(t.tgrelid::regclass::text || '.' || t.tgname || '|' || t.tgtype::text || '|'
                                 || t.tgenabled::text || '|' || t.tgfoid::regprocedure::text || '|'
                                 || coalesce(array_to_string(t.tgattr::int2[], ','), '')
                                 || case when p_con_cuerpo
                                         then '|' || md5(regexp_replace(pg_get_functiondef(t.tgfoid), '\s+', '', 'g'))
                                         else '' end,
                                 ';' order by t.tgrelid::regclass::text, t.tgname), '-'))
  from pg_trigger t
  where t.tgrelid = any (p_tablas) and not t.tgisinternal
$f$;

-- Todas las funciones de la base menos las tres de esta tanda (cuerpo y permisos), para la G9.
create function pg_temp.cd_huella_otras() returns text
language sql stable as $f$
  select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                        ';' order by p.oid))
  from pg_proc p
  where p.oid is distinct from to_regprocedure('public.handle_socio_dni_upsert()')::oid
    and p.proname not in ('cambio_dni_chequear', 'cambio_dni_aplicar')
    and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')
$f$;

-- ── G0 a G6 ─────────────────────────────────────────────────────────────────────────
do $guarda$
declare
  r record;
  v_src text;
  v_veces int;
  v_mal text;
begin
  select * into r from _cd;

  -- G0
  if current_user <> 'postgres' then
    raise exception 'Tanda CD: hay que correrla como postgres (está corriendo como %). No se aplicó nada.', current_user;
  end if;
  if r.huella_validar like 'PEGAR_%' or r.huella_upsert like 'PEGAR_%'
     or r.huella_triggers_socios like 'PEGAR_%' or r.huella_triggers_auth like 'PEGAR_%' then
    raise exception 'Tanda CD: faltan pegar las cuatro huellas de la QUERY 9. No se aplicó nada.';
  end if;

  -- G1
  if to_regprocedure('public.validar_dni_socio()') is null
     or pg_temp.cd_huella_funcion(to_regprocedure('public.validar_dni_socio()')) <> r.huella_validar then
    raise exception 'Tanda CD: validar_dni_socio no es la versión de la QUERY 9 (huella %). No se aplicó nada.',
      pg_temp.cd_huella_funcion(to_regprocedure('public.validar_dni_socio()'));
  end if;
  if position('socios_dni_con_cuenta' in pg_get_functiondef(to_regprocedure('public.validar_dni_socio()'))) = 0 then
    raise exception 'Tanda CD: validar_dni_socio no es la de DNI-C (no tiene socios_dni_con_cuenta). No se aplicó nada.';
  end if;

  -- G2
  if to_regprocedure('public.handle_socio_dni_upsert()') is null
     or pg_temp.cd_huella_funcion(to_regprocedure('public.handle_socio_dni_upsert()')) <> r.huella_upsert then
    raise exception 'Tanda CD: handle_socio_dni_upsert no es la versión de la QUERY 9 (huella %). No se aplicó nada.',
      pg_temp.cd_huella_funcion(to_regprocedure('public.handle_socio_dni_upsert()'));
  end if;
  select prosrc into v_src from pg_proc where oid = to_regprocedure('public.handle_socio_dni_upsert()');
  v_veces := (length(v_src) - length(replace(v_src, r.ancla_upsert, ''))) / length(r.ancla_upsert);
  if v_veces <> 1 then
    raise exception 'Tanda CD: el ancla aparece % vez/veces en handle_socio_dni_upsert (se esperaba 1). No se aplicó nada.', v_veces;
  end if;
  if position('Tanda CD' in v_src) > 0 then
    raise exception 'Tanda CD: handle_socio_dni_upsert ya tiene la línea nueva. No se aplicó nada.';
  end if;

  -- G3
  if pg_temp.cd_huella_triggers(array['public.socios'::regclass], true) <> r.huella_triggers_socios then
    raise exception 'Tanda CD: los triggers de socios cambiaron desde la QUERY 9 (huella %). No se aplicó nada.',
      pg_temp.cd_huella_triggers(array['public.socios'::regclass], true);
  end if;
  if not exists (select 1 from pg_trigger t
                 where t.tgrelid = 'public.socios'::regclass and t.tgname = 'socios_validar_dni'
                   and t.tgfoid = to_regprocedure('public.validar_dni_socio()') and t.tgenabled = 'O'
                   and t.tgtype & 2 = 2 and t.tgtype & 4 = 4 and t.tgtype & 16 = 16)
     or not exists (select 1 from pg_trigger t
                    where t.tgrelid = 'public.socios'::regclass and t.tgname = 'on_socio_dni_upsert'
                      and t.tgfoid = to_regprocedure('public.handle_socio_dni_upsert()') and t.tgenabled = 'O'
                      and t.tgtype & 2 = 0) then
    raise exception 'Tanda CD: faltan socios_validar_dni (BEFORE) u on_socio_dni_upsert (AFTER), activos y con sus funciones. No se aplicó nada.';
  end if;

  -- G4
  if pg_temp.cd_huella_triggers(array['auth.users'::regclass, 'auth.identities'::regclass], true) <> r.huella_triggers_auth then
    raise exception 'Tanda CD: los triggers de auth.users / auth.identities cambiaron desde la QUERY 9 (huella %). No se aplicó nada.',
      pg_temp.cd_huella_triggers(array['auth.users'::regclass, 'auth.identities'::regclass], true);
  end if;

  -- G5
  if exists (select 1 from pg_proc p
             where p.pronamespace = 'public'::regnamespace and p.proname in ('cambio_dni_chequear', 'cambio_dni_aplicar'))
     or to_regclass('respaldo.tanda_cd_funciones') is not null then
    raise exception 'Tanda CD: cambio_dni_chequear, cambio_dni_aplicar o el respaldo ya existen (¿ya se corrió?). No se aplicó nada.';
  end if;

  -- G6
  select string_agg(x.falta, ', ') into v_mal
  from (
    select t.tabla || '.' || t.columna as falta
    from (values ('public.socios', 'dni'), ('public.socios', 'nombre'), ('public.socios', 'apellido'),
                 ('public.profiles', 'id'), ('public.profiles', 'dni'), ('public.profiles', 'email'),
                 ('public.profiles', 'role'), ('auth.users', 'email'), ('auth.identities', 'user_id'),
                 ('auth.identities', 'identity_data')) t(tabla, columna)
    where not exists (select 1 from pg_attribute a
                      where a.attrelid = t.tabla::regclass and a.attname = t.columna
                        and a.attnum > 0 and not a.attisdropped)
  ) x;
  if v_mal is not null then
    raise exception 'Tanda CD: faltan columnas: %. No se aplicó nada.', v_mal;
  end if;
  if (select c.data_type from information_schema.columns c
      where c.table_schema = 'public' and c.table_name = 'socios' and c.column_name = 'id')
     not in ('integer', 'bigint') then
    raise exception 'Tanda CD: socios.id no es integer ni bigint. No se aplicó nada.';
  end if;
end;
$guarda$;

-- ── Foto de antes ───────────────────────────────────────────────────────────────────
create temp table _antes on commit drop as
select pg_get_functiondef(p.oid)                        as definicion,
       p.prosrc                                         as prosrc,
       coalesce(p.proacl::text, 'NULL')                 as permisos,
       p.proowner                                       as duenio,
       p.prosecdef                                      as security_definer,
       p.provolatile                                    as volatilidad,
       coalesce(array_to_string(p.proconfig, ','), '') as config,
       pg_temp.cd_huella_funcion(to_regprocedure('public.validar_dni_socio()')) as huella_validar,
       pg_temp.cd_huella_triggers(array['public.socios'::regclass], false) as lista_triggers_socios,
       pg_temp.cd_huella_triggers(array['auth.users'::regclass, 'auth.identities'::regclass], true) as triggers_auth,
       pg_temp.cd_huella_otras()                        as otras
from pg_proc p
where p.oid = to_regprocedure('public.handle_socio_dni_upsert()');

-- ── Respaldo ────────────────────────────────────────────────────────────────────────
create schema if not exists respaldo;
revoke all on schema respaldo from public, anon, authenticated;

-- Sin "if not exists": si ya existe, esta tanda ya se corrió y no se aplica nada.
create table respaldo.tanda_cd_funciones (
  funcion           text primary key,
  definicion_antes  text,           -- null para las dos funciones nuevas
  huella_antes      text,
  permisos_antes    text,
  definicion_nueva  text not null,
  huella_nueva      text,
  permisos_despues  text,
  guardado_en       timestamptz not null default now()
);
revoke all on respaldo.tanda_cd_funciones from public, anon, authenticated;

-- ── A) handle_socio_dni_upsert: la línea nueva, en la definición de producción ──────
do $aplicar$
declare
  r record;
  a record;
  v_nueva text;
begin
  select * into r from _cd;
  select * into a from _antes;
  v_nueva := replace(a.definicion, r.ancla_upsert, r.bloque_upsert || r.ancla_upsert);
  insert into respaldo.tanda_cd_funciones (funcion, definicion_antes, huella_antes, permisos_antes, definicion_nueva)
  values ('public.handle_socio_dni_upsert()', a.definicion, md5(a.definicion), a.permisos, v_nueva);
  execute v_nueva;
end;
$aplicar$;

-- ── B) cambio_dni_chequear ──────────────────────────────────────────────────────────
create function public.cambio_dni_chequear(p_admin_id uuid, p_socio_id bigint, p_dni_nuevo text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  v_socio record;
  v_dni_viejo text;
  v_user uuid;
  v_role text;
  v_cuentas int;
  v_login text;
  v_email_nuevo text := coalesce(p_dni_nuevo, '') || '@greenfit.com';
begin
  -- Tanda CD. Solo la Edge Function admin-cambiar-dni (service_role) o una conexión directa
  -- sin JWT (SQL Editor). EXECUTE tampoco lo tiene nadie más que service_role.
  if not (coalesce(v_claims ->> 'role', '') = 'service_role'
          or (v_claims is null and session_user <> 'authenticator')) then
    raise exception 'No autorizado: el DNI de un socio con cuenta solo se cambia desde el panel.'
      using errcode = '42501';
  end if;
  if p_admin_id is null or not exists (select 1 from profiles where id = p_admin_id and role = 'admin') then
    raise exception 'No autorizado: quien pide el cambio no es admin.' using errcode = '42501';
  end if;

  if p_dni_nuevo is null or p_dni_nuevo !~ '^\d{6,10}$' then
    return jsonb_build_object('ok', false, 'motivo', 'formato');
  end if;

  select s.id, s.dni, s.nombre, s.apellido into v_socio from socios s where s.id = p_socio_id;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'socio_no_existe');
  end if;
  v_dni_viejo := v_socio.dni;
  if v_dni_viejo is null or v_dni_viejo !~ '^\d{6,10}$' then
    return jsonb_build_object('ok', false, 'motivo', 'socio_sin_dni_valido');
  end if;
  if v_dni_viejo = p_dni_nuevo then
    return jsonb_build_object('ok', false, 'motivo', 'mismo_dni');
  end if;

  -- La cuenta del socio: exactamente un profile con el DNI viejo, y de un socio.
  select count(*) into v_cuentas from profiles where dni = v_dni_viejo;
  if v_cuentas = 0 then
    return jsonb_build_object('ok', false, 'motivo', 'sin_cuenta');
  elsif v_cuentas > 1 then
    return jsonb_build_object('ok', false, 'motivo', 'cuenta_duplicada');
  end if;
  select id, role into v_user, v_role from profiles where dni = v_dni_viejo;
  if v_role is distinct from 'socio' then
    return jsonb_build_object('ok', false, 'motivo', 'cuenta_no_socio');
  end if;

  -- El login tiene que ser el del DNI viejo, o ya el del nuevo (un reintento que quedó
  -- trabado entre el paso 1 y el 2). Cualquier otro login no se pisa.
  select u.email into v_login from auth.users u where u.id = v_user;
  if v_login is null
     or lower(v_login) not in (lower(v_dni_viejo || '@greenfit.com'), lower(v_email_nuevo)) then
    return jsonb_build_object('ok', false, 'motivo', 'login_inesperado', 'detalle', v_login);
  end if;

  -- El DNI nuevo no es de ninguna otra ficha (comparando solo los dígitos), cuenta ni login.
  if exists (select 1 from socios s
             where s.id <> p_socio_id and regexp_replace(coalesce(s.dni, ''), '\D', '', 'g') = p_dni_nuevo) then
    return jsonb_build_object('ok', false, 'motivo', 'dni_en_otra_ficha');
  end if;
  if exists (select 1 from profiles p
             where p.id <> v_user and (p.dni = p_dni_nuevo or lower(p.email) = lower(v_email_nuevo))) then
    return jsonb_build_object('ok', false, 'motivo', 'dni_en_otra_cuenta');
  end if;
  if exists (select 1 from auth.users u where u.id <> v_user and lower(u.email) = lower(v_email_nuevo))
     or exists (select 1 from auth.identities i
                where i.user_id <> v_user and lower(i.identity_data ->> 'email') = lower(v_email_nuevo)) then
    return jsonb_build_object('ok', false, 'motivo', 'dni_en_otro_login');
  end if;

  return jsonb_build_object(
    'ok', true,
    'user_id', v_user,
    'dni_viejo', v_dni_viejo,
    'dni_nuevo', p_dni_nuevo,
    'nombre', trim(coalesce(v_socio.nombre, '') || ' ' || coalesce(v_socio.apellido, '')),
    'login_ya_nuevo', lower(v_login) = lower(v_email_nuevo)
  );
end;
$fn$;

-- ── C) cambio_dni_aplicar ───────────────────────────────────────────────────────────
create function public.cambio_dni_aplicar(p_admin_id uuid, p_socio_id bigint, p_user_id uuid,
                                          p_dni_viejo text, p_dni_nuevo text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_chequeo jsonb;
  v_login text;
  v_email_viejo text := coalesce(p_dni_viejo, '') || '@greenfit.com';
  v_email_nuevo text := coalesce(p_dni_nuevo, '') || '@greenfit.com';
begin
  -- Tanda CD, paso 2: todo en esta transacción; si algo falla no queda nada.
  -- Ficha y cuenta bloqueadas: dos cambios del mismo socio no se pisan.
  perform 1 from socios where id = p_socio_id for update;
  perform 1 from profiles where id = p_user_id for update;

  -- Las mismas guardas y chequeos que cambio_dni_chequear, con las filas ya bloqueadas.
  v_chequeo := public.cambio_dni_chequear(p_admin_id, p_socio_id, p_dni_nuevo);
  if not coalesce((v_chequeo ->> 'ok')::boolean, false) then
    raise exception 'CAMBIO_DNI:%', v_chequeo ->> 'motivo' using errcode = 'P0001';
  end if;
  if (v_chequeo ->> 'user_id')::uuid is distinct from p_user_id
     or (v_chequeo ->> 'dni_viejo') is distinct from p_dni_viejo then
    raise exception 'CAMBIO_DNI:datos_cambiaron' using errcode = 'P0001';
  end if;

  -- El paso 1 tiene que estar hecho: el login ya es el del DNI nuevo.
  select u.email into v_login from auth.users u where u.id = p_user_id;
  if lower(coalesce(v_login, '')) <> lower(v_email_nuevo) then
    raise exception 'CAMBIO_DNI:login_sin_cambiar' using errcode = 'P0001';
  end if;

  -- Primero la cuenta, después la ficha: así validar_dni_socio (DNI-C) ya no ve una cuenta
  -- con el DNI viejo y deja pasar el cambio, y handle_socio_dni_upsert ve la cuenta con el DNI
  -- nuevo y no pide otra.
  update profiles
     set dni   = p_dni_nuevo,
         email = case when lower(email) = lower(v_email_viejo) then v_email_nuevo else email end
   where id = p_user_id;
  update socios set dni = p_dni_nuevo where id = p_socio_id;

  if (select count(*) from profiles where dni = p_dni_nuevo) <> 1
     or not exists (select 1 from profiles where id = p_user_id and dni = p_dni_nuevo)
     or exists (select 1 from profiles where dni = p_dni_viejo)
     or not exists (select 1 from socios where id = p_socio_id and dni = p_dni_nuevo)
     or exists (select 1 from socios where dni = p_dni_viejo) then
    raise exception 'CAMBIO_DNI:verificacion' using errcode = 'P0001';
  end if;

  return jsonb_build_object('ok', true, 'user_id', p_user_id, 'dni_viejo', p_dni_viejo, 'dni_nuevo', p_dni_nuevo);
end;
$fn$;

revoke all on function public.cambio_dni_chequear(uuid, bigint, text) from public, anon, authenticated;
revoke all on function public.cambio_dni_aplicar(uuid, bigint, uuid, text, text) from public, anon, authenticated;
grant execute on function public.cambio_dni_chequear(uuid, bigint, text) to service_role;
grant execute on function public.cambio_dni_aplicar(uuid, bigint, uuid, text, text) to service_role;

insert into respaldo.tanda_cd_funciones (funcion, definicion_nueva)
values ('public.cambio_dni_chequear(uuid, bigint, text)',
        pg_get_functiondef('public.cambio_dni_chequear(uuid, bigint, text)'::regprocedure)),
       ('public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)',
        pg_get_functiondef('public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)'::regprocedure));

update respaldo.tanda_cd_funciones f
set huella_nueva     = md5(pg_get_functiondef(to_regprocedure(f.funcion))),
    permisos_despues = (select coalesce(p.proacl::text, 'NULL') from pg_proc p where p.oid = to_regprocedure(f.funcion));

-- ── G7 a G10: después ───────────────────────────────────────────────────────────────
do $despues$
declare
  r record;
  a record;
  d record;
  f text;
  v_test bigint;
  v_admin uuid;
  v_res text;
  v_msg text;
begin
  select * into r from _cd;
  select * into a from _antes;

  -- G7
  select p.prosrc, coalesce(p.proacl::text, 'NULL') as permisos, p.proowner as duenio, p.prosecdef as security_definer,
         p.provolatile as volatilidad, coalesce(array_to_string(p.proconfig, ','), '') as config
    into d from pg_proc p where p.oid = to_regprocedure('public.handle_socio_dni_upsert()');
  if d.prosrc <> replace(a.prosrc, r.ancla_upsert, r.bloque_upsert || r.ancla_upsert)
     or d.permisos <> a.permisos or d.duenio <> a.duenio or d.security_definer <> a.security_definer
     or d.volatilidad <> a.volatilidad or d.config <> a.config then
    raise exception 'Tanda CD: handle_socio_dni_upsert no quedó como producción + la línea (o cambiaron sus permisos/atributos). Se deshace todo.';
  end if;

  -- G8
  foreach f in array array['public.cambio_dni_chequear(uuid, bigint, text)',
                           'public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)'] loop
    if not exists (select 1 from pg_proc p
                   where p.oid = to_regprocedure(f) and p.prosecdef and pg_get_userbyid(p.proowner) = 'postgres'
                     and coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=public')
       or not has_function_privilege('service_role', f, 'EXECUTE')
       or has_function_privilege('anon', f, 'EXECUTE')
       or has_function_privilege('authenticated', f, 'EXECUTE')
       or exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                  where p.oid = to_regprocedure(f) and e.grantee = 0) then
      raise exception 'Tanda CD: % no quedó DEFINER de postgres con search_path=public y EXECUTE solo para service_role. Se deshace todo.', f;
    end if;
  end loop;

  -- G9
  if pg_temp.cd_huella_funcion(to_regprocedure('public.validar_dni_socio()')) <> a.huella_validar then
    raise exception 'Tanda CD: cambió validar_dni_socio. Se deshace todo.';
  end if;
  if pg_temp.cd_huella_triggers(array['public.socios'::regclass], false) <> a.lista_triggers_socios
     or pg_temp.cd_huella_triggers(array['auth.users'::regclass, 'auth.identities'::regclass], true) <> a.triggers_auth then
    raise exception 'Tanda CD: cambiaron los triggers de socios o de auth. Se deshace todo.';
  end if;
  if pg_temp.cd_huella_otras() <> a.otras then
    raise exception 'Tanda CD: cambió alguna otra función de la base. Se deshace todo.';
  end if;

  -- G10: humo (cada intento se deshace).
  select s.id into v_test from socios s where s.dni = '44537978';
  select p.id into v_admin from profiles p where p.role = 'admin' order by p.created_at limit 1;
  if v_test is null or v_admin is null then
    raise exception 'Tanda CD: no está la ficha de test (DNI 44537978) o no hay admin para la prueba de humo. Se deshace todo.';
  end if;
  begin
    perform set_config('request.jwt.claims', '', true);
    v_res := public.cambio_dni_chequear(v_admin, v_test, '99999961') ->> 'ok';
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then get stacked diagnostics v_res = returned_sqlstate, v_msg = message_text;
  end;
  if v_res is distinct from 'true' then
    raise exception 'Tanda CD: chequear para el socio de test con 99999961 no dio ok (% %). Se deshace todo.', v_res, coalesce(v_msg, '');
  end if;
  v_msg := null;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    v_res := public.cambio_dni_chequear(v_admin, v_test, '99999961')::text;
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then get stacked diagnostics v_res = returned_sqlstate, v_msg = message_text;
  end;
  if v_res is distinct from '42501' then
    raise exception 'Tanda CD: chequear con un JWT de authenticated no dio 42501 (% %). Se deshace todo.', v_res, coalesce(v_msg, '');
  end if;

  raise notice 'Tanda CD aplicada: handle_socio_dni_upsert con la línea nueva; cambio_dni_chequear y cambio_dni_aplicar solo para service_role.';
end;
$despues$;

drop function pg_temp.cd_huella_funcion(oid);
drop function pg_temp.cd_huella_triggers(regclass[], boolean);
drop function pg_temp.cd_huella_otras();

commit;
