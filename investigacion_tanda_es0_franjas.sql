-- =====================================================================================
-- TANDA ES-0 (sacar un horario sin perder historial) -- CONTROL PREVIO (SOLO LECTURA).
-- Son SELECT: no modifican nada (no crean funciones ni tablas, ni siquiera temporales).
-- Correr DE A UNA (el editor muestra solo la última grilla) y pasarme el resultado de cada una.
-- CORRIDA EN PRODUCCIÓN EL 04/12/2026, antes de la migración (que dio 19 OK en la prueba): F1, F2
-- y F4 dieron lo esperado. La F3 fallaba por el tipo de k.contype (se corrigió con ::text) y dio
-- disciplines_name_key UNIQUE (name) y kind con su CHECK.
--
--   F1  todas las FK que apuntan a classes, a bookings y a disciplines, con ON DELETE y ON UPDATE
--       (la cadena disciplines -> classes -> bookings: qué se borra solo y qué frena)
--   F2  quién borra clases hoy: funciones, triggers de DELETE y tareas de pg_cron
--   F3  columnas y restricciones de disciplines (lo que va a escribir la función nueva)
--   F4  la cuenta de test 44537978 y el admin: lo que necesita la prueba
-- La migración no necesita que me pegues ningún valor: sus guardas miran todo esto solas.
-- Esto es para que veas antes de correrla que ningún flujo depende del CASCADE.
-- =====================================================================================


-- ============================================================
-- F1 -- FK que apuntan a classes, bookings y disciplines.
-- Espero: bookings_class_id_fkey = CASCADE (lo que dijo la C3). Las demás, como estén: la
-- migración no las toca, solo verifica que queden iguales.
-- ============================================================
select format('%I.%I', n.nspname, c.relname)                      as tabla,
       (select string_agg(a.attname, ', ' order by a.attnum)
        from pg_attribute a
        where a.attrelid = k.conrelid and a.attnum = any (k.conkey))  as columna,
       k.confrelid::regclass::text                                 as apunta_a,
       k.conname                                                   as fk,
       case k.confdeltype when 'a' then 'NO ACTION' when 'r' then 'RESTRICT' when 'c' then 'CASCADE'
                          when 'n' then 'SET NULL' when 'd' then 'SET DEFAULT' end as on_delete,
       case k.confupdtype when 'a' then 'NO ACTION' when 'r' then 'RESTRICT' when 'c' then 'CASCADE'
                          when 'n' then 'SET NULL' when 'd' then 'SET DEFAULT' end as on_update,
       k.condeferrable                                             as diferible,
       k.convalidated                                              as validada
from pg_constraint k
join pg_class c on c.oid = k.conrelid
join pg_namespace n on n.oid = c.relnamespace
where k.contype = 'f'
  and k.confrelid in ('public.classes'::regclass, 'public.bookings'::regclass, 'public.disciplines'::regclass)
order by apunta_a, tabla, fk;


-- ============================================================
-- F2 -- Quién borra clases. Espero 0 funciones, 0 triggers de DELETE en classes y 0 tareas
-- de pg_cron que toquen classes. Si sale algo, lo miro antes de pasar la FK a RESTRICT.
-- ============================================================
select 'función que borra de classes' as que,
       p.oid::regprocedure::text       as detalle
from pg_proc p
where p.pronamespace not in (select oid from pg_namespace where nspname in ('pg_catalog', 'information_schema'))
  and p.prosrc ~* '\mdelete\s+from\s+(only\s+)?(public\.)?classes\M'
union all
select 'trigger de DELETE en ' || t.tgrelid::regclass::text,
       t.tgname || ' -> ' || t.tgfoid::regprocedure::text
from pg_trigger t
where not t.tgisinternal
  and t.tgrelid in ('public.classes'::regclass, 'public.bookings'::regclass)
  and t.tgtype & 8 = 8
union all
select 'tareas de pg_cron que nombran classes',
       coalesce((xpath('/row/n/text()',
                       query_to_xml('select string_agg(jobname || '': '' || command, '' | '') as n
                                     from cron.job where command ~* ''\mclasses\M''',
                                    false, true, '')))[1]::text, '(ninguna)')
where to_regclass('cron.job') is not null
union all
select 'pg_cron', 'no está instalado'
where to_regclass('cron.job') is null
union all
select 'resumen', 'si arriba no salió ninguna función, trigger ni tarea: nadie borra clases fuera del panel'
order by 1, 2;


-- ============================================================
-- F3 -- Columnas y restricciones de disciplines. Espero: name único, kind con su CHECK,
-- description, default_capacity, is_active y show_in_agenda.
-- ============================================================
select 'columna'                                              as que,
       c.column_name::text                                    as nombre,
       c.data_type || ' | null: ' || c.is_nullable
         || ' | default: ' || coalesce(c.column_default, '-')  as detalle
from information_schema.columns c
where c.table_schema = 'public' and c.table_name = 'disciplines'
union all
select 'restricción ' || k.contype::text, k.conname::text, pg_get_constraintdef(k.oid)
from pg_constraint k
where k.conrelid = 'public.disciplines'::regclass
union all
select 'trigger', t.tgname::text, pg_get_triggerdef(t.oid)
from pg_trigger t
where t.tgrelid = 'public.disciplines'::regclass and not t.tgisinternal
order by 1, 2;


-- ============================================================
-- F4 -- Lo que necesita la prueba. Espero: cuenta de test socio y activa, admin presente,
-- plan vigente con fecha (la prueba le da un lote propio con esa misma fecha) y un día
-- libre desde mañana.
-- ============================================================
select 'cuenta de test' as que,
       coalesce((select format('role=%s · active=%s', role, active) from public.profiles where dni = '44537978'),
                'NO EXISTE') as detalle
union all
select 'admin b2d1e02b',
       coalesce((select format('role=%s', role) from public.profiles
                 where id = 'b2d1e02b-be8e-43d5-a71d-2864bc51d98c'), 'NO EXISTE')
union all
select 'vence el plan vigente',
       coalesce((select to_char(max(uc.expires_at) at time zone 'America/Argentina/Mendoza', 'DD/MM/YYYY HH24:MI')
                 from public.user_credits uc
                 join public.profiles p on p.id = uc.user_id
                 where p.dni = '44537978' and uc.expires_at > now()
                   and (uc.remaining_credits > 0 or uc.remaining_credits is null)),
                'sin plan vigente (la prueba usa hoy + 40 días)')
union all
select 'primer día no cerrado desde mañana',
       (select to_char(min(g.d), 'DD/MM/YYYY')
        from generate_series((now() at time zone 'America/Argentina/Mendoza')::date + 1,
                             (now() at time zone 'America/Argentina/Mendoza')::date + 30,
                             interval '1 day') g(d)
        where not exists (select 1 from public.closed_days cd where cd.fecha = g.d::date))
union all
select 'reservas de la cuenta de test desde hoy',
       (select count(*)::text from public.bookings b join public.profiles p on p.id = b.user_id
        where p.dni = '44537978'
          and b.booking_date >= (now() at time zone 'America/Argentina/Mendoza')::date);
