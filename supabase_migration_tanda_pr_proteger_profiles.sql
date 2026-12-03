-- =====================================================================================
-- TANDA PR -- Protección de profiles: un socio ya no puede cambiarse role, active, credits,
-- dni, email, id, full_name ni created_at.
-- Corrida en producción el 03/12/2026 (prueba 19 OK). Revisado a mano: Mis datos, foto y
-- activar/desactivar socio desde el Admin.
--
-- El agujero (QUERY 8 de la investigación de la Tanda CD, 03/12/2026): la política
-- profiles_update_own_or_admin deja que un socio actualice su propia fila, y authenticated
-- tiene UPDATE en todas las columnas. Desde la consola del navegador, con su propia sesión,
-- un socio puede hacerse admin (role), reactivarse (active), cambiarse dni o email, o
-- ponerse otro nombre (full_name, que se ve en Comunidad y en el ranking).
--
-- Auditoría en producción (PR-1 a PR-5, 03/12/2026):
--   * credits es integer. RLS activado, no forzado.
--   * Solo dos políticas: profiles_select_own_or_admin (SELECT) y profiles_update_own_or_admin
--     (UPDATE). No hay INSERT ni DELETE: no existe la puerta de borrarse y recrearse.
--   * Ningún trigger en profiles.
--   * Escriben profiles solo handle_new_user() (INSERT) y sincronizar_telefono_a_profile
--     (UPDATE de phone), las dos SECURITY DEFINER: ninguna se rompe con el trigger.
--   * La única cuenta que no es socio: b2d1e02b-... (Administración GreenFit, admin).
--
-- Qué escribe hoy cada uno en profiles (auditoría del código, 03/12/2026):
--   PWA:    Mis datos -> phone, domicilio, emergency_contact_name, emergency_contact_phone,
--           medical_notes (ProfileScreen.tsx). Foto -> avatar_url (avatarApi.ts). Nada más:
--           full_name y created_at solo los LEE.
--   Admin:  active (creditosPwa.js, al activar o desactivar un socio), con la sesión de Seba.
--           phone, por sincronizar_telefono_a_profile (SECURITY DEFINER).
--   Edge Functions: entran con service_role; ninguna hace UPDATE de profiles (admin-create-socio
--           manda full_name en la metadata y handle_new_user lo INSERTA: el trigger es solo UPDATE).
--
-- El cambio: un trigger BEFORE UPDATE en profiles. Si cambia alguna columna protegida y quien
-- escribe llega por la API como socio (rol authenticated sin ser admin, o anon), rechaza con
-- 42501. Todos los demás pasan igual que hoy:
--   * Seba: authenticated, pero is_admin().
--   * service_role: Edge Functions, webhook.
--   * Funciones SECURITY DEFINER: corren como su dueño (postgres), no como authenticated.
--     Así cambio_dni_aplicar (Tanda CD) va a poder mover profiles.dni y email.
--   * SQL Editor, Table Editor de Supabase, cron: corren como postgres.
-- La función del trigger es SECURITY INVOKER a propósito: current_user tiene que ser el de
-- quien escribe. No se toca ningún permiso de la tabla ni ninguna política (Seba también
-- entra como authenticated). Los datos personales el socio los sigue editando igual.
--
-- Guardas (si alguna falla, no se aplica nada):
--   G0) Corre como postgres; las dos huellas de la QUERY PR-5 están pegadas.
--   G1) La función, el trigger y el respaldo no existen.
--   G2) profiles tiene las ocho columnas protegidas.
--   G3) is_admin() existe, es SECURITY DEFINER, authenticated la puede ejecutar, y responde
--       true con la sesión del admin y false con la del socio de test (44537978).
--   G4) La única cuenta que no es socio sigue siendo el admin del 03/12.
--   G5) Triggers y políticas de profiles iguales a los de la QUERY PR-5; ningún otro trigger
--       BEFORE UPDATE de profiles escribe una columna protegida.
--   DESPUÉS:
--   G6) La función: INVOKER, de postgres, search_path=public; sin EXECUTE para PUBLIC, anon
--       ni authenticated (un trigger no lo necesita para dispararse).
--   G7) El trigger: BEFORE UPDATE, por fila, activo, en profiles, con esa función.
--   G8) No cambió nada más: los otros triggers, las políticas y los permisos de profiles, y
--       ninguna otra función de la base.
--   G9) Prueba de humo (se deshace): el socio de test guarda su teléfono (anda) y se pone
--       role = 'admin' (42501).
--
-- Respaldo: respaldo.tanda_pr_profiles (lo que se creó, y cómo estaban triggers y políticas).
-- Prueba:   prueba_tanda_pr.sql (DESPUÉS de esta migración).
-- Rollback: rollback_tanda_pr.sql.
-- =====================================================================================

begin;

create temp table _pr on commit drop as
select '336d5ebc5436534e61d16e63ddfca327'::text       as huella_triggers,   -- QUERY PR-5 (03/12/2026)
       '97bc54e31b715881b787536576ec3a68'::text       as huella_politicas,  -- QUERY PR-5 (03/12/2026)
       'b2d1e02b-be8e-43d5-a71d-2864bc51d98c'::uuid   as admin_id,          -- única cuenta no socio (03/12/2026)
       '44537978'::text                               as dni_test,
       array['id', 'role', 'active', 'credits', 'dni', 'email', 'full_name', 'created_at']::text[] as protegidas;

-- Huellas (las mismas expresiones que la QUERY PR-5).
create function pg_temp.pr_huella_triggers() returns text
language sql stable as $f$
  select md5(coalesce(string_agg(t.tgname || '|' || t.tgtype::text || '|' || t.tgenabled::text || '|'
                                 || t.tgfoid::regprocedure::text || '|'
                                 || md5(regexp_replace(pg_get_functiondef(t.tgfoid), '\s+', '', 'g')),
                                 ';' order by t.tgname), '-'))
  from pg_trigger t
  where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal
    and t.tgname <> 'profiles_proteger_campos'
$f$;

create function pg_temp.pr_huella_politicas() returns text
language sql stable as $f$
  select md5(coalesce(string_agg(pol.polname || '|' || pol.polcmd::text || '|' || pol.polpermissive::text || '|'
                                 || pol.polroles::text || '|' || coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || '|'
                                 || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''),
                                 ';' order by pol.polname), '-'))
  from pg_policy pol
  where pol.polrelid = 'public.profiles'::regclass
$f$;

create function pg_temp.pr_huella_permisos_tabla() returns text
language sql stable as $f$
  select md5(coalesce(c.relacl::text, 'NULL') || '|' || c.relrowsecurity::text || '|' || c.relforcerowsecurity::text
             || '|' || coalesce((select string_agg(a.attname || '=' || coalesce(a.attacl::text, 'NULL'), ';' order by a.attnum)
                                 from pg_attribute a
                                 where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped), '-'))
  from pg_class c
  where c.oid = 'public.profiles'::regclass
$f$;

-- Todas las funciones de la base menos la nueva (cuerpo y permisos), para la G8.
create function pg_temp.pr_huella_otras() returns text
language sql stable as $f$
  select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                        ';' order by p.oid))
  from pg_proc p
  where p.oid is distinct from to_regprocedure('public.proteger_campos_de_profiles()')::oid
    and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')
$f$;

-- ── G0 a G5 ─────────────────────────────────────────────────────────────────────────
do $guarda$
declare
  r record;
  v_mal text;
  v_test uuid;
  v_admin_es boolean;
  v_socio_es boolean;
begin
  select * into r from _pr;

  -- G0
  if current_user <> 'postgres' then
    raise exception 'Tanda PR: hay que correrla como postgres (está corriendo como %). No se aplicó nada.', current_user;
  end if;
  if r.huella_triggers like 'PEGAR_%' or r.huella_politicas like 'PEGAR_%' then
    raise exception 'Tanda PR: faltan pegar las dos huellas de la QUERY PR-5. No se aplicó nada.';
  end if;

  -- G1
  if to_regprocedure('public.proteger_campos_de_profiles()') is not null
     or exists (select 1 from pg_trigger t
                where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos')
     or to_regclass('respaldo.tanda_pr_profiles') is not null then
    raise exception 'Tanda PR: la función, el trigger o el respaldo ya existen (¿ya se corrió?). No se aplicó nada.';
  end if;

  -- G2: las ocho de _pr.protegidas.
  select string_agg(c, ', ') into v_mal
  from unnest(r.protegidas) c
  where not exists (select 1 from pg_attribute a
                    where a.attrelid = 'public.profiles'::regclass and a.attname = c
                      and a.attnum > 0 and not a.attisdropped);
  if v_mal is not null then
    raise exception 'Tanda PR: profiles no tiene estas columnas: %. No se aplicó nada.', v_mal;
  end if;
  if cardinality(r.protegidas) <> 8 then
    raise exception 'Tanda PR: se esperaban 8 columnas protegidas y hay %. No se aplicó nada.', cardinality(r.protegidas);
  end if;

  -- G3
  if to_regprocedure('public.is_admin()') is null then
    raise exception 'Tanda PR: no existe is_admin(). No se aplicó nada.';
  end if;
  if not coalesce((select p.prosecdef from pg_proc p where p.oid = to_regprocedure('public.is_admin()')), false)
     or not has_function_privilege('authenticated', 'public.is_admin()', 'EXECUTE') then
    raise exception 'Tanda PR: is_admin() no es SECURITY DEFINER o authenticated no la puede ejecutar. No se aplicó nada.';
  end if;
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  if v_test is null then
    raise exception 'Tanda PR: no existe la cuenta de test (DNI %). No se aplicó nada.', r.dni_test;
  end if;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', r.admin_id, 'role', 'authenticated')::text, true);
    v_admin_es := public.is_admin();
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    v_socio_es := public.is_admin();
    raise exception 'DESHACER' using errcode = 'P0999';
  exception when sqlstate 'P0999' then null;
  end;
  if v_admin_es is not true or v_socio_es is not false then
    raise exception 'Tanda PR: is_admin() no responde como se espera (admin: %, socio de test: %). No se aplicó nada.',
      v_admin_es, v_socio_es;
  end if;

  -- G4
  select string_agg(p.id::text || ' (' || coalesce(p.role, 'null') || ', ' || coalesce(p.full_name, '') || ')',
                    '; ' order by p.id)
    into v_mal
  from profiles p
  where p.role is distinct from 'socio' and p.id <> r.admin_id;
  if v_mal is not null or not exists (select 1 from profiles p where p.id = r.admin_id and p.role = 'admin') then
    raise exception 'Tanda PR: las cuentas que no son socio cambiaron desde el 03/12 (aparecen: %; admin % presente: %). Revisá quién es antes de seguir: el trigger no frena a quien ya es admin. No se aplicó nada.',
      coalesce(v_mal, 'ninguna otra'), r.admin_id,
      exists (select 1 from profiles p where p.id = r.admin_id and p.role = 'admin');
  end if;

  -- G5
  if pg_temp.pr_huella_triggers() <> r.huella_triggers then
    raise exception 'Tanda PR: los triggers de profiles cambiaron desde la QUERY PR-5 (huella %, se esperaba %). No se aplicó nada.',
      pg_temp.pr_huella_triggers(), r.huella_triggers;
  end if;
  if pg_temp.pr_huella_politicas() <> r.huella_politicas then
    raise exception 'Tanda PR: las políticas de profiles cambiaron desde la QUERY PR-5 (huella %, se esperaba %). No se aplicó nada.',
      pg_temp.pr_huella_politicas(), r.huella_politicas;
  end if;
  select string_agg(t.tgname, ', ' order by t.tgname) into v_mal
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
  where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal
    and t.tgtype & 2 = 2 and t.tgtype & 16 = 16
    and p.prosrc ~* '\mnew\.(id|role|active|credits|dni|email|full_name|created_at)\M\s*:?=';
  if v_mal is not null then
    raise exception 'Tanda PR: estos triggers BEFORE UPDATE de profiles escriben una columna protegida: %. Hay que revisar el orden antes de seguir. No se aplicó nada.', v_mal;
  end if;
end;
$guarda$;

-- ── Foto de antes ───────────────────────────────────────────────────────────────────
create temp table _antes on commit drop as
select pg_temp.pr_huella_otras()          as otras,
       pg_temp.pr_huella_permisos_tabla() as permisos_tabla,
       pg_temp.pr_huella_triggers()       as triggers,
       pg_temp.pr_huella_politicas()      as politicas;

-- ── Respaldo ────────────────────────────────────────────────────────────────────────
create schema if not exists respaldo;
revoke all on schema respaldo from public, anon, authenticated;

-- Sin "if not exists": si ya existe, esta tanda ya se corrió y no se aplica nada.
create table respaldo.tanda_pr_profiles (
  objeto       text primary key,
  definicion   text not null,
  huella       text not null,
  permisos     text,
  guardado_en  timestamptz not null default now()
);
revoke all on respaldo.tanda_pr_profiles from public, anon, authenticated;

insert into respaldo.tanda_pr_profiles (objeto, definicion, huella)
select 'antes: triggers de profiles',
       coalesce((select string_agg(pg_get_triggerdef(t.oid), E'\n' order by t.tgname)
                 from pg_trigger t
                 where t.tgrelid = 'public.profiles'::regclass and not t.tgisinternal), '(ninguno)'),
       (select triggers from _antes)
union all
select 'antes: políticas de profiles',
       coalesce((select string_agg(format('%s (%s) roles=%s using=%s check=%s',
                                          pol.policyname, pol.cmd, pol.roles, pol.qual, pol.with_check),
                                   E'\n' order by pol.policyname)
                 from pg_policies pol
                 where pol.schemaname = 'public' and pol.tablename = 'profiles'), '(ninguna)'),
       (select politicas from _antes);

-- ── El cambio ───────────────────────────────────────────────────────────────────────
create function public.proteger_campos_de_profiles()
returns trigger
language plpgsql
security invoker
set search_path = public
as $fn$
declare
  v_nuevo jsonb := to_jsonb(NEW);
  v_viejo jsonb := to_jsonb(OLD);
  v_cambiadas text;
begin
  -- Tanda PR: un socio no puede cambiarse role, active, credits, dni, email, id, full_name
  -- ni created_at. Solo frena a quien llega por la API como socio: rol authenticated sin ser
  -- admin, o anon. service_role, el SQL Editor, cron y las funciones SECURITY DEFINER (corren
  -- como su dueño) pasan igual que antes. SECURITY INVOKER a propósito: current_user es el de
  -- quien escribe.
  select string_agg(c, ', ' order by c) into v_cambiadas
  from unnest(array['id', 'role', 'active', 'credits', 'dni', 'email', 'full_name', 'created_at']) c
  where v_nuevo -> c is distinct from v_viejo -> c;

  if v_cambiadas is null then
    return NEW;
  end if;

  if current_user = 'anon'
     or (current_user = 'authenticated' and not public.is_admin()) then
    raise exception 'No autorizado: estos datos de la cuenta solo los cambia GreenFit (%).', v_cambiadas
      using errcode = '42501', constraint = 'profiles_campos_protegidos';
  end if;

  return NEW;
end;
$fn$;

revoke all on function public.proteger_campos_de_profiles() from public, anon, authenticated;

create trigger profiles_proteger_campos
  before update on public.profiles
  for each row execute function public.proteger_campos_de_profiles();

insert into respaldo.tanda_pr_profiles (objeto, definicion, huella, permisos)
select 'función public.proteger_campos_de_profiles()',
       pg_get_functiondef(p.oid), md5(pg_get_functiondef(p.oid)), coalesce(p.proacl::text, 'NULL')
from pg_proc p
where p.oid = 'public.proteger_campos_de_profiles()'::regprocedure
union all
select 'trigger profiles_proteger_campos',
       pg_get_triggerdef(t.oid), md5(pg_get_triggerdef(t.oid)), null
from pg_trigger t
where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos';

-- ── G6 a G9: después ────────────────────────────────────────────────────────────────
do $despues$
declare
  r record;
  a record;
  f record;
  v_test uuid;
  v_res_dato text; v_msg_dato text;
  v_res_role text; v_msg_role text;
begin
  select * into r from _pr;
  select * into a from _antes;

  -- G6
  select p.prosecdef, pg_get_userbyid(p.proowner) as duenio,
         coalesce(array_to_string(p.proconfig, ','), '') as config, l.lanname
    into f
  from pg_proc p
  join pg_language l on l.oid = p.prolang
  where p.oid = to_regprocedure('public.proteger_campos_de_profiles()');
  if not found or f.prosecdef or f.duenio <> 'postgres' or f.config <> 'search_path=public' or f.lanname <> 'plpgsql' then
    raise exception 'Tanda PR: la función no quedó INVOKER, de postgres, plpgsql y con search_path=public. Se deshace todo.';
  end if;
  if has_function_privilege('anon', 'public.proteger_campos_de_profiles()', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.proteger_campos_de_profiles()', 'EXECUTE')
     or exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                where p.oid = 'public.proteger_campos_de_profiles()'::regprocedure and e.grantee = 0) then
    raise exception 'Tanda PR: la función quedó con EXECUTE para PUBLIC, anon o authenticated. Se deshace todo.';
  end if;

  -- G7: tgtype 19 = por fila (1) + BEFORE (2) + UPDATE (16).
  if not exists (select 1 from pg_trigger t
                 where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos'
                   and t.tgfoid = 'public.proteger_campos_de_profiles()'::regprocedure
                   and t.tgtype = 19 and t.tgenabled = 'O' and not t.tgisinternal) then
    raise exception 'Tanda PR: el trigger no quedó BEFORE UPDATE, por fila y activo. Se deshace todo.';
  end if;

  -- G8
  if pg_temp.pr_huella_triggers() <> a.triggers then
    raise exception 'Tanda PR: cambió algún otro trigger de profiles. Se deshace todo.';
  end if;
  if pg_temp.pr_huella_politicas() <> a.politicas then
    raise exception 'Tanda PR: cambió alguna política de profiles. Se deshace todo.';
  end if;
  if pg_temp.pr_huella_permisos_tabla() <> a.permisos_tabla then
    raise exception 'Tanda PR: cambiaron los permisos o el RLS de profiles. Se deshace todo.';
  end if;
  if pg_temp.pr_huella_otras() <> a.otras then
    raise exception 'Tanda PR: cambió alguna otra función de la base. Se deshace todo.';
  end if;

  -- G9: humo, como el socio de test (cada intento se deshace).
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  begin
    execute 'set local role authenticated';
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    update public.profiles set phone = phone where id = v_test;
    v_res_dato := case when found then 'anda' else 'no actualizó ninguna fila' end;
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then get stacked diagnostics v_res_dato = returned_sqlstate, v_msg_dato = message_text;
  end;
  begin
    execute 'set local role authenticated';
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    update public.profiles set role = 'admin' where id = v_test;
    v_res_role := case when found then 'anda' else 'no actualizó ninguna fila' end;
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then get stacked diagnostics v_res_role = returned_sqlstate, v_msg_role = message_text;
  end;
  if v_res_dato is distinct from 'anda' then
    raise exception 'Tanda PR: con el trigger, el socio de test ya no puede guardar su teléfono (% %). Se deshace todo.',
      v_res_dato, coalesce(v_msg_dato, '');
  end if;
  if v_res_role is distinct from '42501' or v_msg_role not like 'No autorizado:%' then
    raise exception 'Tanda PR: el trigger no frenó al socio de test que se pone role admin (% %). Se deshace todo.',
      v_res_role, coalesce(v_msg_role, '');
  end if;

  raise notice 'Tanda PR aplicada: un socio ya no puede cambiarse role, active, credits, dni, email, id, full_name ni created_at.';
end;
$despues$;

drop function pg_temp.pr_huella_triggers();
drop function pg_temp.pr_huella_politicas();
drop function pg_temp.pr_huella_permisos_tabla();
drop function pg_temp.pr_huella_otras();

commit;
