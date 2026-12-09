-- =====================================================================================
-- PRUEBA de supabase_migration_tanda_psc_pendientes_cubiertos.sql. Cuenta de test DNI 44537978.
-- CORRIDA EN PRODUCCIÓN EL 09/12/2026 (después de la migración): 22 de 22 OK.
--
-- NO DEJA NADA: es un único bloque DO que termina SIEMPRE con un error a propósito
-- ("PRUEBA PSC TERMINADA -- se deshizo todo"). El mensaje de ese error ES el informe:
-- "N de M OK" y una línea por chequeo.
--
-- Cómo corre:
--   * Se corre DESPUÉS de la migración. Antes, (0), (a), (C1), (C4), (C5), (C8), (C11) y
--     (C12a) fallan: (C1) es justo el caso de Leo Ortiz.
--   * Los casos van dentro de una subtransacción que se deshace al final. Lo que se toca de la
--     cuenta de test (envejecer y vencer sus lotes, su ficha, lotes, dos disciplinas de prueba y
--     un lote de Aparatos en la cuenta del admin para el caso C15) se hace SOLO adentro. El
--     caso (l) se mide DESPUÉS de deshacerla.
--   * "Envejecer" = created_at a hace 90 días y expires_at al pasado: así ningún lote real de la
--     cuenta de test cuenta como "cargado desde el pago" ni como "cubre la ficha".
--   * Todos los lotes de los casos se crean AYER a las 20:32 AR (antes del último pago, que es
--     HOY): con el criterio de Pendientes-UP solo, el socio figuraría siempre; lo que decide
--     es la condición nueva. La excepción es (C14), que prueba que Pendientes-UP sigue igual.
--   * "Cubre" = el lote vence a las 23:59:59.999999 AR del día de la ficha (corte de la regla D)
--     o después.
--   * Sesión simulada (request.jwt.claims, local a la transacción): el primer admin de profiles
--     para la lista; la cuenta de test para el caso (C18).
--   * Fechas relativas a HOY en Argentina. Evitar correrla justo alrededor de las 00:00.
--   * El candado T7 (una sola fecha vigente) es diferido: chequea al COMMIT y esto nunca
--     commitea. Igual, cada caso deja como mucho una fecha vigente.
-- =====================================================================================

do $prueba$
declare
  c_zona constant text := 'America/Argentina/Mendoza';
  c_fin_casos constant text := 'FIN_CASOS_PSC';
  c_dni constant text := '44537978';
  v_user uuid;
  v_admin uuid;
  v_socio_id bigint;
  v_aparatos uuid;
  v_nombre_aparatos text;
  v_disc_a uuid;
  v_nombre_a text;
  v_disc_b uuid;
  v_hoy date := (now() at time zone c_zona)::date;
  v_ayer_2032 timestamptz;
  v_n int;
  v_txt text;
  v_err text;
  v_up text;
  v_huella_antes text;
  v_huella_despues text;
  v_acl text;
  ok int := 0;
  total int := 0;
  informe text := '';
begin
  v_ayer_2032 := ((v_hoy - 1)::timestamp + time '20:32') at time zone c_zona;

  -- ── Preparación (fuera de la subtransacción) ──────────────────────────────────────
  select id into v_user from profiles where dni = c_dni;
  if v_user is null then
    raise exception 'No existe el perfil con DNI 44537978.';
  end if;
  select id into v_admin from profiles where role = 'admin' order by created_at limit 1;
  if v_admin is null then
    raise exception 'No hay ningún perfil admin.';
  end if;
  select count(*), min(id::bigint) into v_n, v_socio_id from socios where dni = c_dni;
  if v_n <> 1 then
    raise exception 'PRUEBA PSC: la cuenta de test tiene que tener exactamente 1 ficha en socios (tiene %). No se probó nada.', v_n;
  end if;
  if (select count(*) from disciplines where kind = 'membership') <> 1 then
    raise exception 'PRUEBA PSC: tiene que haber exactamente 1 disciplina membership (Aparatos). No se probó nada.';
  end if;
  select id, name into v_aparatos, v_nombre_aparatos from disciplines where kind = 'membership';

  -- Huella de TODO lo real de la cuenta de test (y de los lotes del admin, por el caso C15).
  select md5(coalesce((
           select string_agg(concat_ws(':', id, user_id, discipline_id, remaining_credits, expires_at, created_at), ',' order by id)
           from user_credits where user_id in (v_user, v_admin)), '-')
         || '|' || coalesce((
           select string_agg(concat_ws(':', s.id, s.plan, s.creditos, s.fecha_vencimiento, s.ultimo_pago, s.estado, s.activo), ',' order by s.id)
           from socios s where s.dni = c_dni), '-')
         || '|' || coalesce((select dni from profiles where id = v_user), '-'))
    into v_huella_antes;

  -- ── (0) La migración está aplicada ────────────────────────────────────────────────
  total := total + 1;
  begin
    if to_regclass('respaldo.psc_funciones') is not null
       and md5(regexp_replace(pg_get_functiondef('public.admin_socios_pendientes_de_cargar()'::regprocedure), '\s+', '', 'g'))
           = (select huella_nueva_sin_espacios from respaldo.psc_funciones)
       and (select prosrc ~ 'uc\.created_at\s*>=' and prosrc ~ 'unnest\(s\.plan\)' and prosrc ~ '''pase libre'''
            from pg_proc where oid = 'public.admin_socios_pendientes_de_cargar()'::regprocedure) then
      ok := ok + 1; informe := informe || E'\nOK     (0) migración aplicada (huella del respaldo, criterio de Pendientes-UP + PSC)';
    else informe := informe || E'\nFALLA  (0) la migración no está aplicada'; end if;
  exception when others then
    informe := informe || E'\nFALLA  (0) la migración no está aplicada (' || sqlerrm || ')';
  end;

  -- ── (a) Permisos: iguales a los de antes; anon y public NO, authenticated SÍ ──────
  total := total + 1;
  begin
    select coalesce(proacl::text, '(por defecto)') into v_acl
    from pg_proc where oid = 'public.admin_socios_pendientes_de_cargar()'::regprocedure;
    if v_acl = (select permisos from respaldo.psc_funciones)
       and not has_function_privilege('anon', 'public.admin_socios_pendientes_de_cargar()', 'execute')
       and has_function_privilege('authenticated', 'public.admin_socios_pendientes_de_cargar()', 'execute')
       and v_acl !~ '(^|[{,])=' then
      ok := ok + 1; informe := informe || E'\nOK     (a) permisos iguales a antes (' || v_acl || ')';
    else informe := informe || E'\nFALLA  (a) permisos: ' || coalesce(v_acl, 'null'); end if;
  exception when others then
    informe := informe || E'\nFALLA  (a) ERROR: ' || sqlerrm;
  end;

  -- ── Casos: subtransacción que se deshace al final ─────────────────────────────────
  begin
    create function pg_temp.psc_como(p_user uuid) returns void language plpgsql as $f$
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
      perform set_config('request.jwt.claim.sub', p_user::text, true);
    end;
    $f$;
    -- Base de cada caso: lotes reales envejecidos y vencidos; ficha activa, pagó HOY, vence
    -- hoy + 20, con el plan que diga el caso.
    create function pg_temp.psc_base(p_user uuid, p_dni text, p_hoy date, p_plan text[]) returns void language plpgsql as $f$
    begin
      update user_credits
      set created_at = least(created_at, now() - interval '90 days'),
          expires_at = least(expires_at, now() - interval '2 days')
      where user_id = p_user;
      update socios
      set activo = true, ultimo_pago = p_hoy, fecha_vencimiento = p_hoy + 20, plan = p_plan
      where dni = p_dni;
    end;
    $f$;
    create function pg_temp.psc_lote(p_user uuid, p_disc uuid, p_saldo int, p_vence timestamptz, p_creado timestamptz) returns void language sql as $f$
      insert into user_credits (user_id, discipline_id, remaining_credits, expires_at, created_at)
      values (p_user, p_disc, p_saldo, p_vence, p_creado);
    $f$;
    -- Corte de la regla D: último microsegundo del día en Argentina.
    create function pg_temp.psc_fin_dia(p_dia date) returns timestamptz language sql as $f$
      select ((p_dia + 1)::timestamp at time zone 'America/Argentina/Mendoza') - interval '1 microsecond';
    $f$;
    create function pg_temp.psc_en_lista(p_socio bigint) returns text language sql as $f$
      select case when exists (select 1 from public.admin_socios_pendientes_de_cargar() l where l.socio_id = p_socio)
                  then 'aparece' else 'no aparece' end;
    $f$;
    -- Solo el criterio de Pendientes-UP (sin PSC), para mostrar que el caso reproduce el bug.
    create function pg_temp.psc_up(p_dni text) returns text language sql as $f$
      select case when not exists (
                    select 1 from profiles p join user_credits uc on uc.user_id = p.id
                    join socios s on s.dni = p.dni
                    where p.dni = p_dni
                      and uc.created_at >= (s.ultimo_pago::date::timestamp at time zone 'America/Argentina/Mendoza'))
                  then 'aparecía' else 'no aparecía' end;
    $f$;

    v_nombre_a := 'PRUEBA PSC A ' || gen_random_uuid();
    insert into disciplines (name, kind, is_active, show_in_agenda)
    values (v_nombre_a, 'credits', false, false)
    returning id into v_disc_a;
    insert into disciplines (name, kind, is_active, show_in_agenda)
    values ('PRUEBA PSC B ' || gen_random_uuid(), 'credits', false, false)
    returning id into v_disc_b;

    perform pg_temp.psc_como(v_admin);

    -- ── (C1) CASO LEO: plan {Aparatos}, Aparatos creado AYER 20:32 (antes del pago de hoy) que
    --         vence el día de la ficha -> NO aparece. Con Pendientes-UP solo, aparecía.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_aparatos]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_up := pg_temp.psc_up(c_dni);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' and v_up = 'aparecía' then
        ok := ok + 1; informe := informe || E'\nOK     (C1) caso Leo: Aparatos creado antes del pago que vence el día de la ficha: NO aparece (con Pendientes-UP solo aparecía)';
      else informe := informe || E'\nFALLA  (C1) ' || v_txt || ' (Pendientes-UP solo: ' || v_up || ')'; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C1) ERROR: ' || sqlerrm;
    end;

    -- ── (C2) Mismo lote pero vence el día ANTERIOR a la ficha -> aparece. (C17) Y la fila trae
    --         lo de la ficha, con las mismas columnas de siempre.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_aparatos]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 19), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C2) Aparatos que vence un día antes que la ficha: aparece';
      else informe := informe || E'\nFALLA  (C2) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C2) ERROR: ' || sqlerrm;
    end;
    total := total + 1;
    begin
      select count(*) into v_n from public.admin_socios_pendientes_de_cargar() l
      where l.socio_id = v_socio_id and l.dni = c_dni and l.plan = array[v_nombre_aparatos]
        and l.fecha_vencimiento_ficha = v_hoy + 20 and l.ultimo_pago = v_hoy;
      if v_n = 1 then
        ok := ok + 1; informe := informe || E'\nOK     (C17) la fila trae lo de la ficha (dni, plan, fecha, último pago)';
      else informe := informe || E'\nFALLA  (C17) filas con los datos esperados: ' || v_n; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C17) ERROR: ' || sqlerrm;
    end;

    -- ── (C3) Plan {A, Aparatos} y solo Aparatos cubierto -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a, v_nombre_aparatos]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C3) plan de dos disciplinas con una sola cubierta: aparece';
      else informe := informe || E'\nFALLA  (C3) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C3) ERROR: ' || sqlerrm;
    end;

    -- ── (C4) Plan {A, Aparatos} con las dos cubiertas (misma fecha) -> NO aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a, v_nombre_aparatos]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      perform pg_temp.psc_lote(v_user, v_disc_a, 8, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C4) plan de dos disciplinas, las dos cubiertas: NO aparece';
      else informe := informe || E'\nFALLA  (C4) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C4) ERROR: ' || sqlerrm;
    end;

    -- ── (C5) D3: plan {A} con un lote de A en 0 que cubre -> NO aparece (ya usó lo cargado).
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a]);
      perform pg_temp.psc_lote(v_user, v_disc_a, 0, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C5) lote en 0 que cubre la ficha: NO aparece (D3)';
      else informe := informe || E'\nFALLA  (C5) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C5) ERROR: ' || sqlerrm;
    end;

    -- ── (C6) CASO ENRIQUE: plan vacío, sin lotes -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, '{}'::text[]);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C6) caso Enrique: plan vacío y sin lotes: aparece';
      else informe := informe || E'\nFALLA  (C6) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C6) ERROR: ' || sqlerrm;
    end;

    -- ── (C7) Plan vacío con un Aparatos que cubriría -> aparece (no se puede comprobar).
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, '{}'::text[]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C7) plan vacío con Aparatos que cubriría: aparece';
      else informe := informe || E'\nFALLA  (C7) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C7) ERROR: ' || sqlerrm;
    end;

    -- ── (C8) Plan {Pase Libre} con Aparatos que cubre -> NO aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array['Pase Libre']);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C8) "Pase Libre" cubierto por Aparatos: NO aparece';
      else informe := informe || E'\nFALLA  (C8) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C8) ERROR: ' || sqlerrm;
    end;

    -- ── (C9) D4: un nombre que no está en el catálogo, con Aparatos que cubre -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array['PRUEBA PSC NO EXISTE ' || gen_random_uuid()]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C9) nombre que no está en el catálogo: aparece (D4)';
      else informe := informe || E'\nFALLA  (C9) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C9) ERROR: ' || sqlerrm;
    end;

    -- ── (C10) Plan {A} cubierto por OTRA disciplina (B) -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a]);
      perform pg_temp.psc_lote(v_user, v_disc_b, 8, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C10) lote de otra disciplina que cubre la fecha: aparece';
      else informe := informe || E'\nFALLA  (C10) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C10) ERROR: ' || sqlerrm;
    end;

    -- ── (C11) Plan con el nombre en MAYÚSCULAS y con espacios, cubierto -> NO aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array['  ' || upper(v_nombre_a) || '  ']);
      perform pg_temp.psc_lote(v_user, v_disc_a, 8, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C11) nombre en mayúsculas y con espacios: se reconoce, NO aparece';
      else informe := informe || E'\nFALLA  (C11) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C11) ERROR: ' || sqlerrm;
    end;

    -- ── (C12) Entradas vacías: {A, '', null} con A cubierto -> NO aparece; {'', null} solo -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a, '', null]);
      perform pg_temp.psc_lote(v_user, v_disc_a, 8, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C12a) plan con entradas vacías y A cubierto: NO aparece';
      else informe := informe || E'\nFALLA  (C12a) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C12a) ERROR: ' || sqlerrm;
    end;
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array['', null]::text[]);
      perform pg_temp.psc_lote(v_user, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C12b) plan solo con entradas vacías: cuenta como vacío, aparece';
      else informe := informe || E'\nFALLA  (C12b) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C12b) ERROR: ' || sqlerrm;
    end;

    -- ── (C13) Ficha que vence HOY y lote del mismo día pero vencido a las 00:00 (estilo viejo)
    --          -> aparece (no está vigente).
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a]);
      update socios set fecha_vencimiento = v_hoy where dni = c_dni;
      perform pg_temp.psc_lote(v_user, v_disc_a, 8, (v_hoy::timestamp at time zone c_zona), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C13) lote del día de la ficha pero ya vencido (00:00): aparece';
      else informe := informe || E'\nFALLA  (C13) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C13) ERROR: ' || sqlerrm;
    end;

    -- ── (C14) Pendientes-UP sigue igual: lote de A creado HOY (desde el pago) aunque NO cubra
    --          la ficha -> NO aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a]);
      perform pg_temp.psc_lote(v_user, v_disc_a, 4, pg_temp.psc_fin_dia(v_hoy + 5), now());
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C14) Pendientes-UP sigue: lote creado desde el pago, aunque no cubra: NO aparece';
      else informe := informe || E'\nFALLA  (C14) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C14) ERROR: ' || sqlerrm;
    end;

    -- ── (C15) El lote que cubre es de OTRA cuenta (la del admin) -> aparece.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_aparatos]);
      perform pg_temp.psc_lote(v_admin, v_aparatos, null, pg_temp.psc_fin_dia(v_hoy + 20), v_ayer_2032);
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C15) el lote que cubriría es de otra cuenta: aparece';
      else informe := informe || E'\nFALLA  (C15) ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C15) ERROR: ' || sqlerrm;
    end;

    -- ── (C16) Los filtros de T5 siguen (plan sin cubrir): pago hoy-35 sí; hoy-36, ficha vencida
    --          y baja NO.
    total := total + 1;
    begin
      perform pg_temp.psc_base(v_user, c_dni, v_hoy, array[v_nombre_a]);
      update socios set ultimo_pago = v_hoy - 35 where dni = c_dni;
      v_txt := pg_temp.psc_en_lista(v_socio_id);
      update socios set ultimo_pago = v_hoy - 36 where dni = c_dni;
      v_txt := v_txt || '/' || pg_temp.psc_en_lista(v_socio_id);
      update socios set ultimo_pago = v_hoy, fecha_vencimiento = v_hoy - 1 where dni = c_dni;
      v_txt := v_txt || '/' || pg_temp.psc_en_lista(v_socio_id);
      update socios set fecha_vencimiento = v_hoy + 20, activo = false where dni = c_dni;
      v_txt := v_txt || '/' || pg_temp.psc_en_lista(v_socio_id);
      if v_txt = 'aparece/no aparece/no aparece/no aparece' then
        ok := ok + 1; informe := informe || E'\nOK     (C16) filtros de T5: pago hoy-35 sí; hoy-36, ficha vencida y baja NO';
      else informe := informe || E'\nFALLA  (C16) hoy-35 / hoy-36 / vencida / baja: ' || v_txt; end if;
    exception when others then
      informe := informe || E'\nFALLA  (C16) ERROR: ' || sqlerrm;
    end;

    -- ── (C18) Un socio (no admin) no puede ver la lista: 42501.
    total := total + 1;
    v_err := null;
    begin
      perform pg_temp.psc_como(v_user);
      perform public.admin_socios_pendientes_de_cargar();
      v_err := 'SIN ERROR';
    exception when others then
      v_err := sqlstate || ' ' || sqlerrm;
    end;
    perform pg_temp.psc_como(v_admin);
    if v_err like '42501 %' then
      ok := ok + 1; informe := informe || E'\nOK     (C18) un socio no puede ver la lista (42501)';
    else informe := informe || E'\nFALLA  (C18) socio llamando a la lista: ' || coalesce(v_err, '?'); end if;

    raise exception '%', c_fin_casos;
  exception when others then
    if sqlerrm <> c_fin_casos then
      total := total + 1;
      informe := informe || E'\nFALLA  ERROR inesperado en los casos: ' || sqlerrm;
    end if;
  end;

  -- ── (l) Ya deshecha la subtransacción: lo real quedó igual ─────────────────────────
  select md5(coalesce((
           select string_agg(concat_ws(':', id, user_id, discipline_id, remaining_credits, expires_at, created_at), ',' order by id)
           from user_credits where user_id in (v_user, v_admin)), '-')
         || '|' || coalesce((
           select string_agg(concat_ws(':', s.id, s.plan, s.creditos, s.fecha_vencimiento, s.ultimo_pago, s.estado, s.activo), ',' order by s.id)
           from socios s where s.dni = c_dni), '-')
         || '|' || coalesce((select dni from profiles where id = v_user), '-'))
    into v_huella_despues;
  total := total + 1;
  if v_huella_despues = v_huella_antes
     and not exists (select 1 from disciplines where name like 'PRUEBA PSC %') then
    ok := ok + 1; informe := informe || E'\nOK     (l) créditos, ficha y perfil reales de la cuenta de test (y lotes del admin) intactos; sin disciplinas de prueba';
  else informe := informe || E'\nFALLA  (l) cambió algo real o quedó una disciplina de prueba'; end if;

  -- ── Fin: SIEMPRE con error, para deshacer todo. ─────────────────────────────────────
  raise exception 'PRUEBA PSC TERMINADA -- se deshizo todo (este error es a propósito). % de % OK.%', ok, total, informe;
end;
$prueba$;
