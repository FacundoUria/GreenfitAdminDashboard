-- =====================================================================================
-- TANDA PSC (parte 3) -- "Pagos sin cargar en la app" deja afuera al socio que YA tiene en la
-- app lo que dice su ficha.
-- CORRIDA EN PRODUCCIÓN EL 09/12/2026, PRUEBA 22/22 OK. No volver a correrla (la guarda del
-- respaldo respaldo.psc_funciones la frena).
-- Plan: PLAN_TANDA_PSC.md. Prueba: prueba_tanda_psc.sql (DESPUÉS de esta). Rollback:
-- rollback_tanda_psc.sql.
--
-- El bug (producción, 09/12/2026): Leo Ortiz (42168782) figuraba en el aviso con Aparatos
-- vigente hasta el 02/01/2027, que es justo la fecha de su ficha. Su lote se creó el 01/12 a
-- las 20:32 AR y su ultimo_pago es el 02/12 (alta con Fecha de Inicio al día siguiente: el
-- alta escribe ultimo_pago = fecha de inicio). La lista solo contaba lotes CREADOS desde el
-- día del último pago, así que no lo sacaba nada.
--
-- El cambio (UNA condición más, con AND; las 5 de Pendientes-UP quedan EXACTAMENTE igual):
--   El socio tampoco figura si lo que dice la ficha ya está cubierto en la app: cada entrada
--   no vacía de socios.plan tiene, en su cuenta, un lote vigente (expires_at > now()) de esa
--   disciplina cuyo día de vencimiento en Argentina es igual o posterior a
--   socios.fecha_vencimiento.
--     * Nombre de la disciplina: sin distinguir mayúsculas ni espacios (igual que Registrar
--       Pago). "Pase Libre" cuenta como la disciplina de membresía (Aparatos).
--     * No se mira el saldo (D3): un lote en 0 que cubre cuenta como cargado. Si no, el que
--       ya usó lo que se le cargó volvería al aviso y "Cargar créditos" le regalaría más.
--     * Un nombre que no está en el catálogo (salvo "Pase Libre") no se puede cubrir: el
--       socio sigue en el aviso (D4).
--     * Plan vacío o solo con entradas vacías: no se puede comprobar nada, sigue (caso
--       Enrique Vazquez).
--   Como es un AND, SOLO SACA gente de la lista, nunca agrega: la guarda 5 lo comprueba con
--   la lista real de antes y de después.
-- Sigue igual: solo admin (42501), mismas columnas y mismo orden. Misma firma, STABLE,
-- SECURITY DEFINER, mismo search_path y mismos permisos.
--
-- El Admin no cambia por esta parte: Socios.jsx usa los socio_id que devuelve la función.
--
-- Solo reemplaza una función: ningún UPDATE/DELETE/INSERT sobre datos (el único INSERT es al
-- respaldo). Respaldo en respaldo.psc_funciones, con la definición exacta de antes:
-- rollback_tanda_psc.sql vuelve EXACTAMENTE a ella.
--
-- Guardas (si alguna falla, no se aplica nada):
--   1) HUELLA: admin_socios_pendientes_de_cargar() tiene la huella sin espacios de Pendientes-UP
--      que salió en producción el 09/12/2026 (8cda04917dba702ca97fcf3b917a4614), y es la misma
--      que guardó respaldo.pendientes_up_funciones.
--   2) No aplicada todavía (no existe respaldo.psc_funciones).
--   3) Tipos y catálogo: socios.plan es text[], user_credits.expires_at es timestamptz, y hay
--      una disciplina "Aparatos" de tipo membresía.
--   4) DESPUÉS: el cuerpo (prosrc) es EXACTAMENTE el de abajo; sigue el criterio de
--      Pendientes-UP (uc.created_at >=) y está el nuevo; permisos (proacl EXACTO), security
--      definer, volatilidad y config EXACTAMENTE iguales; sin EXECUTE para public ni anon y
--      con EXECUTE para authenticated.
--   5) SOLO SACA: foto de la lista real (llamando a la función como el primer admin de
--      profiles, solo dentro de esta transacción) antes y después. Si alguien ENTRA, frena. El
--      NOTICE final nombra a los que salen hoy.
--
-- Sin guarda de horario: no escribe fechas. Evitar correrla justo a las 00:00 AR (la foto de
-- antes y la de después tienen que ver el mismo "hoy").
-- =====================================================================================

begin;

set local lock_timeout = '5s';

-- ── Guardas 1 a 3 ─────────────────────────────────────────────────────────────────────
do $guarda$
declare
  c_funcion constant text := 'public.admin_socios_pendientes_de_cargar()';
  c_huella constant text := '8cda04917dba702ca97fcf3b917a4614';
  v_huella text;
  v_tipo text;
begin
  if to_regprocedure(c_funcion) is null then
    raise exception 'PSC: no existe %. No se aplicó nada.', c_funcion;
  end if;

  -- 1) Huella de Pendientes-UP (la que salió en producción) y la del respaldo de esa tanda.
  v_huella := md5(regexp_replace(pg_get_functiondef(to_regprocedure(c_funcion)), '\s+', '', 'g'));
  if v_huella <> c_huella then
    raise exception 'PSC: admin_socios_pendientes_de_cargar no es la versión de Pendientes-UP (huella sin espacios %, esperada %). No se aplicó nada.', v_huella, c_huella;
  end if;
  if to_regclass('respaldo.pendientes_up_funciones') is null then
    raise exception 'PSC: no existe respaldo.pendientes_up_funciones (¿no se aplicó Pendientes-UP?). No se aplicó nada.';
  end if;
  if (select huella_nueva_sin_espacios from respaldo.pendientes_up_funciones) is distinct from c_huella then
    raise exception 'PSC: la huella guardada por Pendientes-UP no es %. No se aplicó nada.', c_huella;
  end if;

  -- 2) No aplicada.
  if to_regclass('respaldo.psc_funciones') is not null then
    raise exception 'PSC: ya existe respaldo.psc_funciones (¿ya aplicada?). No se aplicó nada.';
  end if;

  -- 3) Tipos y catálogo.
  select format_type(a.atttypid, a.atttypmod) into v_tipo
  from pg_attribute a
  where a.attrelid = 'public.socios'::regclass and a.attname = 'plan' and not a.attisdropped;
  if v_tipo is distinct from 'text[]' then
    raise exception 'PSC: socios.plan es % (se esperaba text[]). No se aplicó nada.', coalesce(v_tipo, 'inexistente');
  end if;
  select format_type(a.atttypid, a.atttypmod) into v_tipo
  from pg_attribute a
  where a.attrelid = 'public.user_credits'::regclass and a.attname = 'expires_at' and not a.attisdropped;
  if v_tipo is distinct from 'timestamp with time zone' then
    raise exception 'PSC: user_credits.expires_at es % (se esperaba timestamp with time zone). No se aplicó nada.', coalesce(v_tipo, 'inexistente');
  end if;
  if not exists (select 1 from disciplines where lower(btrim(name)) = 'aparatos' and kind = 'membership') then
    raise exception 'PSC: no hay ninguna disciplina "Aparatos" de tipo membresía (el plan "Aparatos" no se podría cubrir nunca). No se aplicó nada.';
  end if;
end;
$guarda$;

-- ── Foto de la lista ANTES (guarda 5) ────────────────────────────────────────────────
-- Sesión simulada del primer admin, local a esta transacción (como en las pruebas), para
-- poder llamar a la función real. Se limpia al final.
do $foto_antes$
declare
  v_admin uuid;
begin
  select id into v_admin from profiles where role = 'admin' order by created_at limit 1;
  if v_admin is null then
    raise exception 'PSC: no hay ningún perfil admin para sacar la foto de la lista. No se aplicó nada.';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', v_admin::text, true);

  create temp table _psc_lista_antes on commit drop as
  select l.socio_id, l.nombre, l.apellido, l.dni from public.admin_socios_pendientes_de_cargar() l;
end;
$foto_antes$;

-- ── Respaldo ──────────────────────────────────────────────────────────────────────────
create schema if not exists respaldo;
revoke all on schema respaldo from public, anon, authenticated;

create table respaldo.psc_funciones (
  funcion                    text primary key,
  definicion_antes           text not null,
  huella_antes               text not null,
  huella_antes_sin_espacios  text not null,
  definicion_nueva           text not null,
  huella_nueva_sin_espacios  text not null,
  permisos                   text not null,
  security_definer           boolean not null,
  volatilidad                "char" not null,
  config                     text not null,
  guardado_en                timestamptz not null default now()
);
revoke all on respaldo.psc_funciones from public, anon, authenticated;

-- ── El cambio ─────────────────────────────────────────────────────────────────────────
do $aplicar$
declare
  r record;
  v_def text;
  v_nueva text := $nueva$CREATE OR REPLACE FUNCTION public.admin_socios_pendientes_de_cargar()
 RETURNS TABLE(socio_id bigint, nombre text, apellido text, dni text, plan text[], creditos_ficha integer, fecha_vencimiento_ficha date, ultimo_pago date)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_zona constant text := 'America/Argentina/Mendoza';
  v_hoy date := (now() at time zone c_zona)::date;
begin
  if not public.is_admin() then
    raise exception 'Esta acción requiere permisos de administrador.' using errcode = '42501';
  end if;

  -- Cobró sin cuenta (o la cuenta llegó después) y, desde ese cobro, en la app no se le creó
  -- NINGÚN lote. Pendientes-UP: cuenta cualquier lote creado desde las 00:00 AR del día del
  -- último pago, vigente o no, con saldo o en 0 (antes se pedía "nada vigente ahora" y el día
  -- que vencía un plan ya cargado el socio volvía a la lista).
  -- PSC: tampoco figura si lo que dice la ficha ya está cubierto en la app: cada entrada del
  -- plan tiene un lote vigente de esa disciplina que vence (día en Argentina) el día de la
  -- ficha o después. Plan vacío: no se puede comprobar, sigue figurando.
  return query
  select s.id::bigint,
         s.nombre::text,
         s.apellido::text,
         s.dni::text,
         s.plan,
         s.creditos::integer,
         s.fecha_vencimiento::date,
         s.ultimo_pago::date
  from socios s
  where s.activo is not false
    and s.fecha_vencimiento::date >= v_hoy
    and s.ultimo_pago::date >= v_hoy - 35
    and exists (select 1 from profiles p where p.dni = s.dni)
    and not exists (
      select 1
      from profiles p
      join user_credits uc on uc.user_id = p.id
      where p.dni = s.dni
        and uc.created_at >= (s.ultimo_pago::date::timestamp at time zone c_zona)
    )
    and not (
      exists (select 1 from unnest(s.plan) as pl(entrada) where btrim(coalesce(pl.entrada, '')) <> '')
      and not exists (
        select 1
        from unnest(s.plan) as pl(entrada)
        where btrim(coalesce(pl.entrada, '')) <> ''
          and not exists (
            select 1
            from profiles p
            join user_credits uc on uc.user_id = p.id
            join disciplines d on d.id = uc.discipline_id
            where p.dni = s.dni
              and uc.expires_at > now()
              and (uc.expires_at at time zone c_zona)::date >= s.fecha_vencimiento::date
              and (
                lower(btrim(d.name)) = lower(btrim(pl.entrada))
                or (lower(btrim(pl.entrada)) = 'pase libre' and d.kind = 'membership')
              )
          )
      )
    )
  order by s.ultimo_pago::date desc, s.id;
end;
$function$
$nueva$;
begin
  select p.oid, p.oid::regprocedure::text as funcion, p.proacl, p.prosecdef, p.provolatile, p.proconfig into r
  from pg_proc p
  where p.oid = 'public.admin_socios_pendientes_de_cargar()'::regprocedure;

  v_def := pg_get_functiondef(r.oid);

  insert into respaldo.psc_funciones
    (funcion, definicion_antes, huella_antes, huella_antes_sin_espacios, definicion_nueva, huella_nueva_sin_espacios,
     permisos, security_definer, volatilidad, config)
  values
    (r.funcion, v_def, md5(v_def), md5(regexp_replace(v_def, '\s+', '', 'g')), v_nueva, md5(regexp_replace(v_nueva, '\s+', '', 'g')),
     coalesce(r.proacl::text, '(por defecto)'), r.prosecdef, r.provolatile, coalesce(array_to_string(r.proconfig, ','), ''));

  execute v_nueva;

  -- El encabezado lo reformatea Postgres; el cuerpo se guarda tal cual. Se verifica el cuerpo
  -- exacto (guarda 4) y se guarda la huella REAL de lo que quedó, que es la que mira el rollback.
  update respaldo.psc_funciones
  set huella_nueva_sin_espacios = md5(regexp_replace(pg_get_functiondef(r.oid), '\s+', '', 'g'))
  where funcion = r.funcion;
end;
$aplicar$;

-- ── Guardas 4 y 5: verificación DESPUÉS ───────────────────────────────────────────────
do $verifica$
declare
  b record;
  p record;
  v_def text;
  v_acl text;
  v_entran text;
  v_salen text;
  v_n_antes int;
  v_n_despues int;
begin
  select * into b from respaldo.psc_funciones;
  select * into p from pg_proc where oid = b.funcion::regprocedure;
  v_def := pg_get_functiondef(p.oid);

  -- 4) Cuerpo, criterios, permisos y atributos.
  if p.prosrc is distinct from substring(b.definicion_nueva from '\$function\$(.*)\$function\$') then
    raise exception 'PSC: el cuerpo de la función no quedó EXACTAMENTE como el texto de esta migración. No se aplicó nada.';
  end if;
  if md5(regexp_replace(v_def, '\s+', '', 'g')) <> b.huella_nueva_sin_espacios then
    raise exception 'PSC: la huella guardada en el respaldo no es la de la función. No se aplicó nada.';
  end if;
  if md5(regexp_replace(v_def, '\s+', '', 'g')) <> md5(regexp_replace(b.definicion_nueva, '\s+', '', 'g')) then
    raise notice 'PSC: aviso -- el encabezado que imprime Postgres difiere del texto de la migración (el cuerpo es idéntico). Huella real: %.',
      b.huella_nueva_sin_espacios;
  end if;
  if p.prosrc !~ 'uc\.created_at\s*>=' or p.prosrc !~ 'unnest\(s\.plan\)' or p.prosrc !~ '''pase libre''' then
    raise exception 'PSC: el cuerpo no quedó con los dos criterios (Pendientes-UP + PSC). No se aplicó nada.';
  end if;

  v_acl := coalesce(p.proacl::text, '(por defecto)');
  if v_acl <> b.permisos
     or p.prosecdef <> b.security_definer
     or p.provolatile <> b.volatilidad
     or coalesce(array_to_string(p.proconfig, ','), '') <> b.config then
    raise exception 'PSC: cambiaron permisos o atributos: antes %, ahora %. No se aplicó nada.', b.permisos, v_acl;
  end if;
  if v_acl = '(por defecto)' or v_acl ~ '(^|[{,])=' or v_acl ~ '(^|[{,])anon=' or v_acl !~ '(^|[{,])authenticated=X' then
    raise exception 'PSC: permisos inesperados (%): tiene que ser authenticated sí, public y anon no. No se aplicó nada.', v_acl;
  end if;

  -- 5) Solo saca: la lista de después tiene que estar contenida en la de antes.
  create temp table _psc_lista_despues on commit drop as
  select l.socio_id from public.admin_socios_pendientes_de_cargar() l;

  select string_agg(d.socio_id::text, ', ' order by d.socio_id) into v_entran
  from _psc_lista_despues d
  where d.socio_id not in (select a.socio_id from _psc_lista_antes a);
  if v_entran is not null then
    raise exception 'PSC: con el criterio nuevo ENTRA gente a la lista (socio_id %): no puede pasar. No se aplicó nada.', v_entran;
  end if;

  select count(*) into v_n_antes from _psc_lista_antes;
  select count(*) into v_n_despues from _psc_lista_despues;
  select string_agg(format('%s %s (DNI %s, socio %s)', a.nombre, a.apellido, a.dni, a.socio_id), '; ' order by a.socio_id)
    into v_salen
  from _psc_lista_antes a
  where a.socio_id not in (select d.socio_id from _psc_lista_despues d);

  -- Se limpia la sesión simulada.
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);

  raise notice 'PSC aplicada. Huella exacta: antes % / después %. Sin espacios: antes % / después %. Permisos: %',
    b.huella_antes, md5(v_def), b.huella_antes_sin_espacios, b.huella_nueva_sin_espacios, v_acl;
  raise notice 'PSC: "Pagos sin cargar en la app" tenía % y ahora tiene %. Salen: %.',
    v_n_antes, v_n_despues, coalesce(v_salen, 'nadie');
end;
$verifica$;

commit;

-- Después de correrla (solo lectura):
--   select md5(regexp_replace(pg_get_functiondef('public.admin_socios_pendientes_de_cargar()'::regprocedure), '\s+', '', 'g')),
--          (select huella_nueva_sin_espacios from respaldo.psc_funciones);   -- iguales
--   + la consulta (C) de investigacion_pagos_sin_cargar_leo_enrique.sql: Leo ya no figura
--     (su diagnóstico sigue diciendo "creado antes del pago", porque esa consulta repite el
--     criterio de Pendientes-UP; lo que manda es la lista real de arriba).
