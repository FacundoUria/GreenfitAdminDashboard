-- =====================================================================================
-- PRUEBA de Tanda ES-1 (supabase_migration_tanda_es1_baja.sql). Correr DESPUÉS.
-- CORRIDA EN PRODUCCIÓN EL 10/12/2026 (después de la migración): 15 de 15 OK, 0 FALLA, 0 SALTEADO.
-- Cuenta de test DNI 44537978 (su ficha y su cuenta). Admin: b2d1e02b-be8e-43d5-a71d-2864bc51d98c.
-- Se puede correr a cualquier hora (la reserva "ya empezada" del caso (d) se saltea entre las
-- 00:00 y las 00:05).
--
-- NO DEJA NADA EN LA BASE: los casos van en una subtransacción que se deshace SIEMPRE. Solo
-- crean filas PROPIAS: una disciplina "PRUEBA ES1 ..." inactiva y oculta, tres franjas, un lote
-- de créditos de prueba con la misma fecha que el plan vigente de la cuenta de test, y reservas
-- en esas franjas. Lo único real que se cambia (y se deshace) es la ficha y la cuenta de test.
-- Ninguna otra ficha ni cuenta se toca (los casos (n) y (z) lo confirman). Lo único que
-- sobrevive es el log (tabla temporal).
-- Seba se simula con rol authenticated + su JWT (como llega desde el panel); el socio, con su
-- JWT (book_class, como en las pruebas de las Tandas EC y ES-0).
--
-- CASOS
--   (a)  La función: anon no, authenticated sí, PUBLIC no; book_class tiene la regla nueva.
--   (b)  El socio llama a la función -> 'Esta acción requiere permisos de administrador.'
--   (c)  El socio reserva una franja de prueba el próximo día no cerrado (y hay una reserva
--        suya de hoy a las 00:00, que ya empezó).
--   (d)  Seba lo da de baja -> ficha y cuenta de baja; la reserva futura se canceló (queda en
--        booking_cancellations con 'Baja del socio') y el crédito volvió; la de hoy que ya
--        empezó sigue; ninguna notificación; ningún otro dato de la ficha ni de la cuenta cambió.
--   (e)  El socio intenta reservar -> 'Tu cuenta está inactiva. Contactá al gimnasio...'
--   (f)  Seba lo anota a mano (admin_book_class) estando de baja -> anda (decisión de Facu).
--   (g)  Seba lo da de baja otra vez -> no cambia nada; la reserva que le hizo a mano sigue.
--   (h)  Seba lo reactiva -> ficha y cuenta activas; no se cancela nada.
--   (i)  El socio vuelve a reservar -> anda.
--   (j)  Seba lo reactiva otra vez -> no cambia nada.
--   (k)  Errores: ficha que no existe; datos vacíos.
--   (l)  Ficha sin cuenta (se le saca el DNI a la cuenta de test por un momento) -> cambia
--        solo la ficha; la cuenta y sus reservas, iguales.
--   (m)  El DNI de la ficha es de una cuenta que no es de socio -> mensaje y no cambia nada.
--   (n)  Dentro de la prueba, nada real se tocó: otras fichas y cuentas (activo, DNI, rol),
--        cancelaciones y notificaciones creadas por esta transacción.
--   (z)  Después de deshacer: no quedó nada.
-- Resultado esperado: 15 OK, 0 FALLA, 0 SALTEADO.
-- =====================================================================================
begin;

drop table if exists pg_temp._log;
create temp table _log (n bigserial primary key, caso text, linea text);

do $prueba$
declare
  c_fin       constant text := 'FIN_CASOS_ES1';
  c_admin     constant uuid := 'b2d1e02b-be8e-43d5-a71d-2864bc51d98c';
  c_fn        constant text := 'public.admin_cambiar_estado_socio(bigint, boolean)';
  c_inactiva  constant text := 'Tu cuenta está inactiva. Contactá al gimnasio para más información.';
  c_motivo    constant text := 'Baja del socio';
  c_todos     constant int[] := array[0, 1, 2, 3, 4, 5, 6];
  v_user      uuid;
  v_ficha     bigint;
  v_ahora_ar  timestamp := now() at time zone 'America/Argentina/Mendoza';
  v_hoy       date := (now() at time zone 'America/Argentina/Mendoza')::date;
  v_vence     timestamptz;
  v_fecha     date;
  v_ficha_antes   text;   -- la ficha de test entera
  v_cuenta_antes  text;   -- la cuenta de test entera
  v_socio_antes   text;   -- reservas, lotes, XP, cancelaciones y notificaciones de la cuenta de test
  v_otras_fichas  text;
  v_otras_cuentas text;
  v_nombre    text;
  v_disc      uuid;
  v_lote      uuid;
  v_f0 uuid; v_f1 uuid; v_f2 uuid;
  v_empezada  boolean := false;
  v_notif     bigint;
  v_reales    integer;  -- reservas reales de la cuenta de test que todavía no empezaron (la baja también las cancela; se deshace)
  v_r  text;
  v_h1 text; v_h2 text;
  g  record; g2 record;
  v_ok  boolean;
  v_txt text;
  v_casos  text[]    := '{}';
  v_oks    boolean[] := '{}';
  v_textos text[]    := '{}';
begin
  -- ── Preparación (fuera de la subtransacción) ──────────────────────────────────────
  if to_regclass('respaldo.tanda_es1') is null or to_regprocedure(c_fn) is null then
    raise exception 'Falta correr supabase_migration_tanda_es1_baja.sql';
  end if;
  select id into v_user from profiles where dni = '44537978' and role = 'socio';
  if v_user is null then
    raise exception 'No existe la cuenta de test (DNI 44537978) como socio.';
  end if;
  if (select count(*) from socios where dni = '44537978') <> 1 then
    raise exception 'La ficha de test (DNI 44537978) no está exactamente una vez.';
  end if;
  select id into v_ficha from socios where dni = '44537978';
  if not exists (select 1 from profiles where id = c_admin and role = 'admin') then
    raise exception 'El admin % no existe o no es admin.', c_admin;
  end if;
  if (select activo from socios where id = v_ficha) is distinct from true
     or (select active from profiles where id = v_user) is distinct from true then
    raise exception 'La ficha y la cuenta de test tienen que estar activas para correr la prueba.';
  end if;

  -- Lote de prueba: misma fecha que el plan vigente de la cuenta de test (plan único), o 40 días.
  select coalesce(max(uc.expires_at), now() + interval '40 days') into v_vence
  from user_credits uc
  where uc.user_id = v_user and uc.expires_at > now()
    and (uc.remaining_credits > 0 or uc.remaining_credits is null);

  -- Fecha de las reservas: el primer día no cerrado desde mañana, antes de que venza el plan.
  select min(gs.d)::date into v_fecha
  from generate_series(v_hoy + 1, v_hoy + 30, interval '1 day') gs(d)
  where not exists (select 1 from closed_days cd where cd.fecha = gs.d::date);
  if v_fecha is null or v_fecha >= (v_vence at time zone 'America/Argentina/Mendoza')::date then
    raise exception 'No hay un día no cerrado antes de que venza el plan de la cuenta de test (vence el %). Correla otro día.',
      to_char(v_vence at time zone 'America/Argentina/Mendoza', 'DD/MM/YYYY');
  end if;

  -- Fotos de lo real.
  select md5(to_jsonb(s)::text) into v_ficha_antes from socios s where s.id = v_ficha;
  select md5(to_jsonb(p)::text) into v_cuenta_antes from profiles p where p.id = v_user;
  select md5(coalesce((select string_agg(concat_ws(':', id, class_id, booking_date, credit_lote_id), ',' order by id)
                       from bookings where user_id = v_user), '-')
             || '|' || coalesce((select string_agg(concat_ws(':', id, remaining_credits, expires_at), ',' order by id)
                                 from user_credits where user_id = v_user), '-')
             || '|' || (select count(*)::text from xp_events where user_id = v_user)
             || '|' || (select count(*)::text from booking_cancellations where user_id = v_user)
             || '|' || (select count(*)::text from notifications where target_user_id = v_user))
    into v_socio_antes;
  select md5(coalesce(string_agg(concat_ws(':', s.id, s.activo, s.dni), ',' order by s.id), '-'))
    into v_otras_fichas from socios s where s.id <> v_ficha;
  select md5(coalesce(string_agg(concat_ws(':', p.id, p.active, p.dni, p.role), ',' order by p.id), '-'))
    into v_otras_cuentas from profiles p where p.id <> v_user;
  select count(*) into v_notif from notifications where target_user_id = v_user;
  select count(*) into v_reales
  from bookings b join classes c on c.id = b.class_id
  where b.user_id = v_user and (b.booking_date + c.start_time) at time zone 'America/Argentina/Mendoza' > now();

  -- ── (a) Permisos y la regla nueva ─────────────────────────────────────────────────
  v_ok := not has_function_privilege('anon', c_fn, 'EXECUTE')
          and has_function_privilege('authenticated', c_fn, 'EXECUTE')
          and not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                          where p.oid = to_regprocedure(c_fn) and e.grantee = 0)
          and position(c_inactiva in pg_get_functiondef('public.book_class(uuid, date)'::regprocedure)) > 0
          and not has_function_privilege('anon', 'public.book_class(uuid, date)', 'EXECUTE')
          and has_function_privilege('authenticated', 'public.book_class(uuid, date)', 'EXECUTE');
  v_casos := v_casos || 'a'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'la función: anon no, authenticated sí, PUBLIC no; book_class tiene la regla nueva y sus permisos de siempre'
    else 'los permisos de la función o de book_class, o la regla nueva, NO quedaron como dice la migración' end;

  -- ── Casos: subtransacción que se deshace al final ─────────────────────────────────
  begin
    -- Llama a la función como lo hace el panel: rol authenticated + JWT de p_como.
    create function pg_temp.es1_estado(p_como uuid, p_ficha bigint, p_activo boolean,
                                       out res jsonb, out err text)
    language plpgsql as $f$
    begin
      begin
        perform set_config('request.jwt.claims', json_build_object('sub', p_como, 'role', 'authenticated')::text, true);
        perform set_config('request.jwt.claim.sub', p_como::text, true);
        execute 'set local role authenticated';
        res := public.admin_cambiar_estado_socio(p_ficha, p_activo);
        execute 'reset role';
      exception when others then
        err := sqlerrm;
      end;
    end $f$;

    -- Reserva como el socio (book_class). Devuelve 'reservó' o el mensaje del error.
    create function pg_temp.es1_reservar(p_user uuid, p_class uuid, p_fecha date) returns text
    language plpgsql as $f$
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', p_user::text, true);
      perform public.book_class(p_class, p_fecha);
      return 'reservó';
    exception when others then
      return sqlerrm;
    end $f$;

    -- Seba anota a mano (admin_book_class), por la API.
    create function pg_temp.es1_anotar(p_como uuid, p_user uuid, p_class uuid, p_fecha date) returns text
    language plpgsql as $f$
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', p_como, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', p_como::text, true);
      execute 'set local role authenticated';
      perform public.admin_book_class(p_user, p_class, p_fecha);
      execute 'reset role';
      return 'anotó';
    exception when others then
      return sqlerrm;
    end $f$;

    -- Ficha y cuenta de test: activo/active y si el resto quedó igual que antes.
    create function pg_temp.es1_ficha_cuenta(p_ficha bigint, p_user uuid, p_ficha_antes text, p_cuenta_antes text,
                                             out ficha_activo boolean, out cuenta_activa boolean, out resto_igual boolean)
    language sql stable as $f$
      select s.activo, p.active,
             md5((to_jsonb(s) || jsonb_build_object('activo', true))::text) = p_ficha_antes
             and md5((to_jsonb(p) || jsonb_build_object('active', true))::text) = p_cuenta_antes
      from public.socios s, public.profiles p
      where s.id = p_ficha and p.id = p_user
    $f$;

    -- Disciplina, franjas y lote de prueba (directo, como postgres).
    v_nombre := 'PRUEBA ES1 ' || gen_random_uuid();
    insert into disciplines (name, description, kind, default_capacity, is_active, show_in_agenda)
    values (v_nombre, 'PRUEBA ES1', 'credits', 10, false, false)
    returning id into v_disc;
    insert into classes (title, discipline_id, instructor, capacity, days_of_week, start_time, end_time)
    values (v_nombre, v_disc, null, 10, c_todos, time '00:00', time '00:01') returning id into v_f0;
    insert into classes (title, discipline_id, instructor, capacity, days_of_week, start_time, end_time)
    values (v_nombre, v_disc, null, 10, c_todos, time '06:00', time '07:00') returning id into v_f1;
    insert into classes (title, discipline_id, instructor, capacity, days_of_week, start_time, end_time)
    values (v_nombre, v_disc, null, 10, c_todos, time '07:00', time '08:00') returning id into v_f2;
    insert into user_credits (user_id, discipline_id, remaining_credits, expires_at)
    values (v_user, v_disc, 5, v_vence)
    returning id into v_lote;

    -- (b) El socio llama a la función.
    select * into g from pg_temp.es1_estado(v_user, v_ficha, false);
    select * into g2 from pg_temp.es1_ficha_cuenta(v_ficha, v_user, v_ficha_antes, v_cuenta_antes);
    v_ok := g.err = 'Esta acción requiere permisos de administrador.'
            and g2.ficha_activo and g2.cuenta_activa and g2.resto_igual;
    v_casos := v_casos || 'b'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('el socio llama a la función -> ' || coalesce(g.err, 'ANDUVO: ' || g.res::text)
                             || case when g2.ficha_activo and g2.cuenta_activa and g2.resto_igual
                                     then ' · ficha y cuenta iguales' else ' · CAMBIÓ LA FICHA O LA CUENTA' end);

    -- (c) El socio reserva (y una reserva suya de hoy que ya empezó, directa: book_class ya no
    -- deja reservar una clase que terminó).
    begin
      v_r := pg_temp.es1_reservar(v_user, v_f1, v_fecha);
      if v_ahora_ar::time >= time '00:05' then
        insert into bookings (user_id, class_id, booking_date) values (v_user, v_f0, v_hoy);
        v_empezada := true;
      end if;
      v_ok := v_r = 'reservó' and (select remaining_credits from user_credits where id = v_lote) = 4;
      v_txt := format('el socio reserva la franja de las 06:00 el %s -> %s%s', to_char(v_fecha, 'DD/MM'), v_r,
                      case when v_empezada then ' · y tiene una de hoy a las 00:00 (ya empezó)'
                           else ' · (sin la de hoy a las 00:00: son las 00:0x)' end);
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'c'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (d) Seba lo da de baja.
    begin
      select * into g from pg_temp.es1_estado(c_admin, v_ficha, false);
      select * into g2 from pg_temp.es1_ficha_cuenta(v_ficha, v_user, v_ficha_antes, v_cuenta_antes);
      v_ok := g.err is null
              and (g.res->>'activo')::boolean = false
              and (g.res->>'tenia_cuenta')::boolean and (g.res->>'ficha_cambio')::boolean and (g.res->>'cuenta_cambio')::boolean
              and (g.res->>'reservas_canceladas')::int = 1 + v_reales and (g.res->>'creditos_devueltos')::int >= 1
              and (v_reales > 0 or jsonb_array_length(g.res->'no_devueltos') = 0)
              and g2.ficha_activo = false and g2.cuenta_activa = false and g2.resto_igual
              and not exists (select 1 from bookings where user_id = v_user and class_id = v_f1)
              and exists (select 1 from booking_cancellations
                          where user_id = v_user and class_id = v_f1 and booking_date = v_fecha and reason = c_motivo)
              and (select remaining_credits from user_credits where id = v_lote) = 5
              and (not v_empezada or exists (select 1 from bookings where user_id = v_user and class_id = v_f0 and booking_date = v_hoy))
              and (select count(*) from notifications where target_user_id = v_user) = v_notif
              and not exists (select 1 from notifications where created_at = now());
      v_txt := 'Seba lo da de baja -> ' || coalesce(g.err, format('%s · ficha %s, cuenta %s, %s · reserva del %s %s, crédito %s%s · notificaciones nuevas: %s',
                 g.res - 'detalle',
                 case when g2.ficha_activo = false then 'de baja' else 'NO DE BAJA' end,
                 case when g2.cuenta_activa = false then 'de baja' else 'NO DE BAJA' end,
                 case when g2.resto_igual then 'el resto igual' else 'CAMBIÓ OTRO DATO' end,
                 to_char(v_fecha, 'DD/MM'),
                 case when exists (select 1 from bookings where user_id = v_user and class_id = v_f1) then 'SIGUE'
                      when exists (select 1 from booking_cancellations where user_id = v_user and class_id = v_f1 and reason = c_motivo)
                        then 'cancelada con su motivo' else 'BORRADA SIN REGISTRO' end,
                 case when (select remaining_credits from user_credits where id = v_lote) = 5 then 'devuelto' else 'NO DEVUELTO' end,
                 case when not v_empezada then ''
                      when exists (select 1 from bookings where user_id = v_user and class_id = v_f0 and booking_date = v_hoy)
                        then ' · la de hoy que ya empezó sigue' else ' · SE CANCELÓ LA DE HOY QUE YA EMPEZÓ' end,
                 (select count(*) from notifications where target_user_id = v_user) - v_notif));
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'd'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (e) El socio intenta reservar estando de baja.
    v_r := pg_temp.es1_reservar(v_user, v_f1, v_fecha);
    v_ok := v_r = c_inactiva
            and not exists (select 1 from bookings where user_id = v_user and class_id = v_f1)
            and (select remaining_credits from user_credits where id = v_lote) = 5;
    v_casos := v_casos || 'e'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('el socio intenta reservar estando de baja -> ' || v_r);

    -- (f) Seba lo anota a mano estando de baja.
    v_r := pg_temp.es1_anotar(c_admin, v_user, v_f2, v_fecha);
    v_ok := v_r = 'anotó' and exists (select 1 from bookings where user_id = v_user and class_id = v_f2 and booking_date = v_fecha);
    v_casos := v_casos || 'f'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('Seba lo anota a mano estando de baja (admin_book_class) -> ' || v_r);

    -- (g) Baja otra vez: no cambia nada.
    select * into g from pg_temp.es1_estado(c_admin, v_ficha, false);
    select * into g2 from pg_temp.es1_ficha_cuenta(v_ficha, v_user, v_ficha_antes, v_cuenta_antes);
    v_ok := g.err is null and (g.res->>'ficha_cambio')::boolean = false and (g.res->>'cuenta_cambio')::boolean = false
            and (g.res->>'reservas_canceladas')::int = 0
            and g2.ficha_activo = false and g2.cuenta_activa = false
            and exists (select 1 from bookings where user_id = v_user and class_id = v_f2 and booking_date = v_fecha);
    v_casos := v_casos || 'g'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('baja otra vez -> ' || coalesce(g.err, (g.res - 'detalle')::text)
                             || case when exists (select 1 from bookings where user_id = v_user and class_id = v_f2)
                                     then ' · la reserva que hizo Seba a mano sigue' else ' · SE CANCELÓ LA DE SEBA' end);

    -- (h) Seba lo reactiva.
    select * into g from pg_temp.es1_estado(c_admin, v_ficha, true);
    select * into g2 from pg_temp.es1_ficha_cuenta(v_ficha, v_user, v_ficha_antes, v_cuenta_antes);
    v_ok := g.err is null and (g.res->>'activo')::boolean
            and (g.res->>'ficha_cambio')::boolean and (g.res->>'cuenta_cambio')::boolean
            and (g.res->>'reservas_canceladas')::int = 0
            and g2.ficha_activo and g2.cuenta_activa and g2.resto_igual
            and exists (select 1 from bookings where user_id = v_user and class_id = v_f2 and booking_date = v_fecha);
    v_casos := v_casos || 'h'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('Seba lo reactiva -> ' || coalesce(g.err, (g.res - 'detalle')::text)
                             || case when g2.ficha_activo and g2.cuenta_activa and g2.resto_igual
                                     then ' · ficha y cuenta activas, el resto igual que antes' else ' · NO QUEDARON IGUALES' end);

    -- (i) El socio vuelve a reservar.
    v_r := pg_temp.es1_reservar(v_user, v_f1, v_fecha);
    v_ok := v_r = 'reservó' and exists (select 1 from bookings where user_id = v_user and class_id = v_f1 and booking_date = v_fecha);
    v_casos := v_casos || 'i'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('el socio reactivado vuelve a reservar -> ' || v_r);

    -- (j) Reactivar otra vez: no cambia nada.
    select * into g from pg_temp.es1_estado(c_admin, v_ficha, true);
    v_ok := g.err is null and (g.res->>'ficha_cambio')::boolean = false and (g.res->>'cuenta_cambio')::boolean = false
            and (g.res->>'reservas_canceladas')::int = 0;
    v_casos := v_casos || 'j'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('reactivar otra vez -> ' || coalesce(g.err, (g.res - 'detalle')::text));

    -- (k) Errores.
    select * into g from pg_temp.es1_estado(c_admin, (select coalesce(max(id), 0) + 1000 from socios), false);
    select * into g2 from pg_temp.es1_estado(c_admin, v_ficha, null);
    v_ok := g.err = 'Ese socio ya no existe. Actualizá la página.'
            and g2.err = 'Los datos no llegaron bien. Actualizá la página y volvé a intentar.';
    v_casos := v_casos || 'k'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || format('ficha que no existe -> %s / sin decir baja o alta -> %s',
                                   coalesce(g.err, 'ANDUVO'), coalesce(g2.err, 'ANDUVO'));

    -- (l) Ficha sin cuenta: por un momento la cuenta de test no tiene DNI (se deshace).
    begin
      v_h1 := (select md5(coalesce(string_agg(concat_ws(':', id, class_id, booking_date), ',' order by id), '-'))
               from bookings where user_id = v_user);
      begin
        update profiles set dni = null where id = v_user;
        select * into g from pg_temp.es1_estado(c_admin, v_ficha, false);
        v_h2 := (select md5(coalesce(string_agg(concat_ws(':', id, class_id, booking_date), ',' order by id), '-'))
                 from bookings where user_id = v_user);
        select s.activo, p.active into g2 from socios s, profiles p where s.id = v_ficha and p.id = v_user;
        raise exception 'DESHACER' using errcode = 'P0999';
      exception when sqlstate 'P0999' then null;
      end;
      v_ok := g.err is null and (g.res->>'tenia_cuenta')::boolean = false and (g.res->>'ficha_cambio')::boolean
              and (g.res->>'cuenta_cambio')::boolean = false and (g.res->>'reservas_canceladas')::int = 0
              and g2.activo = false and g2.active = true and v_h1 = v_h2;
      v_txt := 'ficha sin cuenta, baja -> ' || coalesce(g.err, (g.res - 'detalle')::text)
               || format(' · ficha %s, la cuenta %s, sus reservas %s',
                         case when g2.activo = false then 'de baja' else 'NO DE BAJA' end,
                         case when g2.active then 'no se tocó' else 'SE TOCÓ' end,
                         case when v_h1 = v_h2 then 'iguales' else 'CAMBIARON' end);
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'l'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (m) El DNI de la ficha es de una cuenta que no es de socio (por un momento, se deshace).
    begin
      begin
        update profiles set role = 'admin' where id = v_user;
        select * into g from pg_temp.es1_estado(c_admin, v_ficha, false);
        select s.activo, p.active into g2 from socios s, profiles p where s.id = v_ficha and p.id = v_user;
        raise exception 'DESHACER' using errcode = 'P0999';
      exception when sqlstate 'P0999' then null;
      end;
      v_ok := g.err like 'El DNI de esta ficha es el de una cuenta que no es de socio%'
              and g2.activo and g2.active;
      v_txt := 'cuenta que no es de socio -> ' || coalesce(g.err, 'ANDUVO: ' || (g.res - 'detalle')::text)
               || case when g2.activo and g2.active then ' · ficha y cuenta iguales' else ' · CAMBIÓ ALGO' end;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'm'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (n) Nada real se tocó (todavía dentro de la prueba).
    v_ok := (select md5(coalesce(string_agg(concat_ws(':', s.id, s.activo, s.dni), ',' order by s.id), '-'))
             from socios s where s.id <> v_ficha) = v_otras_fichas
            and (select md5(coalesce(string_agg(concat_ws(':', p.id, p.active, p.dni, p.role), ',' order by p.id), '-'))
                 from profiles p where p.id <> v_user) = v_otras_cuentas
            and not exists (select 1 from booking_cancellations where cancelled_at = now() and user_id <> v_user)
            and not exists (select 1 from notifications where created_at = now());
    v_casos := v_casos || 'n'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || case when v_ok
      then 'otras fichas y cuentas iguales (activo, DNI, rol); no se canceló ninguna reserva de otro socio ni se creó ninguna notificación'
      else 'CAMBIÓ otra ficha o cuenta, o se canceló una reserva de otro socio, o se creó una notificación' end;

    raise exception '%', c_fin;
  exception when others then
    if sqlerrm <> c_fin then
      v_casos := v_casos || '!'::text; v_oks := v_oks || false;
      v_textos := v_textos || ('ERROR inesperado preparando los casos: ' || sqlerrm);
    end if;
  end;

  -- ── (z) Ya deshecha la subtransacción: no quedó nada ───────────────────────────────
  v_ok := (select md5(to_jsonb(s)::text) from socios s where s.id = v_ficha) = v_ficha_antes
          and (select md5(to_jsonb(p)::text) from profiles p where p.id = v_user) = v_cuenta_antes
          and md5(coalesce((select string_agg(concat_ws(':', id, class_id, booking_date, credit_lote_id), ',' order by id)
                            from bookings where user_id = v_user), '-')
                  || '|' || coalesce((select string_agg(concat_ws(':', id, remaining_credits, expires_at), ',' order by id)
                                      from user_credits where user_id = v_user), '-')
                  || '|' || (select count(*)::text from xp_events where user_id = v_user)
                  || '|' || (select count(*)::text from booking_cancellations where user_id = v_user)
                  || '|' || (select count(*)::text from notifications where target_user_id = v_user)) = v_socio_antes
          and not exists (select 1 from disciplines where name like 'PRUEBA ES1 %')
          and not exists (select 1 from classes where title like 'PRUEBA ES1 %')
          and to_regprocedure('pg_temp.es1_estado(uuid, bigint, boolean)') is null;
  v_casos := v_casos || 'z'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'ficha y cuenta de test, sus reservas, lotes, XP, cancelaciones y notificaciones: iguales que antes; no quedó nada de prueba'
    else 'QUEDÓ ALGO de la prueba o cambió algo real' end;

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
