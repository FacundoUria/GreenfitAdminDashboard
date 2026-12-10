-- =====================================================================================
-- TANDA ES-1 -- Baja y reactivar en un solo paso; una cuenta de baja no reserva.
-- CORRIDA EN PRODUCCIÓN EL 10/12/2026, PRUEBA 15/15 OK (0 FALLA, 0 SALTEADO). No volver a correrla
-- (la guarda "admin_cambiar_estado_socio o respaldo.tanda_es1 ya existen" la frena).
--
-- El problema (auditoría ES, 04/12/2026):
--   F1) Un socio dado de baja que tiene créditos todavía puede reservar desde la app: book_class
--       no mira profiles.active (solo lo mira el login, AuthContext.tsx:148). Si tiene la app
--       abierta, sigue reservando.
--   F5) La baja del panel son dos pasos sueltos (socios.activo y después profiles.active); si
--       falla el segundo, Seba ve "revisá la consola" y quedan a medias.
--   I8) Para encontrar la cuenta, el panel también busca por email.
--
-- Qué cambia:
--   1) Función nueva admin_cambiar_estado_socio(p_socio_id bigint, p_activo boolean) -> jsonb.
--      Solo authenticated + is_admin(). En un solo paso:
--        * Cambia la ficha (socios.activo) y la cuenta de la app (profiles.active). La cuenta
--          se busca SOLO por DNI (profiles.dni = socios.dni, como la crea el alta). Ficha sin
--          DNI o sin cuenta: cambia solo la ficha (como hoy). Si ese DNI es de una cuenta que
--          no es de socio, no cambia nada y lo dice.
--        * Baja: cancela las reservas de clases que todavía no empezaron (hora de Argentina),
--          con devolución del crédito con las mismas reglas que "Quitar de la clase"
--          (_cancelar_reserva_por_gimnasio, contexto 'quitar'), SIN notificación al socio
--          (decidido por Facu el 04/12). Motivo en booking_cancellations: 'Baja del socio'.
--          Las de hoy que ya empezaron y las pasadas no se tocan. Los créditos se conservan.
--          Solo cancela si esta baja cambió algo: dar de baja a alguien que ya estaba de baja
--          (ficha y cuenta) no hace nada, así no se pierden las reservas que Seba le hizo a
--          mano después de la baja.
--        * Reactivar: ficha y cuenta activas juntas. Las reservas canceladas no vuelven.
--        * socios.estado (texto viejo) no se toca, igual que hoy.
--        * Devuelve {activo, socio_id, tenia_cuenta, ficha_cambio, cuenta_cambio,
--          reservas_canceladas, creditos_devueltos, no_devueltos, detalle} para el aviso del
--          panel ("Se cancelaron 2 reservas; se devolvieron 2 créditos").
--   2) book_class: 4 líneas nuevas justo después de "No autenticado", antes de trabar la clase:
--      si la cuenta no está activa, 'Tu cuenta está inactiva. Contactá al gimnasio para más
--      información.' (el mismo texto del login). La cuenta se traba FOR SHARE antes que la
--      clase: si Seba da de baja al socio justo mientras reserva, una espera a la otra y la
--      baja ve (y cancela) esa reserva; una reserva que llega después de la baja se rechaza.
--      El resto de book_class queda igual, letra por letra.
--
-- Qué NO cambia: admin_book_class (Seba puede anotar a mano a un socio de baja, decidido por
-- Facu el 04/12), esta_habilitado_para_disciplina, is_active_socio, _cancelar_reserva_por_
-- gimnasio, admin_quitar_de_clase, la compra por Mercado Pago (apagado), ningún trigger,
-- política ni permiso de tabla, ningún dato existente.
-- Nota: si en el mismo instante Seba saca un horario (ES-0) y da de baja a un socio con una
-- reserva en ese horario, Postgres puede frenar una de las dos con un error de "deadlock": esa
-- no aplica nada y se reintenta. No deja nada a medias.
--
-- Guardas (si alguna falla, no se aplica nada):
--   G0) Corre como postgres.
--   G1) La función nueva y respaldo.tanda_es1 no existen.
--   G2) book_class es EXACTAMENTE la que dejó la Tanda EC (md5 = respaldo.tanda_ec_funciones.
--       huella_nueva, la del D1b del 04/12: empieza con 90c9b5fe); todavía no tiene la regla;
--       "if v_user_id is null then raise exception 'No autenticado'; end if;" aparece 1 sola
--       vez y ANTES del "from classes where id = p_class_id for update"; anon no la ejecuta,
--       authenticated sí.
--   G3) _cancelar_reserva_por_gimnasio tiene la huella del D1 del 04/12 (aeb58ac9…abf75abb),
--       es SECURITY DEFINER y anon/authenticated no la ejecutan.
--   G4) is_admin() responde true con el admin y false con el socio de test (44537978).
--   G5) Ninguna cuenta de socio con active NULL (P1) ni DNI con dos cuentas de socio (P2).
--   G6) Ningún trigger de bookings, xp_events, user_credits, booking_cancellations ni classes
--       hace UPDATE de profiles (con el FOR SHARE nuevo, eso podría trabar dos reservas
--       simultáneas del mismo socio).
--   G7) socios.id es integer/bigint, socios.activo y profiles.active son boolean; existen
--       socios.dni, profiles.dni, profiles.role, y las columnas de bookings/classes que usa.
--   G8) Los triggers de profiles y socios son los del D3 del 04/12 (huellas 57d8ca03… y
--       6db3f05d…): la baja no dispara nada más que esos.
--   G9) La ficha de test (DNI 44537978) existe una sola vez, con su cuenta de socio activa.
--   DESPUÉS:
--   G10) book_class quedó EXACTAMENTE como la armada (la de la EC + el bloque); mismo dueño,
--        permisos, security definer, volatilidad y config.
--   G11) La función nueva: SECURITY DEFINER, de postgres, plpgsql, search_path=public; EXECUTE
--        solo para authenticated (no PUBLIC ni anon).
--   G12) No cambió nada más: admin_book_class, ninguna otra función de la base, ni triggers,
--        políticas, RLS o permisos de profiles, socios, bookings, user_credits,
--        booking_cancellations, xp_events y classes.
--   G13) Humo (se deshace): Seba (API) da de baja a la ficha de test y el socio de test ya no
--        puede reservar ('Tu cuenta está inactiva…'); con la cuenta activa, book_class sigue
--        de largo después de la regla nueva.
--
-- Respaldo: respaldo.tanda_es1 (book_class antes y después, y la función nueva).
-- Antes:    investigacion_tanda_es1_baja.sql (solo lectura, E1 a E4).
-- Prueba:   prueba_tanda_es1.sql (DESPUÉS de esta migración).
-- Rollback: rollback_tanda_es1.sql.
-- Orden:    1) esta migración  2) la prueba  3) el panel nuevo. El panel viejo sigue andando
--           mientras tanto: su baja ya frena las reservas en el servidor, pero todavía no
--           cancela las reservas futuras.
-- =====================================================================================

begin;

create temp table _es1 on commit drop as
select 'public.book_class(uuid, date)'::regprocedure                  as book_class,
       'public.admin_book_class(uuid, uuid, date)'::regprocedure       as admin_book_class,
       'public.admin_cambiar_estado_socio(bigint, boolean)'::text       as fn,
       '90c9b5fe'::text                                                 as prefijo_book_class,  -- D1 del 04/12 (exacta)
       'aeb58ac99ab1806c6709eba0abf75abb'::text                         as huella_cancelar,     -- D1 del 04/12 (sin espacios)
       '57d8ca03b8c4ed7643e116a9a9908ce9'::text                         as huella_trg_profiles, -- D3 del 04/12
       '6db3f05dac1c3b5b102615f92bce3d0d'::text                         as huella_trg_socios,   -- D3 del 04/12
       'b2d1e02b-be8e-43d5-a71d-2864bc51d98c'::uuid                     as admin_id,
       '44537978'::text                                                 as dni_test,
       'Tu cuenta está inactiva. Contactá al gimnasio para más información.'::text as msj_inactiva,
       $re$if\s+v_user_id\s+is\s+null\s+then\s+raise\s+exception\s+'No autenticado'\s*;\s*end\s+if\s*;$re$::text as ancla_re,
       $re$from\s+(?:public\.)?classes\s+where\s+id\s*=\s*p_class_id\s+for\s+update$re$::text as traba_clase_re,
       $bloque$

  -- NUEVO (Tanda ES-1): una cuenta dada de baja no reserva (es el mismo texto que ve al querer
  -- entrar a la app). Traba la cuenta ANTES que la clase: si Seba la da de baja en el mismo
  -- momento, una espera a la otra y la baja ve (y cancela) esta reserva. admin_book_class no
  -- tiene esta regla (Seba puede anotar a mano a un socio de baja).
  perform 1 from public.profiles p where p.id = v_user_id and p.active for share;
  if not found then
    raise exception 'Tu cuenta está inactiva. Contactá al gimnasio para más información.';
  end if;$bloque$::text as bloque;

-- Huella de los triggers (no internos) de una tabla: la MISMA expresión del D3.
create function pg_temp.es1_huella_trg(p_tabla regclass) returns text
language sql stable as $f$
  select md5(string_agg(pg_get_triggerdef(t.oid), '|' order by t.tgname))
  from pg_trigger t
  where t.tgrelid = p_tabla and not t.tgisinternal
$f$;

-- Triggers, políticas, RLS y permisos de las tablas que tocan la baja y la reserva.
create function pg_temp.es1_huella_tablas() returns text
language sql stable as $f$
  select md5(string_agg(t.relname || '#' || t.datos, ';' order by t.relname))
  from (
    select c.relname,
           coalesce(c.relacl::text, 'NULL') || '|' || c.relrowsecurity::text || '|' || c.relforcerowsecurity::text
           || '|' || coalesce((select string_agg(a.attname || '=' || coalesce(a.attacl::text, 'NULL'), ',' order by a.attnum)
                               from pg_attribute a
                               where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped), '-')
           || '|' || coalesce((select string_agg(tg.tgname || ':' || tg.tgtype::text || ':' || tg.tgenabled::text || ':'
                                                 || tg.tgfoid::regprocedure::text, ',' order by tg.tgname)
                               from pg_trigger tg
                               where tg.tgrelid = c.oid and not tg.tgisinternal), '-')
           || '|' || coalesce((select string_agg(pol.polname || ':' || pol.polcmd::text || ':' || pol.polpermissive::text || ':'
                                                 || pol.polroles::text || ':' || coalesce(pg_get_expr(pol.polqual, pol.polrelid), '')
                                                 || ':' || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''),
                                                 ',' order by pol.polname)
                               from pg_policy pol
                               where pol.polrelid = c.oid), '-') as datos
    from pg_class c
    where c.oid in ('public.profiles'::regclass, 'public.socios'::regclass, 'public.bookings'::regclass,
                    'public.user_credits'::regclass, 'public.booking_cancellations'::regclass,
                    'public.xp_events'::regclass, 'public.classes'::regclass)
  ) t
$f$;

-- Todas las funciones de la base menos book_class y la nueva (cuerpo y permisos).
create function pg_temp.es1_huella_funciones() returns text
language sql stable as $f$
  select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                        ';' order by p.oid))
  from pg_proc p
  where p.oid <> 'public.book_class(uuid, date)'::regprocedure
    and p.oid is distinct from to_regprocedure('public.admin_cambiar_estado_socio(bigint, boolean)')::oid
    and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')
$f$;

-- ── G0 a G9 ─────────────────────────────────────────────────────────────────────────
do $guarda$
declare
  r record;
  v_ec record;
  v_def text;
  v_ancla text;
  v_traba text;
  v_veces int;
  v_mal text;
  v_test uuid;
  v_admin_es boolean;
  v_socio_es boolean;
  v_cancelar regprocedure;
begin
  select * into r from _es1;

  -- G0
  if current_user <> 'postgres' then
    raise exception 'Tanda ES-1: hay que correrla como postgres (está corriendo como %). No se aplicó nada.', current_user;
  end if;

  -- G1
  if exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = 'admin_cambiar_estado_socio')
     or to_regclass('respaldo.tanda_es1') is not null then
    raise exception 'Tanda ES-1: admin_cambiar_estado_socio o respaldo.tanda_es1 ya existen (¿ya se corrió?). No se aplicó nada.';
  end if;

  -- G2
  if to_regclass('respaldo.tanda_ec_funciones') is null then
    raise exception 'Tanda ES-1: no existe respaldo.tanda_ec_funciones (el de la Tanda EC). No se aplicó nada.';
  end if;
  select * into v_ec from respaldo.tanda_ec_funciones where funcion = 'public.book_class(uuid, date)';
  if not found then
    raise exception 'Tanda ES-1: el respaldo de la Tanda EC no tiene a book_class. No se aplicó nada.';
  end if;
  v_def := pg_get_functiondef(r.book_class);
  if md5(v_def) is distinct from v_ec.huella_nueva or left(md5(v_def), 8) <> r.prefijo_book_class then
    raise exception 'Tanda ES-1: book_class no es la que dejó la Tanda EC / la del D1 del 04/12 (huella %, se esperaba % que empieza con %). No se aplicó nada.',
      md5(v_def), v_ec.huella_nueva, r.prefijo_book_class;
  end if;
  if position('Tu cuenta está inactiva' in v_def) > 0 then
    raise exception 'Tanda ES-1: book_class ya tiene la regla de cuenta inactiva. No se aplicó nada.';
  end if;
  select count(*) into v_veces from regexp_matches(v_def, r.ancla_re, 'g');
  if v_veces <> 1 then
    raise exception 'Tanda ES-1: el chequeo de "No autenticado" aparece % vez/veces en book_class (se esperaba 1). No se aplicó nada.', v_veces;
  end if;
  v_ancla := (regexp_match(v_def, r.ancla_re))[1];
  if (length(v_def) - length(replace(v_def, v_ancla, ''))) / length(v_ancla) <> 1 then
    raise exception 'Tanda ES-1: el texto del punto de inserción aparece más de una vez en book_class. No se aplicó nada.';
  end if;
  v_traba := (regexp_match(v_def, r.traba_clase_re))[1];
  if v_traba is null or position(v_traba in v_def) <= position(v_ancla in v_def) then
    raise exception 'Tanda ES-1: en book_class no encuentro la traba de la clase DESPUÉS del chequeo de "No autenticado". No se aplicó nada.';
  end if;
  if has_function_privilege('anon', r.book_class, 'EXECUTE')
     or not has_function_privilege('authenticated', r.book_class, 'EXECUTE') then
    raise exception 'Tanda ES-1: los permisos de book_class no son los esperados (anon no, authenticated sí). No se aplicó nada.';
  end if;

  -- G3
  v_cancelar := to_regprocedure('public._cancelar_reserva_por_gimnasio(uuid, uuid, date, text, text)');
  if v_cancelar is null then
    raise exception 'Tanda ES-1: no existe _cancelar_reserva_por_gimnasio. No se aplicó nada.';
  end if;
  if md5(regexp_replace(pg_get_functiondef(v_cancelar), '\s+', '', 'g')) <> r.huella_cancelar then
    raise exception 'Tanda ES-1: _cancelar_reserva_por_gimnasio cambió desde el D1 del 04/12 (huella %, se esperaba %). No se aplicó nada.',
      md5(regexp_replace(pg_get_functiondef(v_cancelar), '\s+', '', 'g')), r.huella_cancelar;
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = v_cancelar)
     or has_function_privilege('anon', v_cancelar, 'EXECUTE')
     or has_function_privilege('authenticated', v_cancelar, 'EXECUTE') then
    raise exception 'Tanda ES-1: _cancelar_reserva_por_gimnasio no es SECURITY DEFINER o la puede ejecutar anon/authenticated. No se aplicó nada.';
  end if;

  -- G4
  if to_regprocedure('public.is_admin()') is null
     or not coalesce((select p.prosecdef from pg_proc p where p.oid = to_regprocedure('public.is_admin()')), false) then
    raise exception 'Tanda ES-1: is_admin() no existe o no es SECURITY DEFINER. No se aplicó nada.';
  end if;
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  if v_test is null then
    raise exception 'Tanda ES-1: no existe la cuenta de test (DNI %). No se aplicó nada.', r.dni_test;
  end if;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', r.admin_id, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', r.admin_id::text, true);
    v_admin_es := public.is_admin();
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', v_test::text, true);
    v_socio_es := public.is_admin();
    raise exception 'DESHACER' using errcode = 'P0999';
  exception when sqlstate 'P0999' then null;
  end;
  if v_admin_es is not true or v_socio_es is not false then
    raise exception 'Tanda ES-1: is_admin() no responde como se espera (admin: %, socio de test: %). No se aplicó nada.',
      v_admin_es, v_socio_es;
  end if;

  -- G5
  if exists (select 1 from profiles where role = 'socio' and active is null) then
    raise exception 'Tanda ES-1: hay cuentas de socio con active NULL (el D4 dio 0): con la regla nueva no podrían reservar. Avisame. No se aplicó nada.';
  end if;
  if exists (select 1 from profiles where role = 'socio' and dni is not null group by dni having count(*) > 1) then
    raise exception 'Tanda ES-1: hay DNIs con más de una cuenta de socio (el D4 dio 0). Avisame. No se aplicó nada.';
  end if;

  -- G6
  select string_agg(format('%s en %s', t.tgname, t.tgrelid::regclass), ', ' order by t.tgname) into v_mal
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
  where not t.tgisinternal
    and t.tgrelid in ('public.bookings'::regclass, 'public.xp_events'::regclass, 'public.user_credits'::regclass,
                      'public.booking_cancellations'::regclass, 'public.classes'::regclass)
    and p.prosrc ~* '\mupdate\s+(only\s+)?(public\.)?profiles\M';
  if v_mal is not null then
    raise exception 'Tanda ES-1: estos triggers actualizan profiles y podrían trabarse con la regla nueva de book_class: %. Avisame. No se aplicó nada.', v_mal;
  end if;

  -- G7: tabla, columna y tipos aceptados (udt_name; '*' = cualquier tipo).
  select string_agg(format('%s.%s (%s)', e.t, e.c, e.tipos), ', ') into v_mal
  from (values
    ('socios', 'id', 'int4|int8'), ('socios', 'activo', 'bool'), ('socios', 'dni', '*'),
    ('profiles', 'id', 'uuid'), ('profiles', 'active', 'bool'), ('profiles', 'dni', '*'), ('profiles', 'role', '*'),
    ('bookings', 'user_id', 'uuid'), ('bookings', 'class_id', 'uuid'), ('bookings', 'booking_date', 'date'),
    ('classes', 'id', 'uuid'), ('classes', 'start_time', 'time')
  ) e(t, c, tipos)
  where not exists (select 1 from information_schema.columns ic
                    where ic.table_schema = 'public' and ic.table_name = e.t and ic.column_name = e.c
                      and (e.tipos = '*' or ic.udt_name = any (string_to_array(e.tipos, '|'))));
  if v_mal is not null then
    raise exception 'Tanda ES-1: faltan columnas o tienen otro tipo: %. No se aplicó nada.', v_mal;
  end if;

  -- G8
  if pg_temp.es1_huella_trg('public.profiles') is distinct from r.huella_trg_profiles then
    raise exception 'Tanda ES-1: los triggers de profiles cambiaron desde el D3 del 04/12 (huella %). No se aplicó nada.',
      pg_temp.es1_huella_trg('public.profiles');
  end if;
  if pg_temp.es1_huella_trg('public.socios') is distinct from r.huella_trg_socios then
    raise exception 'Tanda ES-1: los triggers de socios cambiaron desde el D3 del 04/12 (huella %). No se aplicó nada.',
      pg_temp.es1_huella_trg('public.socios');
  end if;

  -- G9
  if (select count(*) from socios where dni = r.dni_test) <> 1 then
    raise exception 'Tanda ES-1: la ficha de test (DNI %) no está exactamente una vez. No se aplicó nada.', r.dni_test;
  end if;
  if not exists (select 1 from profiles where id = v_test and role = 'socio' and active) then
    raise exception 'Tanda ES-1: la cuenta de test (DNI %) no es de socio o no está activa. No se aplicó nada.', r.dni_test;
  end if;
end;
$guarda$;

-- ── Foto de antes ───────────────────────────────────────────────────────────────────
create temp table _antes on commit drop as
select pg_get_functiondef(p.oid)                        as definicion,
       coalesce(p.proacl::text, 'NULL')                 as permisos,
       p.proowner                                       as duenio,
       p.prosecdef                                      as security_definer,
       p.provolatile                                    as volatilidad,
       coalesce(array_to_string(p.proconfig, ','), '') as config,
       (select md5(pg_get_functiondef(q.oid)) || '|' || coalesce(q.proacl::text, 'NULL')
        from pg_proc q where q.oid = (select admin_book_class from _es1)) as huella_admin,
       pg_temp.es1_huella_funciones()                   as funciones,
       pg_temp.es1_huella_tablas()                      as tablas
from pg_proc p
where p.oid = (select book_class from _es1);

-- ── Respaldo ────────────────────────────────────────────────────────────────────────
create schema if not exists respaldo;
revoke all on schema respaldo from public, anon, authenticated;

-- Sin "if not exists": si ya existe, esta tanda ya se corrió y no se aplica nada.
create table respaldo.tanda_es1 (
  objeto       text primary key,
  definicion   text not null,
  huella       text not null,
  permisos     text,
  guardado_en  timestamptz not null default now()
);
revoke all on respaldo.tanda_es1 from public, anon, authenticated;

insert into respaldo.tanda_es1 (objeto, definicion, huella, permisos)
select 'antes: public.book_class(uuid, date)', a.definicion, md5(a.definicion), a.permisos
from _antes a;

-- ── El cambio 1: book_class ─────────────────────────────────────────────────────────
do $aplicar$
declare
  r record;
  a record;
  v_ancla text;
  v_nueva text;
begin
  select * into r from _es1;
  select * into a from _antes;

  -- La definición de hoy (la de la EC) + el bloque, justo después del chequeo de "No autenticado".
  v_ancla := (regexp_match(a.definicion, r.ancla_re))[1];
  v_nueva := replace(a.definicion, v_ancla, v_ancla || r.bloque);

  insert into respaldo.tanda_es1 (objeto, definicion, huella, permisos)
  values ('después: public.book_class(uuid, date)', v_nueva, md5(v_nueva), a.permisos);

  execute v_nueva;
end;
$aplicar$;

-- ── El cambio 2: la función nueva ───────────────────────────────────────────────────
create function public.admin_cambiar_estado_socio(p_socio_id bigint, p_activo boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  c_zona        constant text := 'America/Argentina/Mendoza';
  c_motivo      constant text := 'Baja del socio';
  v_ficha       record;
  v_cuenta      record;
  v_tiene       boolean := false;
  v_ficha_cambio  boolean;
  v_cuenta_cambio boolean := false;
  v_b           record;
  v_res         jsonb;
  v_detalle     jsonb := '[]'::jsonb;
  v_canceladas  integer := 0;
  v_devueltos   integer := 0;
begin
  -- Tanda ES-1: dar de baja o reactivar a un socio, ficha y cuenta juntas, en un solo paso.
  -- La baja cancela sus reservas de clases que todavía no empezaron (con devolución, como
  -- "Quitar de la clase"), sin notificación al socio.
  if not public.is_admin() then
    raise exception 'Esta acción requiere permisos de administrador.';
  end if;
  if p_socio_id is null or p_activo is null then
    raise exception 'Los datos no llegaron bien. Actualizá la página y volvé a intentar.';
  end if;

  -- La ficha primero y después la cuenta (el mismo orden que el cambio de DNI de la Tanda CD).
  select s.id, s.dni, s.activo into v_ficha
  from socios s where s.id = p_socio_id
  for no key update;
  if not found then
    raise exception 'Ese socio ya no existe. Actualizá la página.';
  end if;

  -- La cuenta de la app: la del mismo DNI (así la crea el alta). Sin DNI o sin cuenta, solo
  -- cambia la ficha, como hoy.
  if v_ficha.dni is not null then
    select p.id, p.role, p.active into v_cuenta
    from profiles p where p.dni = v_ficha.dni
    for no key update;
    v_tiene := found;
    if v_tiene and v_cuenta.role is distinct from 'socio' then
      raise exception 'El DNI de esta ficha es el de una cuenta que no es de socio, así que no se cambió nada. Revisá el DNI de la ficha.';
    end if;
  end if;

  v_ficha_cambio := v_ficha.activo is distinct from p_activo;
  v_cuenta_cambio := v_tiene and v_cuenta.active is distinct from p_activo;

  -- La cuenta. Desde acá (y desde el FOR NO KEY UPDATE de arriba) una reserva de este socio
  -- que esté en curso termina antes, y una que llegue después ve la cuenta ya de baja.
  if v_cuenta_cambio then
    update profiles set active = p_activo where id = v_cuenta.id;
  end if;

  -- Baja: cancelar las reservas de clases que todavía no empezaron. Solo si esta baja cambió
  -- algo (si ya estaba de baja, las reservas que Seba le hizo a mano después se respetan).
  if not p_activo and v_tiene and (v_ficha_cambio or v_cuenta_cambio) then
    for v_b in
      select b.user_id, b.class_id, b.booking_date
      from bookings b
      join classes c on c.id = b.class_id
      where b.user_id = v_cuenta.id
        and (b.booking_date + c.start_time) at time zone c_zona > now()
      order by b.booking_date, c.start_time, b.id
    loop
      begin
        v_res := public._cancelar_reserva_por_gimnasio(v_b.user_id, v_b.class_id, v_b.booking_date, c_motivo, 'quitar');
      exception when others then
        -- La canceló el socio recién: ya no hay nada que cancelar.
        if sqlerrm = 'Ese socio no tenía una reserva en esta clase' then
          continue;
        end if;
        raise;
      end;
      v_canceladas := v_canceladas + 1;
      if coalesce((v_res->>'reintegrado')::boolean, false) then
        v_devueltos := v_devueltos + 1;
      end if;
      v_detalle := v_detalle || jsonb_build_array(v_res);
    end loop;
  end if;

  -- La ficha (socios.estado, el texto viejo, no se toca: igual que hoy).
  if v_ficha_cambio then
    update socios set activo = p_activo where id = v_ficha.id;
  end if;

  return jsonb_build_object(
    'activo', p_activo,
    'socio_id', v_ficha.id,
    'tenia_cuenta', v_tiene,
    'ficha_cambio', v_ficha_cambio,
    'cuenta_cambio', v_cuenta_cambio,
    'reservas_canceladas', v_canceladas,
    'creditos_devueltos', v_devueltos,
    'no_devueltos', coalesce((select jsonb_agg(e->>'mensaje_admin')
                              from jsonb_array_elements(v_detalle) e
                              where not coalesce((e->>'reintegrado')::boolean, false)
                                and e->>'motivo' is distinct from 'aparatos_sin_creditos'), '[]'::jsonb),
    'detalle', v_detalle);
end;
$fn$;

revoke all on function public.admin_cambiar_estado_socio(bigint, boolean) from public;
revoke all on function public.admin_cambiar_estado_socio(bigint, boolean) from anon;
grant execute on function public.admin_cambiar_estado_socio(bigint, boolean) to authenticated;

insert into respaldo.tanda_es1 (objeto, definicion, huella, permisos)
select 'función public.admin_cambiar_estado_socio(bigint, boolean)',
       pg_get_functiondef(p.oid), md5(pg_get_functiondef(p.oid)), coalesce(p.proacl::text, 'NULL')
from pg_proc p
where p.oid = 'public.admin_cambiar_estado_socio(bigint, boolean)'::regprocedure;

-- ── G10 a G13: después ──────────────────────────────────────────────────────────────
do $despues$
declare
  r record;
  a record;
  e record;
  d record;
  f record;
  v_test uuid;
  v_ficha bigint;
  v_res jsonb;
  v_err text;
  v_msg text;
  v_msg2 text;
  v_ficha_activo boolean;
  v_cuenta_activa boolean;
  v_manana date := (now() at time zone 'America/Argentina/Mendoza')::date + 1;
begin
  select * into r from _es1;
  select * into a from _antes;
  select * into e from respaldo.tanda_es1 where objeto = 'después: public.book_class(uuid, date)';

  -- G10
  if pg_get_functiondef(r.book_class) <> e.definicion then
    raise exception 'Tanda ES-1: book_class no quedó exactamente como la definición armada. Se deshace todo.';
  end if;
  if position(r.msj_inactiva in pg_get_functiondef(r.book_class)) = 0
     or replace(pg_get_functiondef(r.book_class), r.bloque, '') <> a.definicion then
    raise exception 'Tanda ES-1: book_class no es la de antes + el bloque nuevo. Se deshace todo.';
  end if;
  select coalesce(p.proacl::text, 'NULL') as permisos, p.proowner as duenio, p.prosecdef as security_definer,
         p.provolatile as volatilidad, coalesce(array_to_string(p.proconfig, ','), '') as config
    into d from pg_proc p where p.oid = r.book_class;
  if d.permisos <> a.permisos or d.duenio <> a.duenio or d.security_definer <> a.security_definer
     or d.volatilidad <> a.volatilidad or d.config <> a.config then
    raise exception 'Tanda ES-1: cambiaron el dueño, los permisos o los atributos de book_class. Se deshace todo.';
  end if;

  -- G11
  select p.prosecdef, pg_get_userbyid(p.proowner) as duenio,
         coalesce(array_to_string(p.proconfig, ','), '') as config, l.lanname
    into f
  from pg_proc p
  join pg_language l on l.oid = p.prolang
  where p.oid = to_regprocedure(r.fn);
  if not found or not f.prosecdef or f.duenio <> 'postgres' or f.config <> 'search_path=public' or f.lanname <> 'plpgsql' then
    raise exception 'Tanda ES-1: la función no quedó SECURITY DEFINER, de postgres, plpgsql y con search_path=public. Se deshace todo.';
  end if;
  if has_function_privilege('anon', r.fn, 'EXECUTE')
     or not has_function_privilege('authenticated', r.fn, 'EXECUTE')
     or exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) x
                where p.oid = to_regprocedure(r.fn) and x.grantee = 0) then
    raise exception 'Tanda ES-1: permisos de la función incorrectos (%). Se deshace todo.',
      (select coalesce(proacl::text, 'por defecto') from pg_proc where oid = to_regprocedure(r.fn));
  end if;

  -- G12
  if (select md5(pg_get_functiondef(q.oid)) || '|' || coalesce(q.proacl::text, 'NULL')
      from pg_proc q where q.oid = r.admin_book_class) <> a.huella_admin then
    raise exception 'Tanda ES-1: cambió admin_book_class. Se deshace todo.';
  end if;
  if pg_temp.es1_huella_funciones() <> a.funciones then
    raise exception 'Tanda ES-1: cambió alguna otra función de la base. Se deshace todo.';
  end if;
  if pg_temp.es1_huella_tablas() <> a.tablas then
    raise exception 'Tanda ES-1: cambiaron triggers, políticas, RLS o permisos de alguna tabla. Se deshace todo.';
  end if;

  -- G13: humo (cada parte se deshace).
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  select s.id into v_ficha from socios s where s.dni = r.dni_test;
  begin
    execute 'set local role authenticated';
    perform set_config('request.jwt.claims', json_build_object('sub', r.admin_id, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', r.admin_id::text, true);
    v_res := public.admin_cambiar_estado_socio(v_ficha, false);
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', v_test::text, true);
    begin
      perform public.book_class(gen_random_uuid(), v_manana);
      v_msg := 'RESERVÓ';
    exception when others then
      v_msg := sqlerrm;
    end;
    execute 'reset role';
    select s.activo into v_ficha_activo from socios s where s.id = v_ficha;
    select p.active into v_cuenta_activa from profiles p where p.id = v_test;
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then v_err := sqlerrm;
  end;
  if v_err is not null or v_res is null
     or (v_res->>'activo')::boolean is distinct from false
     or (v_res->>'tenia_cuenta')::boolean is distinct from true
     or v_ficha_activo is distinct from false or v_cuenta_activa is distinct from false
     or v_msg is distinct from r.msj_inactiva then
    raise exception 'Tanda ES-1: humo -- la baja de la ficha de test o el rechazo de la reserva no anduvo (error: %, respuesta: %, ficha activa: %, cuenta activa: %, reservar: %). Se deshace todo.',
      coalesce(v_err, '-'), coalesce((v_res - 'detalle')::text, '-'), v_ficha_activo, v_cuenta_activa, coalesce(v_msg, '-');
  end if;

  -- Con la cuenta activa, book_class sigue de largo después de la regla nueva (con una clase
  -- que no existe, frena más adelante: nunca con el mensaje de cuenta inactiva).
  begin
    execute 'set local role authenticated';
    perform set_config('request.jwt.claims', json_build_object('sub', v_test, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', v_test::text, true);
    perform public.book_class(gen_random_uuid(), v_manana);
    v_msg2 := 'RESERVÓ';
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then v_msg2 := sqlerrm;
  end;
  if v_msg2 is null or v_msg2 in (r.msj_inactiva, 'No autenticado', 'RESERVÓ') then
    raise exception 'Tanda ES-1: humo -- con la cuenta activa, book_class no siguió de largo (dio %). Se deshace todo.',
      coalesce(v_msg2, '-');
  end if;

  raise notice 'Tanda ES-1 aplicada: book_class rechaza cuentas inactivas y admin_cambiar_estado_socio creada. Huella nueva de book_class: % (con cuenta activa, una clase inexistente dio: %).',
    e.huella, v_msg2;
end;
$despues$;

drop function pg_temp.es1_huella_trg(regclass);
drop function pg_temp.es1_huella_tablas();
drop function pg_temp.es1_huella_funciones();

commit;
