-- =====================================================================================
-- FOTO de la cuenta de test para la prueba de punta a punta de la Tanda CD. SOLO LECTURA.
-- Correrla 3 veces y pasarme las 3 grillas:
--   1) ANTES de cambiar nada (DNI 44537978).
--   2) Después de cambiarle el DNI a 99999961 desde el panel.
--   3) Después de volverlo a 44537978 desde el panel.
-- La 1 y la 3 tienen que ser iguales (salvo "login actualizado"). En la 2 cambian solo el DNI
-- de la ficha, de la cuenta y del login; las filas de historial (reservas, créditos, rutinas,
-- XP...) tienen que ser las mismas en las tres, porque cuelgan del mismo id.
-- Busca la cuenta por cualquiera de los dos DNIs. No muestra claves: solo si la clave es
-- 44537978 o 99999961 (true/false).
-- =====================================================================================
with cuenta as (
  select p.id from profiles p where p.dni in ('44537978', '99999961')
), ficha as (
  select s.id from socios s where s.dni in ('44537978', '99999961')
)
select 1 as orden, 'fichas con 44537978 o 99999961' as que,
       coalesce((select string_agg('id=' || s.id || ' dni=' || s.dni || ' ' || coalesce(s.nombre, '') || ' ' || coalesce(s.apellido, ''), ' | ')
                 from socios s where s.dni in ('44537978', '99999961')), 'NINGUNA') as detalle
union all
select 2, 'cuentas con 44537978 o 99999961',
       coalesce((select string_agg('id=' || p.id || ' dni=' || coalesce(p.dni, 'null') || ' email=' || coalesce(p.email, 'null')
                                   || ' role=' || coalesce(p.role, 'null') || ' activo=' || coalesce(p.active::text, 'null')
                                   || ' créditos=' || coalesce(p.credits::text, 'null'), ' | ')
                 from profiles p where p.dni in ('44537978', '99999961')), 'NINGUNA')
union all
select 3, 'login',
       coalesce((select 'email=' || u.email || ' / metadata dni=' || coalesce(u.raw_user_meta_data ->> 'dni', 'null')
                        || ' / confirmado=' || (u.email_confirmed_at is not null)::text
                        || ' / clave_es_44537978=' || (u.encrypted_password = extensions.crypt('44537978', u.encrypted_password))::text
                        || ' / clave_es_99999961=' || (u.encrypted_password = extensions.crypt('99999961', u.encrypted_password))::text
                 from auth.users u where u.id = (select id from cuenta)), 'NO HAY')
union all
select 4, 'login actualizado',
       coalesce((select u.updated_at::text from auth.users u where u.id = (select id from cuenta)), 'NO HAY')
union all
select 5, 'identidad email',
       coalesce((select string_agg('email=' || coalesce(i.identity_data ->> 'email', 'null')
                                   || ' / provider_id=' || i.provider_id, ' | ')
                 from auth.identities i where i.user_id = (select id from cuenta) and i.provider = 'email'), 'NO HAY')
union all
select 6, 'otros logins con 44537978 o 99999961 (tiene que ser 0)',
       (select count(*)::text from auth.users u
        where lower(u.email) in ('44537978@greenfit.com', '99999961@greenfit.com')
          and u.id is distinct from (select id from cuenta))
union all
select 7, 'pedidos de cuenta en la cola de pg_net con 44537978 o 99999961 (tiene que ser 0)',
       (select count(*)::text from net.http_request_queue q
        where position(convert_to('44537978@greenfit.com', 'UTF8') in coalesce(q.body, ''::bytea)) > 0
           or position(convert_to('99999961@greenfit.com', 'UTF8') in coalesce(q.body, ''::bytea)) > 0)
union all
-- Historial: filas de cada tabla de public que apuntan a la cuenta (columnas uuid) o a la
-- ficha (columnas socio_id). Solo las que tienen alguna fila.
select 8, x.que, x.filas::text
from (
  select 'filas en ' || c.table_name || '.' || c.column_name as que,
         (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I where %I = %L',
            c.table_name, c.column_name,
            case when c.data_type = 'uuid' then (select id from cuenta)::text else (select id from ficha)::text end),
            false, true, '')))[1]::text::bigint as filas
  from information_schema.columns c
  join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name
  where c.table_schema = 'public' and t.table_type = 'BASE TABLE'
    and ((c.data_type = 'uuid' and not (c.table_name = 'profiles' and c.column_name = 'id'))
         or (c.column_name = 'socio_id' and c.data_type in ('integer', 'bigint')))
) x
where x.filas > 0
order by 1, 2;
