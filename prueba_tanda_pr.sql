-- =====================================================================================
-- PRUEBA de Tanda PR (supabase_migration_tanda_pr_proteger_profiles.sql). Correr DESPUÉS.
-- Corrida en producción el 03/12/2026: 19 OK, 0 FALLA, 0 SALTEADO.
-- Cuenta de test DNI 44537978 (socio). Admin: b2d1e02b-be8e-43d5-a71d-2864bc51d98c
-- (Administración GreenFit, la única cuenta que no es socio el 03/12/2026).
--
-- NO DEJA NADA EN LA BASE: cada intento va en su propia subtransacción que se deshace SIEMPRE
-- (también el "set local role" y el JWT). No crea filas. Lo único que sobrevive es el log
-- (tabla temporal de la sesión).
--
-- Cómo llega cada uno en la vida real, y cómo se simula acá:
--   PWA (socio)       -> rol authenticated + JWT del socio de test.
--   Admin (Seba)      -> rol authenticated + JWT del admin.
--   Edge Function     -> rol service_role + JWT service_role.
--   SQL Editor        -> postgres, sin JWT.
--   SECURITY DEFINER  -> postgres (su dueño) + JWT del socio que la llamó.
--
-- CASOS
--   (p)  El trigger está (BEFORE UPDATE, por fila, activo); la función es INVOKER y no tiene
--        EXECUTE para PUBLIC, anon ni authenticated.
--   Socio de test, datos personales (tienen que andar):
--   (a1) Mis datos, lo mismo que manda la PWA: phone, domicilio, contacto de emergencia y ficha médica.
--   (a2) Foto: avatar_url.
--   (a3) Mis datos mandando además las ocho protegidas con su MISMO valor.
--   Socio de test, columnas protegidas (42501 nombrando la columna):
--   (b-id) (b-role = 'admin') (b-active) (b-credits) (b-dni) (b-email)
--   (b-full_name = 'Administración GreenFit') (b-created_at, 5 años antes)
--   (b7) teléfono y role juntos -> 42501 (tampoco se guarda el teléfono).
--   Admin:
--   (c1) cambia role, active, credits, dni, email, full_name y created_at del socio de test -> anda.
--   (c2) cambia el id -> el trigger lo deja pasar (lo frena la clave foránea, 23503, como siempre).
--   Los que no son socio:
--   (d1) service_role cambia role y active -> anda.
--   (d2) SQL Editor cambia role y active -> anda.
--   (d3) Una SECURITY DEFINER llamada por el socio (postgres + JWT del socio) cambia active -> anda.
--   (z)  No quedó nada: las filas del socio de test y del admin, iguales a antes.
-- Resultado esperado: 19 OK, 0 FALLA (SALTEADO solo si falta avatar_url o si postgres no puede
-- tomar el rol service_role).
-- =====================================================================================
begin;

drop table if exists pg_temp._log;
create temp table _log (n bigserial primary key, caso text, linea text);

do $prueba$
declare
  c_admin     constant uuid := 'b2d1e02b-be8e-43d5-a71d-2864bc51d98c';
  c_dni_test  constant text := '44537978';
  c_dni_nuevo constant text := '99999971';
  c_mail      constant text := 'pr-prueba@greenfit.invalid';
  c_fn        constant text := 'public.proteger_campos_de_profiles()';
  v_user uuid;
  v_socio jsonb; v_jwt_admin jsonb; v_jwt_srv jsonb;
  v_hay_avatar boolean;
  v_huella_antes text; v_huella_despues text;
  r record;
  v_ok boolean; v_txt text; v_col text;
  v_casos text[] := '{}'; v_oks boolean[] := '{}'; v_textos text[] := '{}';
begin
  -- ── Preparación ───────────────────────────────────────────────────────────────────
  if to_regclass('respaldo.tanda_pr_profiles') is null then
    raise exception 'Falta correr supabase_migration_tanda_pr_proteger_profiles.sql';
  end if;
  select id into v_user from profiles where dni = c_dni_test;
  if v_user is null then
    raise exception 'No existe el perfil con DNI %.', c_dni_test;
  end if;
  if not exists (select 1 from profiles where id = v_user and role = 'socio') then
    raise exception 'La cuenta de test (DNI %) no es socio.', c_dni_test;
  end if;
  if not exists (select 1 from profiles where id = c_admin and role = 'admin') then
    raise exception 'El admin % no existe o no es admin.', c_admin;
  end if;
  if exists (select 1 from profiles where dni = c_dni_nuevo or email = c_mail) then
    raise exception 'El DNI % o el email % ya están usados: elegir otros para la prueba.', c_dni_nuevo, c_mail;
  end if;
  v_hay_avatar := exists (select 1 from information_schema.columns
                          where table_schema = 'public' and table_name = 'profiles' and column_name = 'avatar_url');

  v_socio     := jsonb_build_object('sub', v_user,  'role', 'authenticated');
  v_jwt_admin := jsonb_build_object('sub', c_admin, 'role', 'authenticated');
  v_jwt_srv   := jsonb_build_object('role', 'service_role');

  select md5((select row_to_json(p)::text from profiles p where p.id = v_user)
             || '|' || (select row_to_json(p)::text from profiles p where p.id = c_admin))
    into v_huella_antes;

  -- ── (p) Trigger y permisos ────────────────────────────────────────────────────────
  v_ok := exists (select 1 from pg_trigger t
                  where t.tgrelid = 'public.profiles'::regclass and t.tgname = 'profiles_proteger_campos'
                    and t.tgfoid = to_regprocedure(c_fn) and t.tgtype = 19 and t.tgenabled = 'O')
          and not coalesce((select p.prosecdef from pg_proc p where p.oid = to_regprocedure(c_fn)), true)
          and not has_function_privilege('anon', c_fn, 'EXECUTE')
          and not has_function_privilege('authenticated', c_fn, 'EXECUTE')
          and not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                          where p.oid = to_regprocedure(c_fn) and e.grantee = 0);
  v_casos := v_casos || 'p'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'trigger BEFORE UPDATE por fila y activo; función INVOKER sin EXECUTE para PUBLIC, anon ni authenticated'
    else 'el trigger o los permisos de la función NO quedaron como dice la migración' end;

  -- ── Casos: subtransacción que se deshace al final ─────────────────────────────────
  begin
    -- Corre p_sql con el rol p_rol (null = sin cambiar de rol) y el JWT p_claims (null = sin
    -- JWT), en una subtransacción que se deshace siempre. resultado: 'anda' o el SQLSTATE.
    create function pg_temp.pr_llamar(p_rol text, p_claims jsonb, p_sql text, out resultado text, out valor text)
    language plpgsql as $f$
    begin
      begin
        if p_rol is not null then
          execute format('set local role %I', p_rol);
        end if;
        perform set_config('request.jwt.claims', coalesce(p_claims::text, ''), true);
        execute p_sql into valor;
        resultado := 'anda';
        raise exception 'DESHACER' using errcode = 'P0999';
      exception
        when sqlstate 'P0999' then null;
        when others then
          get stacked diagnostics resultado = returned_sqlstate, valor = message_text;
      end;
    end $f$;

    create function pg_temp.pr_txt(p_resultado text, p_valor text) returns text
    language sql immutable as $f$
      select case when p_resultado = 'anda' then 'anduvo, ' || coalesce('actualizó ' || p_valor, 'NO actualizó ninguna fila')
                  else format('error %s: %s', p_resultado, p_valor) end
    $f$;

    -- (a1) Mis datos, igual que la PWA.
    select * into r from pg_temp.pr_llamar('authenticated', v_socio, format(
      'update public.profiles set phone = %L, domicilio = %L, emergency_contact_name = %L,
              emergency_contact_phone = %L, medical_notes = %L
       where id = %L returning id::text',
      '2610000000', 'PRUEBA PR', 'PRUEBA PR', '2610000001', 'PRUEBA PR', v_user));
    v_casos := v_casos || 'a1'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
    v_textos := v_textos || ('socio: Mis datos (teléfono, domicilio, emergencia, ficha médica) -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    -- (a2) Foto.
    if not v_hay_avatar then
      v_casos := v_casos || 'a2'::text; v_oks := v_oks || null::boolean;
      v_textos := v_textos || 'profiles no tiene avatar_url'::text;
    else
      select * into r from pg_temp.pr_llamar('authenticated', v_socio, format(
        'update public.profiles set avatar_url = %L where id = %L returning id::text',
        'https://prueba-pr.invalid/foto.png', v_user));
      v_casos := v_casos || 'a2'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
      v_textos := v_textos || ('socio: foto (avatar_url) -> ' || pg_temp.pr_txt(r.resultado, r.valor));
    end if;

    -- (a3) Mis datos + las protegidas con su mismo valor.
    select * into r from pg_temp.pr_llamar('authenticated', v_socio, format(
      'update public.profiles set phone = %L, id = id, role = role, active = active, credits = credits,
              dni = dni, email = email, full_name = full_name, created_at = created_at
       where id = %L returning id::text', '2610000000', v_user));
    v_casos := v_casos || 'a3'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
    v_textos := v_textos || ('socio: teléfono + las ocho protegidas sin cambiar -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    -- (b-...) Cada columna protegida por separado.
    for v_col, v_txt in
      select * from (values
        ('id',         'id = gen_random_uuid()'),
        ('role',       'role = ''admin'''),
        ('active',     'active = not coalesce(active, true)'),
        ('credits',    'credits = coalesce(credits, 0) + 100'),
        ('dni',        format('dni = %L', c_dni_nuevo)),
        ('email',      format('email = %L', c_mail)),
        ('full_name',  'full_name = ''Administración GreenFit'''),
        ('created_at', 'created_at = coalesce(created_at, now()) - interval ''5 years''')
      ) x(col, sentencia)
    loop
      select * into r from pg_temp.pr_llamar('authenticated', v_socio, format(
        'update public.profiles set %s where id = %L returning id::text', v_txt, v_user));
      v_casos := v_casos || ('b-' || v_col);
      v_oks := v_oks || (r.resultado = '42501' and r.valor like 'No autorizado:%(' || v_col || ').');
      v_textos := v_textos || ('socio se cambia ' || v_col || ' -> ' || pg_temp.pr_txt(r.resultado, r.valor));
    end loop;

    -- (b7) Teléfono y role juntos.
    select * into r from pg_temp.pr_llamar('authenticated', v_socio, format(
      'update public.profiles set phone = %L, role = %L where id = %L returning id::text',
      '2610000000', 'admin', v_user));
    v_casos := v_casos || 'b7'::text;
    v_oks := v_oks || (r.resultado = '42501' and r.valor like 'No autorizado:%(role).');
    v_textos := v_textos || ('socio: teléfono + role admin en el mismo guardado -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    -- (c1) Admin cambia todo menos el id.
    select * into r from pg_temp.pr_llamar('authenticated', v_jwt_admin, format(
      'update public.profiles set role = %L, active = not coalesce(active, true), credits = coalesce(credits, 0) + 100,
              dni = %L, email = %L, full_name = %L, created_at = coalesce(created_at, now()) - interval ''1 day''
       where id = %L returning id::text', 'admin', c_dni_nuevo, c_mail, 'PRUEBA PR', v_user));
    v_casos := v_casos || 'c1'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
    v_textos := v_textos || ('admin cambia role, active, credits, dni, email, full_name y created_at del socio de test -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    -- (c2) Admin cambia el id.
    select * into r from pg_temp.pr_llamar('authenticated', v_jwt_admin, format(
      'update public.profiles set id = gen_random_uuid() where id = %L returning id::text', v_user));
    v_casos := v_casos || 'c2'::text; v_oks := v_oks || (r.resultado in ('anda', '23503'));
    v_textos := v_textos || ('admin cambia el id -> ' || pg_temp.pr_txt(r.resultado, r.valor)
                             || ' (vale anda o 23503: lo que importa es que no sea el 42501 del trigger)');

    -- (d1) service_role.
    select * into r from pg_temp.pr_llamar('service_role', v_jwt_srv, format(
      'update public.profiles set role = %L, active = not coalesce(active, true) where id = %L returning id::text',
      'admin', v_user));
    if r.resultado = '42501' and r.valor like 'permission denied to set role%' then
      v_casos := v_casos || 'd1'::text; v_oks := v_oks || null::boolean;
      v_textos := v_textos || ('postgres no puede tomar el rol service_role en el SQL Editor: ' || r.valor);
    else
      v_casos := v_casos || 'd1'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
      v_textos := v_textos || ('service_role cambia role y active -> ' || pg_temp.pr_txt(r.resultado, r.valor));
    end if;

    -- (d2) SQL Editor.
    select * into r from pg_temp.pr_llamar(null, null, format(
      'update public.profiles set role = %L, active = not coalesce(active, true) where id = %L returning id::text',
      'admin', v_user));
    v_casos := v_casos || 'd2'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
    v_textos := v_textos || ('SQL Editor (sin JWT) cambia role y active -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    -- (d3) SECURITY DEFINER llamada por el socio.
    select * into r from pg_temp.pr_llamar(null, v_socio, format(
      'update public.profiles set active = not coalesce(active, true) where id = %L returning id::text', v_user));
    v_casos := v_casos || 'd3'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = v_user::text);
    v_textos := v_textos || ('función SECURITY DEFINER (postgres) con el JWT del socio cambia active -> ' || pg_temp.pr_txt(r.resultado, r.valor));

    raise exception 'FIN_CASOS_PR';
  exception when others then
    if sqlerrm <> 'FIN_CASOS_PR' then
      v_casos := v_casos || '!'::text; v_oks := v_oks || false;
      v_textos := v_textos || ('ERROR inesperado preparando los casos: ' || sqlerrm);
    end if;
  end;

  -- ── (z) Ya deshecha la subtransacción: no quedó nada ───────────────────────────────
  select md5((select row_to_json(p)::text from profiles p where p.id = v_user)
             || '|' || (select row_to_json(p)::text from profiles p where p.id = c_admin))
    into v_huella_despues;
  v_ok := v_huella_despues = v_huella_antes
          and not exists (select 1 from profiles where dni = c_dni_nuevo or email = c_mail)
          and to_regprocedure('pg_temp.pr_llamar(text, jsonb, text)') is null;
  v_casos := v_casos || 'z'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'las filas del socio de test y del admin quedaron iguales; ningún perfil con el DNI o el email de prueba'
    else 'QUEDÓ ALGO de la prueba o cambió la fila del socio de test o del admin' end;

  insert into pg_temp._log (caso, linea)
  select u.caso,
         case when u.ok is null then 'SALTEADO  ' when u.ok then 'OK        ' else 'FALLA     ' end
         || '(' || u.caso || ') ' || u.texto
  from unnest(v_casos, v_oks, v_textos) with ordinality as u(caso, ok, texto, i)
  order by u.i;
end;
$prueba$;

insert into _log (caso, linea)
select 'RESUMEN', format('%s OK, %s FALLA, %s SALTEADO',
  count(*) filter (where linea like 'OK%'), count(*) filter (where linea like 'FALLA%'),
  count(*) filter (where linea like 'SALTEADO%'))
from _log;

commit;

select caso, linea from pg_temp._log order by n;
