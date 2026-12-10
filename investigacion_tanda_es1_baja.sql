-- =====================================================================================
-- TANDA ES-1 (baja y reactivar) -- CONTROL PREVIO (SOLO LECTURA).
-- Son SELECT: no modifican nada (no crean funciones ni tablas, ni siquiera temporales).
-- CORRIDO EL 10/12/2026, antes de la migración: E1 igual_que_ec = true, E2 sin triggers que
-- toquen profiles, E3 OK. La migración se corrió en producción ese día, prueba 15/15 OK.
-- Correr DE A UNA (el editor muestra solo la última grilla) y pasarme el resultado de cada una.
--
--   E1  book_class: sigue siendo la de la EC y el punto donde van las líneas nuevas aparece 1 vez,
--       antes de trabar la clase (lo mismo que mira la guarda G2)
--   E2  triggers de las tablas que tocan la reserva y la baja: ninguno actualiza profiles (G6)
--   E3  la ficha y la cuenta de test 44537978: lo que necesitan el humo y la prueba (G9)
--   E4  cuántas fichas y cuentas están hoy en estados distintos (solo para saber: la ES-1 no
--       corrige datos)
-- La migración no necesita que me pegues ningún valor: sus guardas miran todo esto solas.
-- =====================================================================================


-- ============================================================
-- E1 -- book_class. Espero: igual_que_ec = true, empieza_90c9b5fe = true, ya_tiene_la_regla =
-- false, veces_no_autenticado = 1, antes_de_trabar_la_clase = true, anon = false,
-- authenticated = true. "alrededor" muestra el texto de ese punto.
-- ============================================================
with d as (
  select pg_get_functiondef('public.book_class(uuid, date)'::regprocedure) as def,
         $re$if\s+v_user_id\s+is\s+null\s+then\s+raise\s+exception\s+'No autenticado'\s*;\s*end\s+if\s*;$re$ as ancla_re,
         $re$from\s+(?:public\.)?classes\s+where\s+id\s*=\s*p_class_id\s+for\s+update$re$ as traba_re
), m as (
  select d.*,
         (regexp_match(d.def, d.ancla_re))[1] as ancla,
         (regexp_match(d.def, d.traba_re))[1] as traba
  from d
)
select (select r.huella_nueva from respaldo.tanda_ec_funciones r
        where r.funcion = 'public.book_class(uuid, date)') = md5(m.def)               as igual_que_ec,
       left(md5(m.def), 8) = '90c9b5fe'                                               as empieza_90c9b5fe,
       position('Tu cuenta está inactiva' in m.def) > 0                               as ya_tiene_la_regla,
       (select count(*) from regexp_matches(m.def, m.ancla_re, 'g'))                  as veces_no_autenticado,
       coalesce(position(m.traba in m.def) > position(m.ancla in m.def), false)       as antes_de_trabar_la_clase,
       has_function_privilege('anon', 'public.book_class(uuid, date)', 'EXECUTE')          as anon,
       has_function_privilege('authenticated', 'public.book_class(uuid, date)', 'EXECUTE') as authenticated,
       substr(m.def, greatest(position(m.ancla in m.def) - 80, 1), 400)               as alrededor
from m;


-- ============================================================
-- E2 -- Triggers (no internos) de bookings, xp_events, user_credits, booking_cancellations y
-- classes. Espero: actualiza_profiles = false en todos. Si alguno da true, avisame: la guarda G6
-- frena la migración.
-- ============================================================
select t.tgrelid::regclass::text                                         as tabla,
       t.tgname                                                          as trigger,
       t.tgfoid::regprocedure::text                                      as funcion,
       p.prosrc ~* '\mupdate\s+(only\s+)?(public\.)?profiles\M'          as actualiza_profiles,
       pg_get_triggerdef(t.oid)                                          as definicion
from pg_trigger t
join pg_proc p on p.oid = t.tgfoid
where not t.tgisinternal
  and t.tgrelid in ('public.bookings'::regclass, 'public.xp_events'::regclass, 'public.user_credits'::regclass,
                    'public.booking_cancellations'::regclass, 'public.classes'::regclass)
order by 1, 2;


-- ============================================================
-- E3 -- Ficha y cuenta de test. Espero: 1 ficha, activa; cuenta de socio, activa; y cuántas
-- reservas suyas todavía no empezaron (la prueba las tiene en cuenta; D5 dio 0).
-- ============================================================
select 'fichas con DNI 44537978' as que,
       (select count(*)::text from public.socios where dni = '44537978') as detalle
union all
select 'ficha de test',
       coalesce((select format('id=%s · activo=%s', s.id, coalesce(s.activo::text, 'NULL'))
                 from public.socios s where s.dni = '44537978' limit 1), 'NO EXISTE')
union all
select 'cuenta de test',
       coalesce((select format('role=%s · active=%s', p.role, coalesce(p.active::text, 'NULL'))
                 from public.profiles p where p.dni = '44537978'), 'NO EXISTE')
union all
select 'reservas de la cuenta de test que todavía no empezaron',
       (select count(*)::text
        from public.bookings b
        join public.classes c on c.id = b.class_id
        join public.profiles p on p.id = b.user_id
        where p.dni = '44537978'
          and (b.booking_date + c.start_time) at time zone 'America/Argentina/Mendoza' > now());


-- ============================================================
-- E4 -- Fichas y cuentas en estados distintos, HOY (solo cantidades; la ES-1 no corrige nada).
--   * ficha de baja con cuenta activa: la O3 dio 0. Hoy podrían reservar; después de la ES-1
--     tampoco van a poder (el servidor mira la cuenta).
--   * ficha activa con cuenta de baja: hoy no pueden entrar a la app. Después de la ES-1, si
--     tenían la app abierta, tampoco reservan.
--   * cuenta de baja con reservas que todavía no empezaron.
-- ============================================================
select 'ficha de baja con cuenta activa' as que,
       count(*) as cantidad
from public.socios s
join public.profiles p on p.dni = s.dni and p.role = 'socio'
where s.activo = false and p.active
union all
select 'ficha activa con cuenta de baja', count(*)
from public.socios s
join public.profiles p on p.dni = s.dni and p.role = 'socio'
where s.activo is distinct from false and not coalesce(p.active, false)
union all
select 'cuenta de socio de baja con reservas que todavía no empezaron', count(distinct p.id)
from public.profiles p
join public.bookings b on b.user_id = p.id
join public.classes c on c.id = b.class_id
where p.role = 'socio' and not coalesce(p.active, false)
  and (b.booking_date + c.start_time) at time zone 'America/Argentina/Mendoza' > now();
