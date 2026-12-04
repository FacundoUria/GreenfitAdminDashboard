-- =====================================================================================
-- TANDA ES-0 -- Sacar un horario sin perder historial.
-- CORRIDA EN PRODUCCIÓN EL 04/12/2026, sin error. Prueba (prueba_tanda_es0.sql): 19 OK, 0 FALLA,
-- 0 SALTEADO. NO volver a correrla (la guarda G1 la frena). Decisiones de Facu del 04/12: sin
-- aviso al socio cuando se saca un horario; sacarle un día a una franja con reservas ese día
-- queda frenado con mensaje; las otras FK de classes no se tocan.
--
-- El problema (04/12/2026):
--   * En producción bookings_class_id_fkey es ON DELETE CASCADE (el repo dice NO ACTION; lo
--     confirmó la C3 de investigacion_clase_crossfit_duplicada_21hs.sql). El tacho de franjas
--     de Disciplinas -> Editar (DisciplinaModal.jsx:175) hace un DELETE de classes: si la clase
--     no tiene nada que lo frene, se lleva todas sus reservas, también las viejas.
--   * Además guarda la disciplina primero y las franjas después, una por una: si algo falla en
--     el medio queda a medias y Seba ve "Revisá la consola".
--
-- Qué cambia:
--   1) bookings_class_id_fkey pasa de CASCADE a RESTRICT: la base nunca más borra reservas en
--      cadena. Borrar una clase con reservas falla (23503); una clase sin reservas se sigue
--      pudiendo borrar como hoy. Mismas columnas, mismo nombre, mismo ON UPDATE.
--   2) Función nueva admin_guardar_disciplina: guarda la disciplina y TODAS sus franjas en un
--      solo paso (si algo falla, no queda nada a medias). Una franja que Seba saca NO se borra:
--      queda con days_of_week = '{}' (como la "Kick"), así su historial sigue entero y deja de
--      aparecer en la agenda, la app y la landing.
--        * Antes de sacarla, cancela sus reservas que todavía no empezaron (hora de Argentina),
--          con devolución del crédito: usa _cancelar_reserva_por_gimnasio (la de "Cancelar la
--          clase del día", contexto 'clase_cancelada'), SIN notificación al socio (decidido
--          por Facu el 04/12). Motivo que queda en booking_cancellations:
--          'El gimnasio sacó este horario'.
--        * Con p_aplicar = false no escribe nada: valida y devuelve cuántas reservas se
--          cancelarían (para el texto de confirmación del panel). Con p_aplicar = true guarda;
--          si mientras tanto se anotó alguien más de lo que Seba confirmó
--          (p_reservas_confirmadas), no guarda y lo dice.
--        * Reglas que ya existían, con mensaje claro en vez de error técnico:
--            - sacarle un DÍA a una franja que tiene reservas de hoy en adelante ese día: no se
--              puede (es la regla R2 del trigger classes_validar_fecha_unica, sin cambios);
--            - sacar una franja cuya clase de HOY ya empezó y tiene reservas: tampoco (el mismo
--              trigger lo frena; además, después Seba no podría marcar esa asistencia).
--        * Valida lo mismo que el formulario de hoy (nombre, al menos un día, horas) y cada
--          franja que existe tiene que venir o para quedarse (p_franjas) o para sacarse
--          (p_sacar): si no coincide con la base, "los horarios cambiaron mientras editabas".
--      Firma: admin_guardar_disciplina(p_discipline_id uuid, p_datos jsonb, p_franjas jsonb,
--               p_sacar uuid[], p_aplicar boolean, p_reservas_confirmadas integer) -> jsonb
--        p_discipline_id  null = disciplina nueva.
--        p_datos          {name, description, default_capacity, is_active, show_in_agenda, kind}
--                         (kind solo al crear, como hoy).
--        p_franjas        las que quedan: [{id | null, dias: [0..6], hora_inicio: 'HH:MM',
--                         hora_fin: 'HH:MM'}] (id null = franja nueva).
--        p_sacar          ids de las franjas que Seba sacó con el tacho.
--      Solo authenticated + is_admin(). Sin EXECUTE para PUBLIC ni anon.
--
-- Qué NO cambia: las demás FK, ningún trigger, ninguna política ni permiso de tabla, ninguna
-- función existente (_cancelar_reserva_por_gimnasio se usa tal cual), ningún dato. No toca las
-- clases ya archivadas (la "Kick"), ni las de una sola vez, ni la "Crossfit" de las 21 h.
--
-- Guardas (si alguna falla, no se aplica nada):
--   G0) Corre como postgres.
--   G1) La función y el respaldo no existen.
--   G2) bookings_class_id_fkey existe, es bookings(class_id) -> classes(id), ON DELETE CASCADE,
--       ON UPDATE NO ACTION, MATCH SIMPLE, no diferible, validada, y es la única FK de
--       bookings.class_id.
--   G3) _cancelar_reserva_por_gimnasio tiene la huella del D1 del 04/12
--       (aeb58ac9…abf75abb), es SECURITY DEFINER y anon/authenticated no la ejecutan.
--   G4) is_admin() responde true con el admin y false con el socio de test (44537978).
--   G5) Ninguna función de la base borra de classes y ninguna tarea de pg_cron nombra classes
--       (o sea: ningún flujo depende del CASCADE).
--   G6) classes, disciplines y bookings tienen las columnas que usa la función, con su tipo.
--   DESPUÉS:
--   G7) La FK quedó RESTRICT, con las mismas columnas y opciones; sigue siendo la única.
--   G8) La función: SECURITY DEFINER, de postgres, plpgsql, search_path=public; EXECUTE solo
--       para authenticated (no PUBLIC ni anon).
--   G9) No cambió nada más: las otras FK de classes/bookings/disciplines, triggers, políticas y
--       permisos de esas tres tablas, y ninguna otra función de la base.
--   G10) Humo (se deshace): una clase nueva con una reserva no se deja borrar (23503 por
--        bookings_class_id_fkey); el admin, por la API, puede llamar a la función en modo
--        "solo revisar".
--
-- Respaldo: respaldo.tanda_es0 (la FK de antes y de después, y la función).
-- Antes:    investigacion_tanda_es0_franjas.sql (solo lectura, F1 a F4).
-- Prueba:   prueba_tanda_es0.sql (DESPUÉS de esta migración).
-- Rollback: rollback_tanda_es0.sql.
-- Orden:    1) esta migración  2) la prueba  3) el panel nuevo (el panel viejo sigue andando:
--           con reservas, el tacho viejo ahora falla en vez de borrarlas).
-- =====================================================================================

begin;

create temp table _es0 on commit drop as
select 'aeb58ac99ab1806c6709eba0abf75abb'::text      as huella_cancelar,  -- D1 del 04/12/2026 (sin espacios)
       'b2d1e02b-be8e-43d5-a71d-2864bc51d98c'::uuid  as admin_id,
       '44537978'::text                              as dni_test,
       'public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)'::text as fn;

-- Estado de la FK, en texto (columnas y opciones del catálogo, no depende del search_path).
create function pg_temp.es0_fk() returns text
language sql stable as $f$
  select string_agg(format('%s|%s(%s)->%s(%s)|del=%s|upd=%s|match=%s|diferible=%s|validada=%s',
                           k.conname, k.conrelid::regclass::text,
                           (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
                            where a.attrelid = k.conrelid and a.attnum = any (k.conkey)),
                           k.confrelid::regclass::text,
                           (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
                            where a.attrelid = k.confrelid and a.attnum = any (k.confkey)),
                           k.confdeltype, k.confupdtype, k.confmatchtype, k.condeferrable, k.convalidated),
                    ';' order by k.oid)
  from pg_constraint k
  where k.conrelid = 'public.bookings'::regclass and k.contype = 'f'
    and k.conkey = array[(select a.attnum from pg_attribute a
                          where a.attrelid = 'public.bookings'::regclass and a.attname = 'class_id')]::int2[]
$f$;

-- Las otras FK que apuntan a classes, bookings o disciplines (la de ES-0 queda afuera).
create function pg_temp.es0_huella_otras_fk() returns text
language sql stable as $f$
  select md5(coalesce(string_agg(format('%s.%s|%s|%s|%s|%s|%s|%s|%s|%s|%s',
                                        n.nspname, c.relname, k.conname, k.confrelid::regclass::text,
                                        k.confdeltype, k.confupdtype, k.confmatchtype, k.condeferrable,
                                        k.convalidated, k.conkey::text, k.confkey::text),
                                 ';' order by n.nspname, c.relname, k.conname), '-'))
  from pg_constraint k
  join pg_class c on c.oid = k.conrelid
  join pg_namespace n on n.oid = c.relnamespace
  where k.contype = 'f'
    and k.confrelid in ('public.classes'::regclass, 'public.bookings'::regclass, 'public.disciplines'::regclass)
    and not (k.conrelid = 'public.bookings'::regclass and k.conname = 'bookings_class_id_fkey')
$f$;

-- Triggers (no internos), políticas, RLS y permisos de bookings, classes y disciplines.
create function pg_temp.es0_huella_tablas() returns text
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
    where c.oid in ('public.bookings'::regclass, 'public.classes'::regclass, 'public.disciplines'::regclass)
  ) t
$f$;

-- Todas las funciones de la base menos la nueva (cuerpo y permisos).
create function pg_temp.es0_huella_funciones() returns text
language sql stable as $f$
  select md5(string_agg(p.oid::text || '=' || coalesce(p.proacl::text, 'NULL') || '=' || md5(coalesce(p.prosrc, '')),
                        ';' order by p.oid))
  from pg_proc p
  where p.oid is distinct from to_regprocedure('public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)')::oid
    and p.pronamespace not in (select n.oid from pg_namespace n where n.nspname like 'pg_temp%')
$f$;

-- ── G0 a G6 ─────────────────────────────────────────────────────────────────────────
do $guarda$
declare
  r record;
  k record;
  v_mal text;
  v_test uuid;
  v_admin_es boolean;
  v_socio_es boolean;
  v_cancelar regprocedure;
begin
  select * into r from _es0;

  -- G0
  if current_user <> 'postgres' then
    raise exception 'Tanda ES-0: hay que correrla como postgres (está corriendo como %). No se aplicó nada.', current_user;
  end if;

  -- G1
  if exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = 'admin_guardar_disciplina')
     or to_regclass('respaldo.tanda_es0') is not null then
    raise exception 'Tanda ES-0: admin_guardar_disciplina o respaldo.tanda_es0 ya existen (¿ya se corrió?). No se aplicó nada.';
  end if;

  -- G2
  select kk.* into k
  from pg_constraint kk
  where kk.conrelid = 'public.bookings'::regclass and kk.conname = 'bookings_class_id_fkey';
  if not found then
    raise exception 'Tanda ES-0: no existe bookings_class_id_fkey. No se aplicó nada.';
  end if;
  if k.contype <> 'f'
     or k.confrelid <> 'public.classes'::regclass
     or k.conkey <> array[(select a.attnum from pg_attribute a
                           where a.attrelid = 'public.bookings'::regclass and a.attname = 'class_id')]::int2[]
     or k.confkey <> array[(select a.attnum from pg_attribute a
                            where a.attrelid = 'public.classes'::regclass and a.attname = 'id')]::int2[] then
    raise exception 'Tanda ES-0: bookings_class_id_fkey no es bookings(class_id) -> classes(id) (%). No se aplicó nada.',
      pg_temp.es0_fk();
  end if;
  if k.confdeltype = 'r' then
    raise exception 'Tanda ES-0: la FK ya está en RESTRICT (¿ya se corrió?). No se aplicó nada.';
  end if;
  if k.confdeltype <> 'c' then
    raise exception 'Tanda ES-0: la FK no es CASCADE como dijo la C3 (confdeltype = %). Avisame antes de seguir. No se aplicó nada.',
      k.confdeltype;
  end if;
  if k.confupdtype <> 'a' or k.confmatchtype <> 's' or k.condeferrable or not k.convalidated then
    raise exception 'Tanda ES-0: la FK tiene opciones que no esperaba (%). No se aplicó nada.', pg_temp.es0_fk();
  end if;
  if (select count(*) from pg_constraint kk
      where kk.conrelid = 'public.bookings'::regclass and kk.contype = 'f'
        and kk.conkey = k.conkey) <> 1 then
    raise exception 'Tanda ES-0: bookings.class_id tiene más de una FK (%). No se aplicó nada.', pg_temp.es0_fk();
  end if;

  -- G3
  v_cancelar := to_regprocedure('public._cancelar_reserva_por_gimnasio(uuid, uuid, date, text, text)');
  if v_cancelar is null then
    raise exception 'Tanda ES-0: no existe _cancelar_reserva_por_gimnasio. No se aplicó nada.';
  end if;
  if md5(regexp_replace(pg_get_functiondef(v_cancelar), '\s+', '', 'g')) <> r.huella_cancelar then
    raise exception 'Tanda ES-0: _cancelar_reserva_por_gimnasio cambió desde el D1 del 04/12 (huella %, se esperaba %). No se aplicó nada.',
      md5(regexp_replace(pg_get_functiondef(v_cancelar), '\s+', '', 'g')), r.huella_cancelar;
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = v_cancelar)
     or has_function_privilege('anon', v_cancelar, 'EXECUTE')
     or has_function_privilege('authenticated', v_cancelar, 'EXECUTE') then
    raise exception 'Tanda ES-0: _cancelar_reserva_por_gimnasio no es SECURITY DEFINER o la puede ejecutar anon/authenticated. No se aplicó nada.';
  end if;

  -- G4
  if to_regprocedure('public.is_admin()') is null
     or not coalesce((select p.prosecdef from pg_proc p where p.oid = to_regprocedure('public.is_admin()')), false) then
    raise exception 'Tanda ES-0: is_admin() no existe o no es SECURITY DEFINER. No se aplicó nada.';
  end if;
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  if v_test is null then
    raise exception 'Tanda ES-0: no existe la cuenta de test (DNI %). No se aplicó nada.', r.dni_test;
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
    raise exception 'Tanda ES-0: is_admin() no responde como se espera (admin: %, socio de test: %). No se aplicó nada.',
      v_admin_es, v_socio_es;
  end if;

  -- G5
  select string_agg(p.oid::regprocedure::text, ', ' order by p.oid) into v_mal
  from pg_proc p
  where p.pronamespace not in (select n.oid from pg_namespace n
                               where n.nspname in ('pg_catalog', 'information_schema') or n.nspname like 'pg_temp%')
    and p.prosrc ~* '\mdelete\s+from\s+(only\s+)?(public\.)?classes\M';
  if v_mal is not null then
    raise exception 'Tanda ES-0: estas funciones borran de classes y podrían depender del CASCADE: %. No se aplicó nada.', v_mal;
  end if;
  if to_regclass('cron.job') is not null then
    execute $q$select string_agg(jobname || ': ' || command, ' | ') from cron.job where command ~* '\mclasses\M'$q$
      into v_mal;
    if v_mal is not null then
      raise exception 'Tanda ES-0: hay tareas de pg_cron que nombran classes: %. No se aplicó nada.', v_mal;
    end if;
  end if;

  -- G6: tabla, columna y tipos aceptados (udt_name).
  select string_agg(format('%s.%s (%s)', e.t, e.c, e.tipos), ', ') into v_mal
  from (values
    ('classes', 'id', 'uuid'), ('classes', 'title', 'text|varchar'), ('classes', 'discipline_id', 'uuid'),
    ('classes', 'instructor', 'text|varchar'), ('classes', 'capacity', 'int2|int4|int8'),
    ('classes', 'days_of_week', '_int4'), ('classes', 'start_time', 'time'), ('classes', 'end_time', 'time'),
    ('classes', 'fecha_unica', 'date'),
    ('disciplines', 'id', 'uuid'), ('disciplines', 'name', 'text|varchar'), ('disciplines', 'description', 'text|varchar'),
    ('disciplines', 'kind', 'text|varchar'), ('disciplines', 'default_capacity', 'int2|int4|int8'),
    ('disciplines', 'is_active', 'bool'), ('disciplines', 'show_in_agenda', 'bool'),
    ('bookings', 'id', 'uuid'), ('bookings', 'user_id', 'uuid'), ('bookings', 'class_id', 'uuid'),
    ('bookings', 'booking_date', 'date')
  ) e(t, c, tipos)
  where not exists (select 1 from information_schema.columns ic
                    where ic.table_schema = 'public' and ic.table_name = e.t and ic.column_name = e.c
                      and ic.udt_name = any (string_to_array(e.tipos, '|')));
  if v_mal is not null then
    raise exception 'Tanda ES-0: faltan columnas o tienen otro tipo: %. No se aplicó nada.', v_mal;
  end if;
end;
$guarda$;

-- ── Foto de antes ───────────────────────────────────────────────────────────────────
create temp table _antes on commit drop as
select pg_temp.es0_fk()                as fk,
       pg_temp.es0_huella_otras_fk()   as otras_fk,
       pg_temp.es0_huella_tablas()     as tablas,
       pg_temp.es0_huella_funciones()  as funciones;

-- ── Respaldo ────────────────────────────────────────────────────────────────────────
create schema if not exists respaldo;
revoke all on schema respaldo from public, anon, authenticated;

-- Sin "if not exists": si ya existe, esta tanda ya se corrió y no se aplica nada.
create table respaldo.tanda_es0 (
  objeto       text primary key,
  definicion   text not null,
  huella       text not null,
  permisos     text,
  guardado_en  timestamptz not null default now()
);
revoke all on respaldo.tanda_es0 from public, anon, authenticated;

insert into respaldo.tanda_es0 (objeto, definicion, huella)
select 'antes: FK bookings_class_id_fkey',
       pg_get_constraintdef(k.oid) || E'\n' || a.fk,
       md5(a.fk)
from pg_constraint k, _antes a
where k.conrelid = 'public.bookings'::regclass and k.conname = 'bookings_class_id_fkey';

-- ── El cambio 1: la FK ──────────────────────────────────────────────────────────────
-- Mismo nombre, mismas columnas, ON UPDATE NO ACTION y MATCH SIMPLE como antes; solo cambia
-- ON DELETE. Valida las reservas existentes (todas apuntan a una clase: la FK vieja lo
-- garantizaba).
alter table public.bookings
  drop constraint bookings_class_id_fkey,
  add constraint bookings_class_id_fkey
    foreign key (class_id) references public.classes (id) on delete restrict;

-- ── El cambio 2: la función ─────────────────────────────────────────────────────────
create function public.admin_guardar_disciplina(
  p_discipline_id uuid,
  p_datos jsonb,
  p_franjas jsonb,
  p_sacar uuid[] default '{}',
  p_aplicar boolean default false,
  p_reservas_confirmadas integer default 0
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  c_zona      constant text := 'America/Argentina/Mendoza';
  c_motivo    constant text := 'El gimnasio sacó este horario';
  c_hora      constant text := '^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$';
  c_uuid      constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  c_mal       constant text := 'Los datos no llegaron bien. Cerrá la ventana y volvé a abrirla.';
  c_cambiaron constant text := 'Los horarios de esta disciplina cambiaron mientras la editabas. Cerrá la ventana y volvé a abrirla.';
  v_aplicar   boolean := coalesce(p_aplicar, false);
  v_hoy       date := (now() at time zone c_zona)::date;
  v_disc_id   uuid := p_discipline_id;
  v_nombre    text;
  v_desc      text;
  v_cupo_txt  text;
  v_cupo      integer;
  v_activa    boolean;
  v_agenda    boolean;
  v_kind      text;
  v_franja    jsonb;
  v_ini_txt   text;
  v_fin_txt   text;
  v_id        uuid;
  v_dias      integer[];
  v_f_ids     uuid[] := '{}';
  v_f_dias    text[] := '{}';
  v_f_inicio  time[] := '{}';
  v_f_fin     time[] := '{}';
  v_quedan    uuid[] := '{}';   -- franjas que ya existen y siguen
  v_sacar     uuid[] := '{}';   -- franjas que se sacan
  v_activas   uuid[] := '{}';   -- franjas semanales con días, hoy, en la base
  v_cancelar  uuid[] := '{}';   -- reservas que todavía no empezaron, de las franjas que se sacan
  v_ayer      integer := 0;
  v_txt       text;
  v_b         record;
  v_res       jsonb;
  v_detalle   jsonb := '[]'::jsonb;
  v_canceladas integer := 0;
  v_devueltos  integer := 0;
  v_nuevas     integer := 0;
  v_cambiadas  integer := 0;
begin
  -- Tanda ES-0: guarda la disciplina y todas sus franjas en un solo paso. Una franja que se
  -- saca NO se borra: queda con days_of_week = '{}' (su historial sigue entero), y antes se
  -- cancelan sus reservas que todavía no empezaron, devolviendo el crédito. Sin notificación.
  if not public.is_admin() then
    raise exception 'Esta acción requiere permisos de administrador.';
  end if;

  -- ── 1) Datos de la disciplina: las mismas reglas que el formulario ────────────────
  if jsonb_typeof(p_datos) is distinct from 'object' then
    raise exception '%', c_mal;
  end if;
  v_nombre := nullif(btrim(p_datos->>'name'), '');
  if v_nombre is null then
    raise exception 'El nombre es obligatorio.';
  end if;
  v_desc := nullif(btrim(p_datos->>'description'), '');
  v_cupo_txt := nullif(btrim(p_datos->>'default_capacity'), '');
  if v_cupo_txt is not null then
    if v_cupo_txt !~ '^[0-9]{1,6}$' or v_cupo_txt::integer < 1 then
      raise exception 'El cupo (o los días de vigencia) tiene que ser un número entero mayor a 0.';
    end if;
    v_cupo := v_cupo_txt::integer;
  end if;
  if jsonb_typeof(p_datos->'is_active') is distinct from 'boolean'
     or jsonb_typeof(p_datos->'show_in_agenda') is distinct from 'boolean' then
    raise exception '%', c_mal;
  end if;
  v_activa := (p_datos->>'is_active')::boolean;
  v_agenda := (p_datos->>'show_in_agenda')::boolean;

  if v_disc_id is null then
    -- El tipo se elige solo al crear (como hoy).
    v_kind := p_datos->>'kind';
    if v_kind is null or v_kind not in ('credits', 'membership') then
      raise exception 'Elegí el tipo de disciplina (por créditos o por vencimiento).';
    end if;
  else
    if v_aplicar then
      perform 1 from disciplines d where d.id = v_disc_id for update;
    else
      perform 1 from disciplines d where d.id = v_disc_id;
    end if;
    if not found then
      raise exception 'Esa disciplina ya no existe. Cerrá la ventana y actualizá la página.';
    end if;
  end if;

  -- ── 2) Franjas que quedan (nuevas y existentes) ───────────────────────────────────
  if jsonb_typeof(p_franjas) is distinct from 'array' then
    raise exception '%', c_mal;
  end if;
  for v_franja in select e from jsonb_array_elements(p_franjas) e loop
    if jsonb_typeof(v_franja) is distinct from 'object'
       or jsonb_typeof(v_franja->'dias') is distinct from 'array'
       or exists (select 1 from jsonb_array_elements(v_franja->'dias') d
                  where jsonb_typeof(d) <> 'number' or (d #>> '{}') !~ '^[0-6]$') then
      raise exception '%', c_mal;
    end if;
    v_dias := array(select distinct (d #>> '{}')::integer
                    from jsonb_array_elements(v_franja->'dias') d
                    order by 1);
    if cardinality(v_dias) = 0 then
      raise exception 'Cada franja horaria necesita al menos un día seleccionado.';
    end if;
    v_ini_txt := nullif(btrim(v_franja->>'hora_inicio'), '');
    v_fin_txt := nullif(btrim(v_franja->>'hora_fin'), '');
    if v_ini_txt is null or v_fin_txt is null then
      raise exception 'Completá la hora de inicio y fin de cada franja horaria.';
    end if;
    if v_ini_txt !~ c_hora or v_fin_txt !~ c_hora then
      raise exception 'Revisá las horas de las franjas: alguna no es una hora válida.';
    end if;

    v_id := null;
    if jsonb_typeof(v_franja->'id') is not null and jsonb_typeof(v_franja->'id') <> 'null' then
      if jsonb_typeof(v_franja->'id') <> 'string' or (v_franja->>'id') !~ c_uuid then
        raise exception '%', c_mal;
      end if;
      v_id := (v_franja->>'id')::uuid;
      if v_id = any (v_quedan) then
        raise exception '%', c_cambiaron;
      end if;
      v_quedan := array_append(v_quedan, v_id);
    end if;

    v_f_ids    := array_append(v_f_ids, v_id);
    v_f_dias   := array_append(v_f_dias, v_dias::text);
    v_f_inicio := array_append(v_f_inicio, v_ini_txt::time);
    v_f_fin    := array_append(v_f_fin, v_fin_txt::time);
  end loop;

  v_sacar := array(select distinct s from unnest(coalesce(p_sacar, '{}'::uuid[])) s where s is not null);

  -- ── 3) Lo que hay hoy en la base: cada franja tiene que quedar o sacarse ──────────
  if v_disc_id is not null then
    if v_aplicar then
      -- Bloquea las franjas hasta el final: una reserva que llegue mientras tanto (book_class
      -- y admin_book_class bloquean la clase antes de validar el día) espera y después ve la
      -- franja ya sacada.
      perform 1 from classes c
      where c.discipline_id = v_disc_id and c.fecha_unica is null
      order by c.id
      for update;
    end if;
    v_activas := array(select c.id from classes c
                       where c.discipline_id = v_disc_id and c.fecha_unica is null
                         and coalesce(cardinality(c.days_of_week), 0) > 0
                       order by c.id);
  end if;

  if exists (select 1 from unnest(v_quedan) x where not (x = any (v_activas)))
     or exists (select 1 from unnest(v_sacar) x where not (x = any (v_activas)) or x = any (v_quedan))
     or exists (select 1 from unnest(v_activas) x where not (x = any (v_quedan)) and not (x = any (v_sacar))) then
    raise exception '%', c_cambiaron;
  end if;

  -- ── 4) Reglas que ya existían, con mensaje claro ──────────────────────────────────
  -- Sacarle un día a una franja que tiene reservas de hoy en adelante ese día: no (la regla
  -- R2 del trigger classes_validar_fecha_unica, igual que hoy).
  select string_agg(format('%s a las %s (%s %s)', to_char(x.booking_date, 'DD/MM'), x.hora, x.n,
                           case when x.n = 1 then 'reserva' else 'reservas' end),
                    ', ' order by x.booking_date, x.hora)
    into v_txt
  from (
    select b.booking_date, to_char(c.start_time, 'HH24:MI') as hora, count(*) as n
    from unnest(v_f_ids, v_f_dias) as f(id, dias)
    join classes c on c.id = f.id
    join bookings b on b.class_id = c.id
    where b.booking_date >= v_hoy
      and extract(dow from b.booking_date)::integer = any (c.days_of_week)
      and not (extract(dow from b.booking_date)::integer = any (f.dias::integer[]))
    group by b.booking_date, c.start_time
  ) x;
  if v_txt is not null then
    raise exception 'Hay reservas de hoy en adelante en los días que le sacás a una franja: %. Cancelá primero la clase en esas fechas desde Clases (devuelve el crédito y avisa a los socios) y después sacá el día.', v_txt;
  end if;

  -- Sacar una franja cuya clase de hoy ya empezó y tiene reservas: no (el mismo trigger lo
  -- frena, y después no se podría marcar esa asistencia desde Clases).
  select string_agg(distinct to_char(c.start_time, 'HH24:MI'), ', ' order by to_char(c.start_time, 'HH24:MI'))
    into v_txt
  from classes c
  join bookings b on b.class_id = c.id
  where c.id = any (v_sacar)
    and b.booking_date = v_hoy
    and extract(dow from b.booking_date)::integer = any (c.days_of_week)
    and (b.booking_date + c.start_time) at time zone c_zona <= now();
  if v_txt is not null then
    raise exception 'La clase de hoy de las % ya empezó y tiene reservas: ese horario se puede sacar a partir de mañana (así hoy podés marcar la asistencia).', v_txt;
  end if;

  -- Reservas que todavía no empezaron (hora de Argentina): se cancelan con devolución.
  v_cancelar := array(select b.id
                      from bookings b
                      join classes c on c.id = b.class_id
                      where c.id = any (v_sacar)
                        and (b.booking_date + c.start_time) at time zone c_zona > now()
                      order by b.booking_date, c.start_time, b.id);
  -- Reservas de ayer: después de sacarla, la grilla de "Ayer" de Clases ya no la muestra.
  select count(*) into v_ayer
  from bookings b
  where b.class_id = any (v_sacar) and b.booking_date = v_hoy - 1;

  -- ── 5) Solo revisar: no escribe nada ──────────────────────────────────────────────
  if not v_aplicar then
    return jsonb_build_object(
      'aplicado', false,
      'discipline_id', v_disc_id,
      'franjas_a_sacar', coalesce((select jsonb_agg(jsonb_build_object(
                                             'id', c.id,
                                             'dias', to_jsonb(c.days_of_week),
                                             'hora_inicio', to_char(c.start_time, 'HH24:MI'),
                                             'hora_fin', to_char(c.end_time, 'HH24:MI'))
                                           order by c.start_time, c.id)
                                   from classes c where c.id = any (v_sacar)), '[]'::jsonb),
      'reservas_a_cancelar', cardinality(v_cancelar),
      'reservas_de_ayer', v_ayer);
  end if;

  -- ── 6) Guardar ────────────────────────────────────────────────────────────────────
  if cardinality(v_cancelar) > greatest(coalesce(p_reservas_confirmadas, 0), 0) then
    raise exception 'Mientras guardabas se anotó alguien más en los horarios que sacás. Volvé a tocar Guardar para ver cuántas reservas se cancelan.';
  end if;

  -- 6a) La disciplina (solo si cambió algo).
  begin
    if v_disc_id is null then
      insert into disciplines (name, description, kind, default_capacity, is_active, show_in_agenda)
      values (v_nombre, v_desc, v_kind, v_cupo, v_activa, v_agenda)
      returning id into v_disc_id;
    else
      update disciplines d
      set name = v_nombre, description = v_desc, default_capacity = v_cupo,
          is_active = v_activa, show_in_agenda = v_agenda
      where d.id = v_disc_id
        and (d.name, d.description, d.default_capacity, d.is_active, d.show_in_agenda)
            is distinct from (v_nombre, v_desc, v_cupo, v_activa, v_agenda);
    end if;
  exception when unique_violation then
    raise exception 'Ya existe una disciplina con ese nombre.';
  end;

  -- 6b) Cancelar las reservas que todavía no empezaron (mismo camino que "Cancelar la clase
  -- del día": devuelve el crédito con las reglas de T4). Sin notificación al socio.
  for v_b in
    select b.id, b.user_id, b.class_id, b.booking_date
    from unnest(v_cancelar) with ordinality as x(id, orden)
    join bookings b on b.id = x.id
    order by x.orden
  loop
    begin
      v_res := public._cancelar_reserva_por_gimnasio(v_b.user_id, v_b.class_id, v_b.booking_date, c_motivo, 'clase_cancelada');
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

  -- 6c) Sacar las franjas: quedan sin días, con todo su historial.
  update classes c
  set days_of_week = '{}'::integer[]
  where c.id = any (v_sacar);

  -- 6d) Las que quedan: solo si cambiaron sus días u horario (título, profesor y cupo no se tocan).
  update classes c
  set days_of_week = f.dias::integer[], start_time = f.inicio, end_time = f.fin
  from unnest(v_f_ids, v_f_dias, v_f_inicio, v_f_fin) as f(id, dias, inicio, fin)
  where c.id = f.id
    and (array(select distinct d from unnest(c.days_of_week) d order by 1), c.start_time, c.end_time)
        is distinct from (f.dias::integer[], f.inicio, f.fin);
  get diagnostics v_cambiadas = row_count;

  -- 6e) Las nuevas: como hoy (título = nombre de la disciplina, sin profesor, cupo
  -- predeterminado o 20).
  insert into classes (title, discipline_id, instructor, capacity, days_of_week, start_time, end_time)
  select v_nombre, v_disc_id, null, coalesce(v_cupo, 20), f.dias::integer[], f.inicio, f.fin
  from unnest(v_f_ids, v_f_dias, v_f_inicio, v_f_fin) with ordinality as f(id, dias, inicio, fin, orden)
  where f.id is null
  order by f.orden;
  get diagnostics v_nuevas = row_count;

  return jsonb_build_object(
    'aplicado', true,
    'discipline_id', v_disc_id,
    'franjas_nuevas', v_nuevas,
    'franjas_cambiadas', v_cambiadas,
    'franjas_sacadas', cardinality(v_sacar),
    'reservas_canceladas', v_canceladas,
    'creditos_devueltos', v_devueltos,
    'no_devueltos', coalesce((select jsonb_agg(e->>'mensaje_admin')
                              from jsonb_array_elements(v_detalle) e
                              where not coalesce((e->>'reintegrado')::boolean, false)
                                and e->>'motivo' is distinct from 'aparatos_sin_creditos'), '[]'::jsonb),
    'detalle', v_detalle);
end;
$fn$;

revoke all on function public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer) from public;
revoke all on function public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer) from anon;
grant execute on function public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer) to authenticated;

insert into respaldo.tanda_es0 (objeto, definicion, huella, permisos)
select 'después: FK bookings_class_id_fkey',
       pg_get_constraintdef(k.oid) || E'\n' || pg_temp.es0_fk(),
       md5(pg_temp.es0_fk()),
       null
from pg_constraint k
where k.conrelid = 'public.bookings'::regclass and k.conname = 'bookings_class_id_fkey'
union all
select 'función public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)',
       pg_get_functiondef(p.oid), md5(pg_get_functiondef(p.oid)), coalesce(p.proacl::text, 'NULL')
from pg_proc p
where p.oid = 'public.admin_guardar_disciplina(uuid, jsonb, jsonb, uuid[], boolean, integer)'::regprocedure;

-- ── G7 a G10: después ───────────────────────────────────────────────────────────────
do $despues$
declare
  r record;
  a record;
  f record;
  k record;
  v_test uuid;
  v_disc uuid;
  v_c uuid;
  v_estado text;
  v_con text;
  v_res jsonb;
  v_err text;
begin
  select * into r from _es0;
  select * into a from _antes;

  -- G7
  select kk.* into k
  from pg_constraint kk
  where kk.conrelid = 'public.bookings'::regclass and kk.conname = 'bookings_class_id_fkey';
  if not found or k.confdeltype <> 'r' then
    raise exception 'Tanda ES-0: la FK no quedó RESTRICT. Se deshace todo.';
  end if;
  if pg_temp.es0_fk() <> replace(a.fk, '|del=c|', '|del=r|') then
    raise exception 'Tanda ES-0: la FK quedó distinta de lo esperado (antes %, ahora %). Se deshace todo.',
      a.fk, pg_temp.es0_fk();
  end if;

  -- G8
  select p.prosecdef, pg_get_userbyid(p.proowner) as duenio,
         coalesce(array_to_string(p.proconfig, ','), '') as config, l.lanname
    into f
  from pg_proc p
  join pg_language l on l.oid = p.prolang
  where p.oid = to_regprocedure(r.fn);
  if not found or not f.prosecdef or f.duenio <> 'postgres' or f.config <> 'search_path=public' or f.lanname <> 'plpgsql' then
    raise exception 'Tanda ES-0: la función no quedó SECURITY DEFINER, de postgres, plpgsql y con search_path=public. Se deshace todo.';
  end if;
  if has_function_privilege('anon', r.fn, 'EXECUTE')
     or not has_function_privilege('authenticated', r.fn, 'EXECUTE')
     or exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) e
                where p.oid = to_regprocedure(r.fn) and e.grantee = 0) then
    raise exception 'Tanda ES-0: permisos de la función incorrectos (%). Se deshace todo.',
      (select coalesce(proacl::text, 'por defecto') from pg_proc where oid = to_regprocedure(r.fn));
  end if;

  -- G9
  if pg_temp.es0_huella_otras_fk() <> a.otras_fk then
    raise exception 'Tanda ES-0: cambió otra FK de classes, bookings o disciplines. Se deshace todo.';
  end if;
  if pg_temp.es0_huella_tablas() <> a.tablas then
    raise exception 'Tanda ES-0: cambiaron triggers, políticas, RLS o permisos de bookings, classes o disciplines. Se deshace todo.';
  end if;
  if pg_temp.es0_huella_funciones() <> a.funciones then
    raise exception 'Tanda ES-0: cambió alguna otra función de la base. Se deshace todo.';
  end if;

  -- G10: humo (cada parte se deshace).
  select p.id into v_test from profiles p where p.dni = r.dni_test;
  select c.discipline_id into v_disc from classes c where c.discipline_id is not null order by c.id limit 1;
  begin
    insert into classes (title, discipline_id, instructor, capacity, days_of_week, start_time, end_time)
    values ('PRUEBA ES0 humo', v_disc, null, 10, array[0, 1, 2, 3, 4, 5, 6], time '06:00', time '06:01')
    returning id into v_c;
    insert into bookings (user_id, class_id, booking_date)
    values (v_test, v_c, (now() at time zone 'America/Argentina/Mendoza')::date + 1);
    begin
      delete from classes where id = v_c;
      v_estado := 'BORRÓ';
    exception when others then
      get stacked diagnostics v_estado = returned_sqlstate, v_con = constraint_name;
    end;
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then v_estado := 'no se pudo armar: ' || sqlerrm;
  end;
  if v_estado is distinct from '23503' or v_con is distinct from 'bookings_class_id_fkey' then
    raise exception 'Tanda ES-0: humo -- borrar una clase con una reserva no dio 23503 por bookings_class_id_fkey (dio %, %). Se deshace todo.',
      v_estado, coalesce(v_con, '-');
  end if;

  begin
    execute 'set local role authenticated';
    perform set_config('request.jwt.claims', json_build_object('sub', r.admin_id, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', r.admin_id::text, true);
    v_res := public.admin_guardar_disciplina(
      null, jsonb_build_object('name', 'PRUEBA ES0 humo', 'kind', 'credits', 'is_active', false, 'show_in_agenda', false),
      '[]'::jsonb, '{}'::uuid[], false, 0);
    raise exception 'DESHACER' using errcode = 'P0999';
  exception
    when sqlstate 'P0999' then null;
    when others then v_err := sqlerrm;
  end;
  if v_err is not null or v_res is null or (v_res->>'aplicado')::boolean is distinct from false then
    raise exception 'Tanda ES-0: humo -- el admin por la API no pudo llamar a la función en modo revisar (%). Se deshace todo.',
      coalesce(v_err, v_res::text, 'sin respuesta');
  end if;

  raise notice 'Tanda ES-0 aplicada: bookings_class_id_fkey en RESTRICT y admin_guardar_disciplina creada.';
end;
$despues$;

drop function pg_temp.es0_fk();
drop function pg_temp.es0_huella_otras_fk();
drop function pg_temp.es0_huella_tablas();
drop function pg_temp.es0_huella_funciones();

commit;
