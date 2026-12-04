-- =====================================================================================
-- PRUEBA de Tanda ES-0 (supabase_migration_tanda_es0_franjas.sql). Correr DESPUÉS.
-- CORRIDA EN PRODUCCIÓN EL 04/12/2026: 19 OK, 0 FALLA, 0 SALTEADO.
-- Cuenta de test DNI 44537978. Admin: b2d1e02b-be8e-43d5-a71d-2864bc51d98c.
-- Se puede correr a cualquier hora (el caso (n) se saltea entre las 00:00 y las 00:05).
--
-- NO DEJA NADA EN LA BASE: los casos van en una subtransacción que se deshace SIEMPRE. Solo
-- crean filas PROPIAS: una disciplina "PRUEBA ES0 ..." inactiva y oculta (la crea la función
-- nueva), sus franjas, un lote de créditos de prueba con la misma fecha que el plan vigente de
-- la cuenta de test, y reservas en esas franjas. Ninguna fila real se actualiza ni se borra
-- (los casos (r) y (z) lo confirman). Lo único que sobrevive es el log (tabla temporal).
-- Seba se simula con rol authenticated + su JWT (como llega desde el panel); el socio, con su
-- JWT (book_class, como en la prueba de la Tanda EC).
--
-- CASOS
--   (a)  La FK quedó RESTRICT; la función: anon no, authenticated sí, PUBLIC no.
--   (b)  El socio llama a la función -> 'Esta acción requiere permisos de administrador.'
--   (c)  Seba crea la disciplina de prueba con una franja (todos los días 06:00 a 07:00).
--   (d)  "Solo revisar" no escribe nada (ni la descripción cambiada) y lista la franja a sacar.
--   (e)  El socio reserva esa franja el próximo día no cerrado.
--   (f)  Revisar sacando la franja -> 1 reserva a cancelar.
--   (g)  Guardar confirmando 0 reservas -> no guarda ('Mientras guardabas...'); nada cambió.
--   (h)  Guardar confirmando 1 -> la clase sigue existiendo, sin días; la reserva se canceló
--        (queda en booking_cancellations con el motivo); el crédito volvió; ninguna notificación.
--   (i)  El socio intenta reservar la franja sacada -> 'Esta clase no se dicta ese día.'
--   (j)  La franja sacada ya no cuenta: guardar sin ella anda; mandarla para quedarse o para
--        sacarse -> 'Los horarios de esta disciplina cambiaron...'.
--   (k)  FK: una franja con una reserva no se deja borrar, ni por Seba (API) ni por el SQL
--        Editor -> 23503 bookings_class_id_fkey; la clase y la reserva siguen.
--   (l)  Una clase SIN reservas se sigue pudiendo borrar (Seba, por la API).
--   (m)  Sacarle a una franja el día de una reserva futura -> mensaje de "días que le sacás",
--        al revisar y al guardar; nada cambió.
--   (n)  Sacar una franja cuya clase de hoy ya empezó y tiene reservas -> 'La clase de hoy de
--        las 00:00 ya empezó...'; nada cambió.
--   (o)  Validaciones: sin nombre, franja sin días, franja sin hora, nombre repetido.
--   (p)  Una franja de OTRA disciplina mandada como propia -> 'cambiaron'; esa clase no cambió.
--   (q)  Cambiar solo la hora de una franja -> 1 cambiada; título, profesor y cupo iguales.
--   (r)  Dentro de la prueba, nada real se tocó: clases y disciplinas que no son de prueba,
--        cancelaciones y notificaciones creadas por esta transacción.
--   (z)  Después de deshacer: no quedó nada.
-- Resultado esperado: 19 OK, 0 FALLA (el (n) puede salir SALTEADO si se corre a las 00:0x).
-- =====================================================================================
begin;

drop table if exists pg_temp._log;
create temp table _log (n bigserial primary key, caso text, linea text);

do $prueba$
declare
  c_fin       constant text := 'FIN_CASOS_ES0';
  c_admin     constant uuid := 'b2d1e02b-be8e-43d5-a71d-2864bc51d98c';
  c_fn        constant text := 'public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)';
  c_cambiaron constant text := 'Los horarios de esta disciplina cambiaron mientras la editabas. Cerrá la ventana y volvé a abrirla.';
  c_motivo    constant text := 'El gimnasio sacó este horario';
  c_todos     constant int[] := array[0, 1, 2, 3, 4, 5, 6];
  v_user      uuid;
  v_ahora_ar  timestamp := now() at time zone 'America/Argentina/Mendoza';
  v_hoy       date := (now() at time zone 'America/Argentina/Mendoza')::date;
  v_vence     timestamptz;
  v_fecha     date;
  v_dow       int;
  v_socio_antes text; v_socio_despues text;
  v_clases_antes text; v_disc_antes text;
  v_nombre    text;
  v_datos     jsonb;
  v_disc      uuid;
  v_lote      uuid;
  v_suma      int;
  v_f1 uuid; v_f2 uuid; v_f3 uuid; v_f4 uuid; v_ajena uuid;
  v_h1 text; v_h2 text;
  v_fr jsonb;
  v_r  text;
  v_e2 text; v_c2 text;
  g  record; g2 record; g3 record; g4 record;
  d  record;
  v_ok  boolean;
  v_txt text;
  v_casos  text[]    := '{}';
  v_oks    boolean[] := '{}';
  v_textos text[]    := '{}';
begin
  -- ── Preparación (fuera de la subtransacción) ──────────────────────────────────────
  if to_regclass('respaldo.tanda_es0') is null or to_regprocedure(c_fn) is null then
    raise exception 'Falta correr supabase_migration_tanda_es0_franjas.sql';
  end if;
  select id into v_user from profiles where dni = '44537978' and role = 'socio';
  if v_user is null then
    raise exception 'No existe la cuenta de test (DNI 44537978) como socio.';
  end if;
  if not exists (select 1 from profiles where id = c_admin and role = 'admin') then
    raise exception 'El admin % no existe o no es admin.', c_admin;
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
  v_dow := extract(dow from v_fecha)::int;

  -- Fotos de lo real.
  select md5(coalesce((select string_agg(concat_ws(':', id, class_id, booking_date, credit_lote_id), ',' order by id)
                       from bookings where user_id = v_user), '-')
             || '|' || coalesce((select string_agg(concat_ws(':', id, remaining_credits, expires_at), ',' order by id)
                                 from user_credits where user_id = v_user), '-')
             || '|' || (select count(*)::text from xp_events where user_id = v_user)
             || '|' || (select count(*)::text from booking_cancellations where user_id = v_user)
             || '|' || (select count(*)::text from notifications where target_user_id = v_user))
    into v_socio_antes;
  select md5(string_agg(to_jsonb(c)::text, ',' order by c.id)) into v_clases_antes from classes c;
  select md5(string_agg(to_jsonb(x)::text, ',' order by x.id)) into v_disc_antes from disciplines x;

  -- ── (a) FK y permisos ─────────────────────────────────────────────────────────────
  v_ok := (select k.confdeltype from pg_constraint k
           where k.conrelid = 'public.bookings'::regclass and k.conname = 'bookings_class_id_fkey') = 'r'
          and not has_function_privilege('anon', c_fn, 'EXECUTE')
          and has_function_privilege('authenticated', c_fn, 'EXECUTE')
          and not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                          where p.oid = to_regprocedure(c_fn) and e.grantee = 0);
  v_casos := v_casos || 'a'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'bookings_class_id_fkey en RESTRICT; la función: anon no, authenticated sí, PUBLIC no'
    else 'la FK o los permisos de la función NO quedaron como dice la migración' end;

  -- ── Casos: subtransacción que se deshace al final ─────────────────────────────────
  begin
    -- Llama a la función como lo hace el panel: rol authenticated + JWT de p_como.
    create function pg_temp.es0_guardar(p_como uuid, p_disc uuid, p_datos jsonb, p_franjas jsonb,
                                        p_sacar uuid[], p_aplicar boolean, p_conf integer,
                                        out res jsonb, out err text)
    language plpgsql as $f$
    begin
      begin
        perform set_config('request.jwt.claims', json_build_object('sub', p_como, 'role', 'authenticated')::text, true);
        perform set_config('request.jwt.claim.sub', p_como::text, true);
        execute 'set local role authenticated';
        res := public.admin_guardar_disciplina(p_disc, p_datos, p_franjas, p_sacar, p_aplicar, p_conf);
        execute 'reset role';
      exception when others then
        err := sqlerrm;
      end;
    end $f$;

    -- Reserva como el socio (book_class). Devuelve 'reservó' o el mensaje del error.
    create function pg_temp.es0_reservar(p_user uuid, p_class uuid, p_fecha date) returns text
    language plpgsql as $f$
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', p_user::text, true);
      perform public.book_class(p_class, p_fecha);
      return 'reservó';
    exception when others then
      return sqlerrm;
    end $f$;

    -- DELETE de una clase como Seba por la API. estado: 'borró', 'no borró ninguna fila' o el SQLSTATE.
    create function pg_temp.es0_borrar_como(p_como uuid, p_class uuid, out estado text, out restriccion text)
    language plpgsql as $f$
    begin
      begin
        perform set_config('request.jwt.claims', json_build_object('sub', p_como, 'role', 'authenticated')::text, true);
        perform set_config('request.jwt.claim.sub', p_como::text, true);
        execute 'set local role authenticated';
        delete from public.classes where id = p_class;
        estado := case when found then 'borró' else 'no borró ninguna fila' end;
        execute 'reset role';
      exception when others then
        get stacked diagnostics estado = returned_sqlstate, restriccion = constraint_name;
      end;
    end $f$;

    -- Las franjas vigentes de una disciplina, como las manda el panel (menos p_excepto).
    create function pg_temp.es0_franjas(p_disc uuid, p_excepto uuid[]) returns jsonb
    language sql stable as $f$
      select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'dias', to_jsonb(c.days_of_week),
                                                   'hora_inicio', to_char(c.start_time, 'HH24:MI'),
                                                   'hora_fin', to_char(c.end_time, 'HH24:MI'))
                                order by c.start_time, c.id), '[]'::jsonb)
      from public.classes c
      where c.discipline_id = p_disc and c.fecha_unica is null
        and coalesce(cardinality(c.days_of_week), 0) > 0
        and not (c.id = any (p_excepto))
    $f$;

    -- Todo lo de una disciplina: la fila, sus clases, sus reservas, cancelaciones y lotes.
    create function pg_temp.es0_huella_disc(p_disc uuid) returns text
    language sql stable as $f$
      select md5(coalesce((select to_jsonb(x)::text from public.disciplines x where x.id = p_disc), '-')
                 || '|' || coalesce((select string_agg(to_jsonb(c)::text, ',' order by c.id)
                                     from public.classes c where c.discipline_id = p_disc), '-')
                 || '|' || coalesce((select string_agg(to_jsonb(b)::text, ',' order by b.id)
                                     from public.bookings b join public.classes c on c.id = b.class_id
                                     where c.discipline_id = p_disc), '-')
                 || '|' || coalesce((select string_agg(to_jsonb(bc)::text, ',' order by bc.id)
                                     from public.booking_cancellations bc join public.classes c on c.id = bc.class_id
                                     where c.discipline_id = p_disc), '-')
                 || '|' || coalesce((select string_agg(to_jsonb(u)::text, ',' order by u.id)
                                     from public.user_credits u where u.discipline_id = p_disc), '-'))
    $f$;

    v_nombre := 'PRUEBA ES0 ' || gen_random_uuid();
    v_datos := jsonb_build_object('name', v_nombre, 'description', 'PRUEBA ES0', 'default_capacity', 10,
                                  'is_active', false, 'show_in_agenda', false, 'kind', 'credits');

    -- (b) El socio llama a la función.
    select * into g from pg_temp.es0_guardar(v_user, null, v_datos, '[]'::jsonb, '{}'::uuid[], false, 0);
    v_ok := g.err = 'Esta acción requiere permisos de administrador.';
    v_casos := v_casos || 'b'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('el socio llama a la función -> ' || coalesce(g.err, 'ANDUVO: ' || g.res::text));

    -- (c) Seba crea la disciplina de prueba con una franja.
    begin
      select * into g from pg_temp.es0_guardar(c_admin, null, v_datos,
        jsonb_build_array(jsonb_build_object('id', null, 'dias', c_todos, 'hora_inicio', '06:00', 'hora_fin', '07:00')),
        '{}'::uuid[], true, 0);
      v_disc := (g.res->>'discipline_id')::uuid;
      select c.id into v_f1 from classes c where c.discipline_id = v_disc;
      v_ok := g.err is null and (g.res->>'aplicado')::boolean and (g.res->>'franjas_nuevas')::int = 1
              and exists (select 1 from disciplines x where x.id = v_disc and x.name = v_nombre and x.kind = 'credits'
                             and x.default_capacity = 10 and x.description = 'PRUEBA ES0'
                             and not x.is_active and not x.show_in_agenda)
              and (select count(*) from classes c where c.discipline_id = v_disc) = 1
              and exists (select 1 from classes c where c.id = v_f1 and c.title = v_nombre and c.capacity = 10
                            and c.instructor is null and c.days_of_week = c_todos and c.fecha_unica is null
                            and c.start_time = time '06:00' and c.end_time = time '07:00');
      v_txt := 'Seba crea la disciplina con una franja -> ' || coalesce(g.err, g.res::text);
      -- Lote propio para que el socio pueda reservar en la disciplina de prueba.
      insert into user_credits (user_id, discipline_id, remaining_credits, expires_at)
      values (v_user, v_disc, 5, v_vence)
      returning id into v_lote;
      select sum(coalesce(remaining_credits, 0)) into v_suma from user_credits where user_id = v_user;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'c'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (d) "Solo revisar" no escribe nada.
    begin
      v_h1 := pg_temp.es0_huella_disc(v_disc);
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos || '{"description": "CAMBIADA"}'::jsonb,
                                               '[]'::jsonb, array[v_f1], false, 0);
      v_h2 := pg_temp.es0_huella_disc(v_disc);
      v_ok := g.err is null and (g.res->>'aplicado')::boolean = false
              and (g.res->>'reservas_a_cancelar')::int = 0
              and jsonb_array_length(g.res->'franjas_a_sacar') = 1
              and (g.res->'franjas_a_sacar'->0->>'id')::uuid = v_f1
              and v_h1 = v_h2;
      v_txt := 'revisar (con la descripción cambiada y la franja sacada) -> '
               || coalesce(g.err, g.res::text) || case when v_h1 = v_h2 then ' · no escribió nada' else ' · ESCRIBIÓ ALGO' end;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'd'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (e) El socio reserva.
    begin
      v_r := pg_temp.es0_reservar(v_user, v_f1, v_fecha);
      v_ok := v_r = 'reservó' and (select remaining_credits from user_credits where id = v_lote) = 4;
      v_txt := format('el socio reserva la franja el %s -> %s', to_char(v_fecha, 'DD/MM'), v_r);
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'e'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (f) Revisar sacando la franja.
    select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, '[]'::jsonb, array[v_f1], false, 0);
    v_ok := g.err is null and (g.res->>'reservas_a_cancelar')::int = 1 and jsonb_array_length(g.res->'franjas_a_sacar') = 1;
    v_casos := v_casos || 'f'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('revisar sacando la franja reservada -> ' || coalesce(g.err, g.res::text));

    -- (g) Guardar confirmando 0.
    select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, '[]'::jsonb, array[v_f1], true, 0);
    v_ok := g.err like 'Mientras guardabas se anotó alguien más en los horarios que sacás%'
            and exists (select 1 from bookings where class_id = v_f1 and user_id = v_user and booking_date = v_fecha)
            and (select days_of_week from classes where id = v_f1) = c_todos;
    v_casos := v_casos || 'g'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('guardar confirmando 0 reservas -> ' || coalesce(g.err, 'GUARDÓ: ' || g.res::text));

    -- (h) Guardar confirmando 1.
    begin
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, '[]'::jsonb, array[v_f1], true, 1);
      v_ok := g.err is null and (g.res->>'aplicado')::boolean
              and (g.res->>'franjas_sacadas')::int = 1
              and (g.res->>'reservas_canceladas')::int = 1
              and (g.res->>'creditos_devueltos')::int = 1
              and exists (select 1 from classes where id = v_f1 and days_of_week = '{}'::int[])
              and not exists (select 1 from bookings where class_id = v_f1)
              and exists (select 1 from booking_cancellations
                          where class_id = v_f1 and user_id = v_user and booking_date = v_fecha and reason = c_motivo)
              and (select sum(coalesce(remaining_credits, 0)) from user_credits where user_id = v_user) = v_suma
              and not exists (select 1 from notifications where created_at = now());
      v_txt := 'guardar confirmando 1 -> ' || coalesce(g.err, format('%s · clase %s, reserva %s, crédito %s, notificaciones nuevas: %s',
                 g.res - 'detalle',
                 case when exists (select 1 from classes where id = v_f1 and days_of_week = '{}'::int[]) then 'sigue sin días' else 'NO quedó sin días o SE BORRÓ' end,
                 case when exists (select 1 from bookings where class_id = v_f1) then 'SIGUE' else 'cancelada' end,
                 case when (select sum(coalesce(remaining_credits, 0)) from user_credits where user_id = v_user) = v_suma
                      then 'devuelto' else 'NO DEVUELTO' end,
                 (select count(*) from notifications where created_at = now())));
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'h'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (i) Reservar la franja sacada.
    v_r := pg_temp.es0_reservar(v_user, v_f1, v_fecha);
    v_ok := v_r = 'Esta clase no se dicta ese día.';
    v_casos := v_casos || 'i'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || ('el socio intenta reservar la franja sacada -> ' || v_r);

    -- (j) La franja sacada ya no cuenta.
    select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, '[]'::jsonb, '{}'::uuid[], true, 0);
    select * into g2 from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
      jsonb_build_array(jsonb_build_object('id', v_f1, 'dias', c_todos, 'hora_inicio', '06:00', 'hora_fin', '07:00')),
      '{}'::uuid[], false, 0);
    select * into g3 from pg_temp.es0_guardar(c_admin, v_disc, v_datos, '[]'::jsonb, array[v_f1], false, 0);
    v_ok := g.err is null and (g.res->>'franjas_sacadas')::int = 0 and g2.err = c_cambiaron and g3.err = c_cambiaron;
    v_casos := v_casos || 'j'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || format('guardar sin la sacada -> %s / mandarla para quedarse -> %s / para sacarla -> %s',
      coalesce(g.err, 'anda'), coalesce(g2.err, 'ANDUVO'), coalesce(g3.err, 'ANDUVO'));

    -- (k) FK: una franja con una reserva no se deja borrar.
    begin
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
        pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', null, 'dias', c_todos,
                                                                                   'hora_inicio', '07:00', 'hora_fin', '08:00')),
        '{}'::uuid[], true, 0);
      select c.id into v_f2 from classes c where c.discipline_id = v_disc and c.start_time = time '07:00';
      v_r := pg_temp.es0_reservar(v_user, v_f2, v_fecha);
      select * into d from pg_temp.es0_borrar_como(c_admin, v_f2);
      v_e2 := null; v_c2 := null;
      begin
        delete from classes where id = v_f2;
        v_e2 := 'borró';
      exception when others then
        get stacked diagnostics v_e2 = returned_sqlstate, v_c2 = constraint_name;
      end;
      v_ok := g.err is null and v_r = 'reservó'
              and d.estado = '23503' and d.restriccion = 'bookings_class_id_fkey'
              and v_e2 = '23503' and v_c2 = 'bookings_class_id_fkey'
              and exists (select 1 from classes where id = v_f2)
              and exists (select 1 from bookings where class_id = v_f2 and user_id = v_user and booking_date = v_fecha);
      v_txt := format('franja con una reserva (%s): Seba por la API -> %s %s / SQL Editor -> %s %s',
                      coalesce(g.err, v_r), d.estado, coalesce(d.restriccion, ''), v_e2, coalesce(v_c2, ''));
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'k'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (l) Una clase sin reservas se sigue pudiendo borrar.
    begin
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
        pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', null, 'dias', c_todos,
                                                                                   'hora_inicio', '08:00', 'hora_fin', '09:00')),
        '{}'::uuid[], true, 0);
      select c.id into v_f3 from classes c where c.discipline_id = v_disc and c.start_time = time '08:00';
      select * into d from pg_temp.es0_borrar_como(c_admin, v_f3);
      v_ok := g.err is null and d.estado = 'borró' and not exists (select 1 from classes where id = v_f3);
      v_txt := 'clase sin reservas, Seba la borra por la API -> ' || coalesce(g.err, d.estado);
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'l'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (m) Sacarle a la franja de (k) el día de su reserva.
    begin
      v_fr := jsonb_build_array(jsonb_build_object('id', v_f2,
                                                   'dias', to_jsonb(array(select x from unnest(c_todos) x where x <> v_dow)),
                                                   'hora_inicio', '07:00', 'hora_fin', '08:00'));
      v_h1 := pg_temp.es0_huella_disc(v_disc);
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, v_fr, '{}'::uuid[], false, 0);
      select * into g2 from pg_temp.es0_guardar(c_admin, v_disc, v_datos, v_fr, '{}'::uuid[], true, 0);
      v_h2 := pg_temp.es0_huella_disc(v_disc);
      v_ok := g.err like 'Hay reservas de hoy en adelante en los días que le sacás a una franja:%'
              and g2.err = g.err and v_h1 = v_h2;
      v_txt := 'sacarle el día de una reserva -> revisar: ' || coalesce(g.err, 'ANDUVO')
               || ' / guardar: ' || case when g2.err = g.err then 'mismo mensaje' else coalesce(g2.err, 'GUARDÓ') end
               || case when v_h1 = v_h2 then ' · nada cambió' else ' · CAMBIÓ ALGO' end;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'm'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (n) Sacar una franja cuya clase de hoy ya empezó y tiene reservas.
    if v_ahora_ar::time < time '00:05' then
      v_casos := v_casos || 'n'::text; v_oks := v_oks || null::boolean;
      v_textos := v_textos || 'se corrió entre las 00:00 y las 00:05: no hay una clase de hoy que ya haya empezado'::text;
    else
      begin
        select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
          pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', null, 'dias', c_todos,
                                                                                     'hora_inicio', '00:00', 'hora_fin', '00:01')),
          '{}'::uuid[], true, 0);
        select c.id into v_f4 from classes c where c.discipline_id = v_disc and c.start_time = time '00:00';
        -- Directo: book_class ya no deja reservar una clase que terminó.
        insert into bookings (user_id, class_id, booking_date) values (v_user, v_f4, v_hoy);
        v_h1 := pg_temp.es0_huella_disc(v_disc);
        select * into g2 from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
          pg_temp.es0_franjas(v_disc, array[v_f4]), array[v_f4], false, 0);
        select * into g3 from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
          pg_temp.es0_franjas(v_disc, array[v_f4]), array[v_f4], true, 0);
        v_h2 := pg_temp.es0_huella_disc(v_disc);
        v_ok := g.err is null
                and g2.err like 'La clase de hoy de las 00:00 ya empezó y tiene reservas%'
                and g3.err = g2.err and v_h1 = v_h2;
        v_txt := 'sacar la franja de las 00:00 con una reserva de hoy -> revisar: ' || coalesce(g.err, g2.err, 'ANDUVO')
                 || ' / guardar: ' || case when g3.err = g2.err then 'mismo mensaje' else coalesce(g3.err, 'GUARDÓ') end
                 || case when v_h1 = v_h2 then ' · nada cambió' else ' · CAMBIÓ ALGO' end;
      exception when others then
        v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
      end;
      v_casos := v_casos || 'n'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;
    end if;

    -- (o) Validaciones (todas al guardar; ninguna crea nada).
    begin
      v_h1 := pg_temp.es0_huella_disc(v_disc);
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos || '{"name": "   "}'::jsonb,
        pg_temp.es0_franjas(v_disc, '{}'), '{}'::uuid[], true, 0);
      select * into g2 from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
        pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', null, 'dias', '[]'::jsonb,
                                                                                   'hora_inicio', '10:00', 'hora_fin', '11:00')),
        '{}'::uuid[], true, 0);
      select * into g3 from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
        pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', null, 'dias', '[1]'::jsonb,
                                                                                   'hora_inicio', '', 'hora_fin', '11:00')),
        '{}'::uuid[], true, 0);
      select x.name into v_txt from disciplines x where x.name not like 'PRUEBA ES0 %' order by x.name limit 1;
      select * into g4 from pg_temp.es0_guardar(c_admin, null, v_datos || jsonb_build_object('name', v_txt),
        '[]'::jsonb, '{}'::uuid[], true, 0);
      v_h2 := pg_temp.es0_huella_disc(v_disc);
      v_ok := g.err = 'El nombre es obligatorio.'
              and g2.err = 'Cada franja horaria necesita al menos un día seleccionado.'
              and g3.err = 'Completá la hora de inicio y fin de cada franja horaria.'
              and g4.err = 'Ya existe una disciplina con ese nombre.'
              and (select count(*) from disciplines where name = v_txt) = 1
              and v_h1 = v_h2;
      v_txt := format('sin nombre -> %s / franja sin días -> %s / sin hora -> %s / nombre repetido -> %s%s',
                      coalesce(g.err, 'GUARDÓ'), coalesce(g2.err, 'GUARDÓ'), coalesce(g3.err, 'GUARDÓ'),
                      coalesce(g4.err, 'GUARDÓ'), case when v_h1 = v_h2 then ' · nada cambió' else ' · CAMBIÓ ALGO' end);
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'o'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (p) Una franja de otra disciplina mandada como propia.
    begin
      select c.id into v_ajena from classes c
      where c.discipline_id is distinct from v_disc and c.fecha_unica is null
        and coalesce(cardinality(c.days_of_week), 0) > 0
      order by c.id limit 1;
      v_h1 := (select md5(to_jsonb(c)::text) from classes c where c.id = v_ajena);
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos,
        pg_temp.es0_franjas(v_disc, '{}') || jsonb_build_array(jsonb_build_object('id', v_ajena, 'dias', '[1]'::jsonb,
                                                                                   'hora_inicio', '10:00', 'hora_fin', '11:00')),
        '{}'::uuid[], true, 0);
      v_h2 := (select md5(to_jsonb(c)::text) from classes c where c.id = v_ajena);
      v_ok := g.err = c_cambiaron and v_h1 = v_h2;
      v_txt := 'franja de otra disciplina -> ' || coalesce(g.err, 'GUARDÓ')
               || case when v_h1 = v_h2 then ' · esa clase no cambió' else ' · ESA CLASE CAMBIÓ' end;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'p'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (q) Cambiar solo la hora de fin de la franja de (k).
    begin
      update classes set instructor = 'PRUEBA ES0', capacity = 7 where id = v_f2;  -- para ver que no se pisan
      select jsonb_agg(case when (e->>'id')::uuid = v_f2 then jsonb_set(e, '{hora_fin}', '"08:30"') else e end)
        into v_fr
      from jsonb_array_elements(pg_temp.es0_franjas(v_disc, '{}')) e;
      v_h1 := (select md5(coalesce(string_agg(to_jsonb(c)::text, ',' order by c.id), '-'))
               from classes c where c.discipline_id = v_disc and c.id <> v_f2);
      select * into g from pg_temp.es0_guardar(c_admin, v_disc, v_datos, v_fr, '{}'::uuid[], true, 0);
      v_h2 := (select md5(coalesce(string_agg(to_jsonb(c)::text, ',' order by c.id), '-'))
               from classes c where c.discipline_id = v_disc and c.id <> v_f2);
      v_ok := g.err is null and (g.res->>'franjas_cambiadas')::int = 1 and (g.res->>'franjas_nuevas')::int = 0
              and exists (select 1 from classes c where c.id = v_f2 and c.end_time = time '08:30'
                            and c.start_time = time '07:00' and c.days_of_week = c_todos
                            and c.title = v_nombre and c.instructor = 'PRUEBA ES0' and c.capacity = 7)
              and v_h1 = v_h2;
      v_txt := 'cambiar solo la hora de fin -> ' || coalesce(g.err, (g.res - 'detalle')::text)
               || case when v_h1 = v_h2 then ' · las otras franjas iguales' else ' · CAMBIARON OTRAS FRANJAS' end;
    exception when others then
      v_ok := false; v_txt := 'error inesperado: ' || sqlerrm;
    end;
    v_casos := v_casos || 'q'::text; v_oks := v_oks || coalesce(v_ok, false); v_textos := v_textos || v_txt;

    -- (r) Nada real se tocó (todavía dentro de la prueba).
    v_ok := (select md5(string_agg(to_jsonb(c)::text, ',' order by c.id)) from classes c
             where c.discipline_id is distinct from v_disc) = v_clases_antes
            and (select md5(string_agg(to_jsonb(x)::text, ',' order by x.id)) from disciplines x
                 where x.id <> v_disc) = v_disc_antes
            and not exists (select 1 from booking_cancellations bc join classes c on c.id = bc.class_id
                            where bc.cancelled_at = now() and c.discipline_id is distinct from v_disc)
            and not exists (select 1 from notifications where created_at = now());
    v_casos := v_casos || 'r'::text; v_oks := v_oks || coalesce(v_ok, false);
    v_textos := v_textos || case when v_ok
      then 'clases y disciplinas reales iguales; esta prueba no canceló ninguna reserva real ni creó notificaciones'
      else 'CAMBIÓ una clase o disciplina real, o se canceló una reserva real, o se creó una notificación' end;

    raise exception '%', c_fin;
  exception when others then
    if sqlerrm <> c_fin then
      v_casos := v_casos || '!'::text; v_oks := v_oks || false;
      v_textos := v_textos || ('ERROR inesperado preparando los casos: ' || sqlerrm);
    end if;
  end;

  -- ── (z) Ya deshecha la subtransacción: no quedó nada ───────────────────────────────
  select md5(coalesce((select string_agg(concat_ws(':', id, class_id, booking_date, credit_lote_id), ',' order by id)
                       from bookings where user_id = v_user), '-')
             || '|' || coalesce((select string_agg(concat_ws(':', id, remaining_credits, expires_at), ',' order by id)
                                 from user_credits where user_id = v_user), '-')
             || '|' || (select count(*)::text from xp_events where user_id = v_user)
             || '|' || (select count(*)::text from booking_cancellations where user_id = v_user)
             || '|' || (select count(*)::text from notifications where target_user_id = v_user))
    into v_socio_despues;
  v_ok := v_socio_despues = v_socio_antes
          and (select md5(string_agg(to_jsonb(c)::text, ',' order by c.id)) from classes c) = v_clases_antes
          and (select md5(string_agg(to_jsonb(x)::text, ',' order by x.id)) from disciplines x) = v_disc_antes
          and not exists (select 1 from disciplines where name like 'PRUEBA ES0 %')
          and not exists (select 1 from classes where title like 'PRUEBA ES0 %')
          and to_regprocedure('pg_temp.es0_guardar(uuid, uuid, jsonb, jsonb, uuid[], boolean, integer)') is null;
  v_casos := v_casos || 'z'::text; v_oks := v_oks || v_ok;
  v_textos := v_textos || case when v_ok
    then 'reservas, lotes, XP, cancelaciones y notificaciones de la cuenta de test, clases y disciplinas: iguales que antes; no quedó nada de prueba'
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
