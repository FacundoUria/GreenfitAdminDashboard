-- =====================================================================================
-- PRUEBA de Tanda CD (supabase_migration_tanda_cd_cambio_dni.sql). Correr DESPUÉS.
-- Corrida en producción el 03/12/2026: 28 OK, 0 FALLA, 1 SALTEADO (c13, esperado: no hay
-- ningún login N@greenfit.com sin ficha ni profile).
-- Cuenta de test DNI 44537978 (socio). Admin: b2d1e02b-be8e-43d5-a71d-2864bc51d98c.
-- DNIs de prueba: 99999961, 99999962, 99999963 (la QUERY 6 los da libres).
--
-- NO DEJA NADA EN LA BASE: cada intento va en su propia subtransacción que se deshace SIEMPRE
-- (también el "set local role", el JWT, las fichas de prueba y los pedidos de cuenta que quedan
-- en la cola de pg_net). Lo único que sobrevive es el log (tabla temporal de la sesión).
-- Único rastro: el contador de ids de socios salta 2 números (las secuencias no se deshacen;
-- igual que en las pruebas de DNI obligatorio y DNI-C). No deja ninguna fila.
-- Algunos casos cambian por un momento la fila del admin o del socio de test (para armar una
-- cuenta duplicada o un DNI ocupado); también se deshacen y el caso (z) lo comprueba.
-- Lo que NO se puede probar en SQL: cambiar el login (es auth, solo con la API oficial). Eso
-- lo cubre la prueba de punta a punta desde el panel con la cuenta de test.
--
-- CASOS
--   (p)  Funciones nuevas DEFINER de postgres, search_path=public, EXECUTE solo service_role;
--        handle_socio_dni_upsert con la línea nueva antes de leer la clave; DNI-C intacta.
--   Quién puede llamar:
--   (g1) socio (authenticated) llama a chequear            -> 42501 permission denied
--   (g2) admin (authenticated) llama a aplicar             -> 42501 permission denied
--   (g3) anon llama a chequear                             -> 42501 permission denied
--   (g4) una DEFINER con el JWT del admin llama a chequear -> 42501 No autorizado (guarda de JWT)
--   (g5) service_role con p_admin_id = el socio de test    -> 42501 quien pide no es admin
--   (g6) service_role (como la Edge Function), admin       -> ok
--   cambio_dni_chequear (SQL Editor, admin):
--   (c1) '12.345.678' -> formato      (c2) '12345' -> formato      (c3) 44537978 -> mismo_dni
--   (c4) ficha que no existe -> socio_no_existe
--   (c5) 99999961 -> ok, con el user_id y el DNI viejo de la cuenta de test
--   (c6) 99999962 con otra ficha (de prueba) que ya lo tiene -> dni_en_otra_ficha
--   (c7) esa ficha de prueba (sin cuenta) -> sin_cuenta
--   (c8) 99999962 en el profile de otra cuenta (dni) -> dni_en_otra_cuenta
--   (c9) 99999962@greenfit.com como email de otra cuenta -> dni_en_otra_cuenta
--   (c10) dos cuentas con el DNI 44537978 -> cuenta_duplicada (o la base ni lo permite)
--   (c11) la cuenta de test no es socio -> cuenta_no_socio
--   (c12) una ficha histórica sin DNI válido -> socio_sin_dni_valido (SALTEADO si no hay)
--   (c13) un login N@greenfit.com sin ficha ni profile con N -> dni_en_otro_login (SALTEADO si
--         no hay ninguno: es lo esperado si la QUERY 5 dio todo en 0)
--   cambio_dni_aplicar:
--   (a1) sin el paso 1 (el login sigue con el DNI viejo) -> CAMBIO_DNI:login_sin_cambiar
--   (a2) con el DNI viejo equivocado -> CAMBIO_DNI:datos_cambiaron
--   (a3) con el user_id de otra cuenta -> CAMBIO_DNI:datos_cambiaron
--   (a4) otra ficha tomó el DNI nuevo entre chequear y aplicar -> CAMBIO_DNI:dni_en_otra_ficha
--   El corazón del cambio (lo que hace aplicar después del chequeo):
--   (x1) profile y después ficha -> DNI-C lo deja pasar, no se pide otra cuenta, mismo id,
--        no cambia nada más
--   (x2) control: solo la ficha (el camino de siempre) -> DNI-C lo sigue frenando
--   (x3) control: ficha nueva sin cuenta -> SÍ se pide la cuenta (la línea nueva no rompe altas)
--   (x4) ficha nueva con un DNI que ya tiene cuenta -> NO se pide otra
--   (z)  No quedó nada.
-- Resultado esperado: 29 casos, OK salvo (c12)/(c13), que pueden dar SALTEADO. 0 FALLA.
-- =====================================================================================
begin;

drop table if exists pg_temp._log;
create temp table _log (n bigserial primary key, caso text, linea text);

-- Cuántos pedidos de la cola de pg_net (sin mandar todavía) mencionan p_texto.
create function pg_temp.cd_cola(p_texto text) returns bigint
language plpgsql as $f$
declare
  v_n bigint;
begin
  if (select c.data_type from information_schema.columns c
      where c.table_schema = 'net' and c.table_name = 'http_request_queue' and c.column_name = 'body') = 'bytea' then
    select count(*) into v_n from net.http_request_queue q
    where position(convert_to(p_texto, 'UTF8') in coalesce(q.body, ''::bytea)) > 0;
  else
    execute 'select count(*) from net.http_request_queue q where position($1 in coalesce(q.body::text, '''')) > 0'
      into v_n using p_texto;
  end if;
  return v_n;
end $f$;

do $prueba$
declare
  c_admin     constant uuid := 'b2d1e02b-be8e-43d5-a71d-2864bc51d98c';
  c_dni_test  constant text := '44537978';
  c_ficha_sql constant text := $s$insert into public.socios (nombre, apellido, dni, email, estado)
                                   values ('Prueba', 'CD', %L, 'prueba-cd@greenfit.test', 'Activo')$s$;
  v_user uuid;
  v_test bigint;
  v_socio jsonb; v_jwt_admin jsonb; v_jwt_srv jsonb;
  v_email_profile text;
  v_huella_antes text; v_huella_despues text;
  v_fn text; v_src text;
  v_cand bigint; v_cand_txt text;
  r record; q record; j jsonb;
  v_ok boolean; v_txt text;
  v_casos text[] := '{}'; v_oks boolean[] := '{}'; v_textos text[] := '{}';
begin
  -- ── Preparación ───────────────────────────────────────────────────────────────────
  if to_regclass('respaldo.tanda_cd_funciones') is null then
    raise exception 'Falta correr supabase_migration_tanda_cd_cambio_dni.sql';
  end if;
  if (select count(*) from socios where dni = c_dni_test) <> 1 then
    raise exception 'No hay exactamente una ficha con DNI %.', c_dni_test;
  end if;
  select id into v_test from socios where dni = c_dni_test;
  if (select count(*) from profiles where dni = c_dni_test) <> 1 then
    raise exception 'No hay exactamente una cuenta con DNI %.', c_dni_test;
  end if;
  select id, email into v_user, v_email_profile from profiles where dni = c_dni_test and role = 'socio';
  if v_user is null then
    raise exception 'La cuenta de test (DNI %) no es socio.', c_dni_test;
  end if;
  if not exists (select 1 from auth.users u where u.id = v_user and lower(u.email) = c_dni_test || '@greenfit.com') then
    raise exception 'El login de la cuenta de test no es %@greenfit.com.', c_dni_test;
  end if;
  if not exists (select 1 from profiles where id = c_admin and role = 'admin') then
    raise exception 'El admin % no existe o no es admin.', c_admin;
  end if;
  if exists (select 1 from socios s where regexp_replace(coalesce(s.dni, ''), '\D', '', 'g') in ('99999961', '99999962', '99999963'))
     or exists (select 1 from profiles p where p.dni in ('99999961', '99999962', '99999963')
                   or lower(p.email) in ('99999961@greenfit.com', '99999962@greenfit.com', '99999963@greenfit.com'))
     or exists (select 1 from auth.users u
                where lower(u.email) in ('99999961@greenfit.com', '99999962@greenfit.com', '99999963@greenfit.com')) then
    raise exception 'Alguno de los DNIs de prueba 99999961/62/63 ya está usado: elegir otros.';
  end if;
  if to_regclass('net.http_request_queue') is null then
    raise exception 'No existe net.http_request_queue (pg_net).';
  end if;

  v_socio     := jsonb_build_object('sub', v_user,  'role', 'authenticated');
  v_jwt_admin := jsonb_build_object('sub', c_admin, 'role', 'authenticated');
  v_jwt_srv   := jsonb_build_object('role', 'service_role');

  select md5(coalesce((select row_to_json(s)::text from socios s where s.id = v_test), 'x')
             || '|' || coalesce((select row_to_json(p)::text from profiles p where p.id = v_user), 'x')
             || '|' || coalesce((select row_to_json(p)::text from profiles p where p.id = c_admin), 'x')
             || '|' || coalesce((select u.email || '|' || coalesce(u.raw_user_meta_data::text, '')
                                 from auth.users u where u.id = v_user), 'x'))
    into v_huella_antes;

  -- ── (p) Funciones y permisos ──────────────────────────────────────────────────────
  v_ok := true;
  foreach v_fn in array array['public.cambio_dni_chequear(uuid, bigint, text)',
                              'public.cambio_dni_aplicar(uuid, bigint, uuid, text, text)'] loop
    v_ok := v_ok
      and coalesce((select p.prosecdef and pg_get_userbyid(p.proowner) = 'postgres'
                           and coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=public'
                    from pg_proc p where p.oid = to_regprocedure(v_fn)), false)
      and has_function_privilege('service_role', v_fn, 'EXECUTE')
      and not has_function_privilege('anon', v_fn, 'EXECUTE')
      and not has_function_privilege('authenticated', v_fn, 'EXECUTE')
      and not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                      where p.oid = to_regprocedure(v_fn) and e.grantee = 0);
  end loop;
  select prosrc into v_src from pg_proc where oid = to_regprocedure('public.handle_socio_dni_upsert()');
  v_ok := v_ok
    and position('if exists (select 1 from public.profiles p where p.dni = NEW.dni) then' in coalesce(v_src, '')) > 0
    and position('if exists (select 1 from public.profiles p where p.dni = NEW.dni) then' in v_src)
        < position('select decrypted_secret into v_service_key' in v_src)
    and position('socios_dni_con_cuenta' in coalesce(pg_get_functiondef(to_regprocedure('public.validar_dni_socio()')), '')) > 0
    and exists (select 1 from pg_trigger t where t.tgrelid = 'public.socios'::regclass
                  and t.tgname = 'socios_validar_dni' and t.tgenabled = 'O')
    and exists (select 1 from pg_trigger t where t.tgrelid = 'public.socios'::regclass
                  and t.tgname = 'on_socio_dni_upsert' and t.tgenabled = 'O');
  v_casos := v_casos || 'p'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'chequear y aplicar: DEFINER de postgres, search_path=public, EXECUTE solo service_role; handle_socio_dni_upsert con la línea nueva antes de leer la clave; DNI-C y los dos triggers de socios activos'
    else 'las funciones, sus permisos, la línea nueva o los triggers de socios NO quedaron como dice la migración' end;

  -- ── Casos: subtransacción que se deshace al final ─────────────────────────────────
  begin
    -- Corre p_prep (como postgres) y después p_sql con el rol p_rol (null = sin cambiar de rol)
    -- y el JWT p_claims (null = sin JWT), en una subtransacción que se deshace siempre.
    -- resultado: 'anda' o el SQLSTATE; valor: lo que devolvió p_sql o el mensaje de error.
    create function pg_temp.cd_llamar(p_rol text, p_claims jsonb, p_sql text, p_prep text[] default null,
                                      out resultado text, out valor text)
    language plpgsql as $f$
    declare
      v_s text;
    begin
      begin
        foreach v_s in array coalesce(p_prep, '{}'::text[]) loop
          execute v_s;
        end loop;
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

    -- Corre p_sql y devuelve 'anduvo' o 'SQLSTATE mensaje' (para meter un error adentro de un caso).
    create function pg_temp.cd_intentar(p_sql text) returns text
    language plpgsql as $f$
    begin
      execute p_sql;
      return 'anduvo';
    exception when others then
      return sqlstate || ' ' || sqlerrm;
    end $f$;

    create function pg_temp.cd_txt(p_resultado text, p_valor text) returns text
    language sql immutable as $f$
      select case when p_resultado = 'anda' then 'devolvió ' || coalesce(p_valor, 'null')
                  else format('error %s: %s', p_resultado, p_valor) end
    $f$;

    -- El jsonb que devolvió p_sql, o null si dio error (nunca falla).
    create function pg_temp.cd_json(p_resultado text, p_valor text) returns jsonb
    language plpgsql as $f$
    begin
      if p_resultado is distinct from 'anda' or p_valor is null then
        return null;
      end if;
      return p_valor::jsonb;
    exception when others then
      return null;
    end $f$;

    -- (g1) socio llama a chequear.
    select * into r from pg_temp.cd_llamar('authenticated', v_socio, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'));
    v_casos := v_casos || 'g1'::text; v_oks := v_oks || (r.resultado = '42501' and r.valor like 'permission denied%');
    v_textos := v_textos || ('socio (authenticated) llama a cambio_dni_chequear -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (g2) admin llama a aplicar directo (se saltearía el paso 1).
    select * into r from pg_temp.cd_llamar('authenticated', v_jwt_admin, format(
      'select public.cambio_dni_aplicar(%L, %s, %L, %L, %L)::text', c_admin, v_test, v_user, c_dni_test, '99999961'));
    v_casos := v_casos || 'g2'::text; v_oks := v_oks || (r.resultado = '42501' and r.valor like 'permission denied%');
    v_textos := v_textos || ('admin (authenticated) llama a cambio_dni_aplicar -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (g3) anon.
    select * into r from pg_temp.cd_llamar('anon', jsonb_build_object('role', 'anon'), format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'));
    v_casos := v_casos || 'g3'::text; v_oks := v_oks || (r.resultado = '42501' and r.valor like 'permission denied%');
    v_textos := v_textos || ('anon llama a cambio_dni_chequear -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (g4) postgres + JWT del admin (como si otra función DEFINER la llamara desde la app).
    select * into r from pg_temp.cd_llamar(null, v_jwt_admin, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'));
    v_casos := v_casos || 'g4'::text; v_oks := v_oks || (r.resultado = '42501' and r.valor like 'No autorizado: el DNI%');
    v_textos := v_textos || ('DEFINER con el JWT del admin llama a chequear -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (g5) JWT de service_role pero p_admin_id es el socio de test.
    select * into r from pg_temp.cd_llamar(null, v_jwt_srv, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', v_user, v_test, '99999961'));
    v_casos := v_casos || 'g5'::text; v_oks := v_oks || (r.resultado = '42501' and r.valor like 'No autorizado: quien pide%');
    v_textos := v_textos || ('service_role con p_admin_id = socio de test -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (g6) service_role de verdad (rol + JWT), como la Edge Function.
    select * into r from pg_temp.cd_llamar('service_role', v_jwt_srv, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'));
    v_casos := v_casos || 'g6'::text;
    if r.resultado = '42501' and r.valor like 'permission denied to set role%' then
      v_oks := v_oks || null::boolean;
      v_textos := v_textos || ('postgres no puede tomar el rol service_role en el SQL Editor: ' || r.valor);
    else
      v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'ok' = 'true', false);
      v_textos := v_textos || ('service_role (Edge Function) llama a chequear -> ' || pg_temp.cd_txt(r.resultado, r.valor));
    end if;

    -- (c1) a (c4): formato, mismo DNI, ficha que no existe.
    for q in
      select x.caso, x.dni, x.motivo, case when x.caso = 'c4' then -1::bigint else v_test end as socio
      from (values ('c1', '12.345.678', 'formato'), ('c2', '12345', 'formato'),
                   ('c3', c_dni_test, 'mismo_dni'), ('c4', '99999961', 'socio_no_existe')) x(caso, dni, motivo)
    loop
      select * into r from pg_temp.cd_llamar(null, null, format(
        'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, q.socio, q.dni));
      v_casos := v_casos || q.caso::text;
      v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = q.motivo, false);
      v_textos := v_textos || format('chequear %s a %s (esperado %s) -> %s',
        case when q.socio = -1 then 'una ficha que no existe' else 'la ficha de test' end, q.dni, q.motivo,
        pg_temp.cd_txt(r.resultado, r.valor));
    end loop;

    -- (c5) DNI libre.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'));
    j := pg_temp.cd_json(r.resultado, r.valor);
    v_ok := coalesce(j ->> 'ok' = 'true'
                     and j ->> 'user_id' = v_user::text
                     and j ->> 'dni_viejo' = c_dni_test
                     and j ->> 'dni_nuevo' = '99999961'
                     and j ->> 'login_ya_nuevo' = 'false', false);
    v_casos := v_casos || 'c5'::text; v_oks := v_oks || v_ok;
    v_textos := v_textos || ('chequear la ficha de test a 99999961 (esperado ok, su user_id, dni_viejo 44537978) -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (c6) (c7) (a4) (x3): una ficha de prueba SIN cuenta con 99999962.
    select * into r from pg_temp.cd_llamar(null, null,
      format($s$select jsonb_build_object(
                  'cola',       pg_temp.cd_cola('99999962@greenfit.com'),
                  'otra_ficha', public.cambio_dni_chequear(%1$L, %2$s, '99999962') ->> 'motivo',
                  'sin_cuenta', public.cambio_dni_chequear(%1$L, (select id from public.socios where dni = '99999962'), '99999963') ->> 'motivo',
                  'aplicar',    pg_temp.cd_intentar(format('select public.cambio_dni_aplicar(%%L, %%s, %%L, %%L, %%L)',
                                                           %1$L, %2$s, %3$L, %4$L, '99999962')))::text$s$,
             c_admin, v_test, v_user, c_dni_test),
      array[format(c_ficha_sql, '99999962')]);
    j := coalesce(pg_temp.cd_json(r.resultado, r.valor), '{}'::jsonb);
    v_casos := v_casos || 'c6'::text; v_oks := v_oks || coalesce(j ->> 'otra_ficha' = 'dni_en_otra_ficha', false);
    v_textos := v_textos || ('chequear la ficha de test a 99999962 con otra ficha que ya lo tiene -> '
                             || coalesce(j ->> 'otra_ficha', pg_temp.cd_txt(r.resultado, r.valor)));
    v_casos := v_casos || 'c7'::text; v_oks := v_oks || coalesce(j ->> 'sin_cuenta' = 'sin_cuenta', false);
    v_textos := v_textos || ('chequear esa ficha de prueba (sin cuenta) -> '
                             || coalesce(j ->> 'sin_cuenta', pg_temp.cd_txt(r.resultado, r.valor)));
    v_casos := v_casos || 'a4'::text; v_oks := v_oks || coalesce(j ->> 'aplicar' like 'P0001 CAMBIO_DNI:dni_en_otra_ficha%', false);
    v_textos := v_textos || ('aplicar a 99999962 cuando otra ficha lo tomó -> '
                             || coalesce(j ->> 'aplicar', pg_temp.cd_txt(r.resultado, r.valor)));
    v_casos := v_casos || 'x3'::text; v_oks := v_oks || coalesce((j ->> 'cola')::bigint >= 1, false);
    v_textos := v_textos || ('control: alta de ficha SIN cuenta -> pedidos de cuenta en la cola para 99999962@greenfit.com: '
                             || coalesce(j ->> 'cola', pg_temp.cd_txt(r.resultado, r.valor)) || ' (tiene que ser 1 o más)');

    -- (c8) 99999962 en el profile de otra cuenta.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999962'),
      array[format('update public.profiles set dni = %L where id = %L', '99999962', c_admin)]);
    v_casos := v_casos || 'c8'::text; v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'dni_en_otra_cuenta', false);
    v_textos := v_textos || ('chequear a 99999962 con otra cuenta que tiene ese DNI -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (c9) 99999962@greenfit.com como email de otra cuenta.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999962'),
      array[format('update public.profiles set email = %L where id = %L', '99999962@greenfit.com', c_admin)]);
    v_casos := v_casos || 'c9'::text; v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'dni_en_otra_cuenta', false);
    v_textos := v_textos || ('chequear a 99999962 con otra cuenta que tiene ese email -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (c10) dos cuentas con el DNI de test.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'),
      array[format('update public.profiles set dni = %L where id = %L', c_dni_test, c_admin)]);
    v_casos := v_casos || 'c10'::text;
    if r.resultado = '23505' then
      v_oks := v_oks || true;
      v_textos := v_textos || ('dos cuentas con el DNI 44537978 -> la base no lo permite (profiles.dni es único): ' || r.valor);
    else
      v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'cuenta_duplicada', false);
      v_textos := v_textos || ('chequear con dos cuentas con el DNI 44537978 -> ' || pg_temp.cd_txt(r.resultado, r.valor));
    end if;

    -- (c11) la cuenta de test no es socio.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, '99999961'),
      array[format('update public.profiles set role = %L where id = %L', 'admin', v_user)]);
    v_casos := v_casos || 'c11'::text; v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'cuenta_no_socio', false);
    v_textos := v_textos || ('chequear con la cuenta de test como admin -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (c12) ficha histórica sin DNI válido (solo lectura; SALTEADO si no hay).
    select s.id into v_cand from socios s
    where (s.dni is null or s.dni !~ '^\d{6,10}$') and coalesce(s.dni, '') <> '445379789'
    order by s.id limit 1;
    v_casos := v_casos || 'c12'::text;
    if v_cand is null then
      v_oks := v_oks || null::boolean;
      v_textos := v_textos || 'no hay fichas sin DNI válido para probar socio_sin_dni_valido'::text;
    else
      select * into r from pg_temp.cd_llamar(null, null, format(
        'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_cand, '99999961'));
      v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'socio_sin_dni_valido', false);
      v_textos := v_textos || ('chequear una ficha histórica sin DNI válido -> ' || pg_temp.cd_txt(r.resultado, r.valor));
    end if;

    -- (c13) un login N@greenfit.com sin ficha ni profile con N (solo lectura; SALTEADO si no hay).
    select x.n into v_cand_txt
    from (select substring(lower(u.email) from '^(\d{6,10})@greenfit\.com$') as n, u.id
          from auth.users u where u.id <> v_user) x
    where x.n is not null and x.n not in ('445379789', c_dni_test)
      and not exists (select 1 from socios s where regexp_replace(coalesce(s.dni, ''), '\D', '', 'g') = x.n)
      and not exists (select 1 from profiles p
                      where p.id <> v_user and (p.dni = x.n or lower(p.email) = x.n || '@greenfit.com'))
    limit 1;
    v_casos := v_casos || 'c13'::text;
    if v_cand_txt is null then
      v_oks := v_oks || null::boolean;
      v_textos := v_textos || 'no hay ningún login N@greenfit.com sin ficha ni profile con N (lo esperado si la QUERY 5 dio 0)'::text;
    else
      select * into r from pg_temp.cd_llamar(null, null, format(
        'select public.cambio_dni_chequear(%L, %s, %L)::text', c_admin, v_test, v_cand_txt));
      v_oks := v_oks || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo' = 'dni_en_otro_login', false);
      v_textos := v_textos || ('chequear a un DNI que es el login de otra cuenta (sin ficha ni profile) -> '
                               || case when r.resultado = 'anda' then 'motivo ' || coalesce(pg_temp.cd_json(r.resultado, r.valor) ->> 'motivo', 'ok')
                                       else pg_temp.cd_txt(r.resultado, r.valor) end);
    end if;

    -- (a1) aplicar sin el paso 1.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_aplicar(%L, %s, %L, %L, %L)::text', c_admin, v_test, v_user, c_dni_test, '99999961'));
    v_casos := v_casos || 'a1'::text; v_oks := v_oks || coalesce(r.resultado = 'P0001' and r.valor = 'CAMBIO_DNI:login_sin_cambiar', false);
    v_textos := v_textos || ('aplicar sin cambiar antes el login -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (a2) DNI viejo equivocado.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_aplicar(%L, %s, %L, %L, %L)::text', c_admin, v_test, v_user, '11111111', '99999961'));
    v_casos := v_casos || 'a2'::text; v_oks := v_oks || coalesce(r.resultado = 'P0001' and r.valor = 'CAMBIO_DNI:datos_cambiaron', false);
    v_textos := v_textos || ('aplicar con el DNI viejo equivocado -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (a3) user_id de otra cuenta.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'select public.cambio_dni_aplicar(%L, %s, %L, %L, %L)::text', c_admin, v_test, c_admin, c_dni_test, '99999961'));
    v_casos := v_casos || 'a3'::text; v_oks := v_oks || coalesce(r.resultado = 'P0001' and r.valor = 'CAMBIO_DNI:datos_cambiaron', false);
    v_textos := v_textos || ('aplicar con el user_id de otra cuenta -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (x1) El corazón: lo mismo que hace aplicar después de chequear (sin el login, que es auth).
    j := jsonb_build_object('p', (select to_jsonb(p) from profiles p where p.id = v_user),
                            's', (select to_jsonb(s) from socios s where s.id = v_test));
    select * into r from pg_temp.cd_llamar(null, null, format(
      $s$select jsonb_build_object(
           'p', (select to_jsonb(p) from public.profiles p where p.id = %1$L),
           's', (select to_jsonb(s) from public.socios s where s.id = %2$s),
           'cola', pg_temp.cd_cola('99999961@greenfit.com'),
           'cuentas_con_el_viejo', (select count(*) from public.profiles where dni = %3$L),
           'cuentas_con_el_nuevo', (select count(*) from public.profiles where dni = '99999961'))::text$s$,
      v_user, v_test, c_dni_test),
      array[format($s$update public.profiles
                         set dni = '99999961',
                             email = case when lower(email) = %L then '99999961@greenfit.com' else email end
                       where id = %L$s$, c_dni_test || '@greenfit.com', v_user),
            format($s$update public.socios set dni = '99999961' where id = %s$s$, v_test)]);
    if pg_temp.cd_json(r.resultado, r.valor) is not null then
      declare
        d jsonb := pg_temp.cd_json(r.resultado, r.valor);
        v_cambio_p text; v_cambio_s text;
      begin
        select coalesce(string_agg(k, ',' order by k), '') into v_cambio_p
        from jsonb_object_keys(j -> 'p') k where (j -> 'p' -> k) is distinct from (d -> 'p' -> k);
        select coalesce(string_agg(k, ',' order by k), '') into v_cambio_s
        from jsonb_object_keys(j -> 's') k where (j -> 's' -> k) is distinct from (d -> 's' -> k);
        v_ok := coalesce(d -> 'p' ->> 'dni' = '99999961'
                and d -> 's' ->> 'dni' = '99999961'
                and d -> 'p' ->> 'id' = v_user::text
                and d -> 's' ->> 'id' = v_test::text
                and (d ->> 'cola')::bigint = 0
                and (d ->> 'cuentas_con_el_viejo')::bigint = 0
                and (d ->> 'cuentas_con_el_nuevo')::bigint = 1
                and v_cambio_p in ('dni', 'dni,email')
                and (lower(coalesce(v_email_profile, '')) <> c_dni_test || '@greenfit.com'
                     or d -> 'p' ->> 'email' = '99999961@greenfit.com')
                and v_cambio_s in ('dni', 'dni,updated_at'), false);
        v_txt := format('cambió en el profile: %s; en la ficha: %s; pedidos de cuenta para 99999961: %s; cuentas con el DNI viejo: %s, con el nuevo: %s',
                        v_cambio_p, v_cambio_s, d ->> 'cola', d ->> 'cuentas_con_el_viejo', d ->> 'cuentas_con_el_nuevo');
      end;
    else
      v_ok := false;
      v_txt := pg_temp.cd_txt(r.resultado, r.valor);
    end if;
    v_casos := v_casos || 'x1'::text; v_oks := v_oks || v_ok;
    v_textos := v_textos || ('profile y después ficha a 99999961 (DNI-C lo deja pasar, no se pide otra cuenta, mismo id, nada más cambia) -> ' || v_txt);

    -- (x2) Control: solo la ficha, como hasta hoy.
    select * into r from pg_temp.cd_llamar(null, null, format(
      'update public.socios set dni = %L where id = %s returning id::text', '99999961', v_test));
    v_casos := v_casos || 'x2'::text; v_oks := v_oks || (r.resultado = '23514' and r.valor like 'Este socio ya tiene cuenta en la app%');
    v_textos := v_textos || ('control: cambiar solo la ficha (camino de siempre) -> ' || pg_temp.cd_txt(r.resultado, r.valor));

    -- (x4) Ficha nueva con un DNI que ya tiene cuenta (el profile de test pasa por un momento a 99999963).
    select * into r from pg_temp.cd_llamar(null, null,
      'select pg_temp.cd_cola(''99999963@greenfit.com'')::text',
      array[format('update public.profiles set dni = %L where id = %L', '99999963', v_user),
            format(c_ficha_sql, '99999963')]);
    v_casos := v_casos || 'x4'::text; v_oks := v_oks || (r.resultado = 'anda' and r.valor = '0');
    v_textos := v_textos || ('alta de ficha con un DNI que ya tiene cuenta -> pedidos de cuenta para 99999963@greenfit.com: '
                             || pg_temp.cd_txt(r.resultado, r.valor) || ' (tiene que ser 0)');

    raise exception 'FIN_CASOS_CD';
  exception when others then
    if sqlerrm <> 'FIN_CASOS_CD' then
      v_casos := v_casos || '!'::text; v_oks := v_oks || false;
      v_textos := v_textos || ('ERROR inesperado preparando los casos: ' || sqlerrm);
    end if;
  end;

  -- ── (z) Ya deshecha la subtransacción: no quedó nada ───────────────────────────────
  select md5(coalesce((select row_to_json(s)::text from socios s where s.id = v_test), 'x')
             || '|' || coalesce((select row_to_json(p)::text from profiles p where p.id = v_user), 'x')
             || '|' || coalesce((select row_to_json(p)::text from profiles p where p.id = c_admin), 'x')
             || '|' || coalesce((select u.email || '|' || coalesce(u.raw_user_meta_data::text, '')
                                 from auth.users u where u.id = v_user), 'x'))
    into v_huella_despues;
  v_ok := v_huella_despues = v_huella_antes
          and not exists (select 1 from socios s
                          where regexp_replace(coalesce(s.dni, ''), '\D', '', 'g') in ('99999961', '99999962', '99999963')
                             or s.email = 'prueba-cd@greenfit.test')
          and not exists (select 1 from profiles p
                          where p.dni in ('99999961', '99999962', '99999963')
                             or lower(p.email) in ('99999961@greenfit.com', '99999962@greenfit.com', '99999963@greenfit.com'))
          and pg_temp.cd_cola('99999961@greenfit.com') + pg_temp.cd_cola('99999962@greenfit.com')
              + pg_temp.cd_cola('99999963@greenfit.com') = 0
          and to_regprocedure('pg_temp.cd_llamar(text, jsonb, text, text[])') is null;
  v_casos := v_casos || 'z'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'la ficha y la cuenta de test, el admin y el login quedaron iguales; ninguna ficha, cuenta ni pedido de cuenta con los DNIs de prueba'
    else 'QUEDÓ ALGO de la prueba o cambió la ficha/cuenta de test, el admin o el login' end;

  insert into pg_temp._log (caso, linea)
  select u.caso,
         case when u.ok is null then 'SALTEADO  ' when u.ok then 'OK        ' else 'FALLA     ' end
         || '(' || u.caso || ') ' || u.texto
  from unnest(v_casos, v_oks, v_textos) with ordinality as u(caso, ok, texto, i)
  order by u.i;
end;
$prueba$;

drop function pg_temp.cd_cola(text);

insert into _log (caso, linea)
select 'RESUMEN', format('%s OK, %s FALLA, %s SALTEADO',
  count(*) filter (where linea like 'OK%'), count(*) filter (where linea like 'FALLA%'),
  count(*) filter (where linea like 'SALTEADO%'))
from _log;

commit;

select caso, linea from pg_temp._log order by n;
