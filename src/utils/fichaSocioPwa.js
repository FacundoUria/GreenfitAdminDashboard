import { supabase } from '../lib/supabaseClient'
import { ahoraEnArgentina } from './ahoraArgentina'
import { filaSeDictaElDia } from './claseUnaSolaVez'

// Puente de lectura entre el panel admin (tabla legacy `socios`) y el schema
// real que usa la PWA de socios (profiles/bookings/xp_events/routines,
// mismo proyecto de Supabase) -- ver creditosPwa.js para el puente de
// ESCRITURA equivalente (créditos/vencimiento/baja). Todo acá se resuelve
// por DNI (profiles.dni = socios.dni), igual que el resto del panel.
//
// Requiere backend/../supabase_migration_ficha360.sql corrida (amplía
// xp_events a admin + crea pagos_socio) -- hasta entonces, todo lo de acá
// cae con gracia a "vacío" en vez de romper la ficha del socio.

export const XP_POR_NIVEL = 500

export function calcularNivel(totalXp) {
  return Math.floor(Math.max(0, totalXp ?? 0) / XP_POR_NIVEL) + 1
}

// 42P01 = undefined_table (Postgres). PGRST205/PGRST202 = PostgREST no
// encuentra la tabla/función -- mismo criterio "todavía no existe" que ya
// usa la PWA (comunidadApi.ts / xpApi.ts).
function esErrorDeRelacionFaltante(error) {
  if (!error) return false
  if (error.code === '42P01' || error.code === 'PGRST205' || error.code === 'PGRST202') return true
  const mensaje = (error.message ?? '').toLowerCase()
  return mensaje.includes('does not exist') || mensaje.includes('schema cache') || mensaje.includes('could not find')
}

// BUG REAL -- URGENTE (caso Fernanda Isgro, DNI 38756811, confirmado con
// 1220+ filas reales de user_credits): PostgREST/Supabase corta CUALQUIER
// respuesta en el límite de filas configurado a nivel de proyecto (Project
// Settings > API > "Max Rows", 1000 por default) -- en SILENCIO, sin
// ningún error. Un `.select()` sin `.range()` explícito queda a merced de
// ese corte. fetchCreditosPorDisciplina()/fetchAparatosVigentePorDni()
// piden TODOS los socios de la tabla en una sola pasada -- con más de 1000
// filas reales, los socios cuya fila cae después del corte quedaban
// "Inactivo"/vacíos en el panel, aunque tuvieran todo real y vigente.
// "Editar Socio" > Créditos nunca mostró el bug porque llama a la MISMA
// función con el array de un solo dni del socio que se está editando -- un
// resultado tan chico nunca puede chocar contra el límite.
//
// Trae TODAS las filas de una consulta, sin importar cuántas sean, pidiendo
// lotes de a `tamanoLote` con `.range()` hasta que una respuesta traiga
// MENOS filas que el lote (señal de que no queda nada más). Un query
// builder de supabase-js no se puede reusar/re-awaitear -- por eso
// `construirQuery` es una FUNCIÓN que arma una consulta nueva en cada
// vuelta (mismo `.select()/.eq()/.in()` de siempre, sin `.range()` propio),
// no un objeto de consulta ya armado.
//
// `signal` (opcional, un AbortSignal): si se aborta, los pedidos en curso se
// cancelan -- lo usa Socios para cortar una carga que se pasó del límite de
// tiempo (ver conLimiteDeTiempo en sociosConDatosPwa.js).
export async function fetchTodasLasFilas(construirQuery, { tamanoLote = 1000, signal } = {}) {
  const filas = []
  let desde = 0
  while (true) {
    let consulta = construirQuery()
    if (signal) consulta = consulta.abortSignal(signal)
    const { data, error } = await consulta.range(desde, desde + tamanoLote - 1)
    if (error) return { data: null, error }
    filas.push(...(data ?? []))
    if (!data || data.length < tamanoLote) break
    desde += tamanoLote
  }
  return { data: filas, error: null }
}

// Cuántos ids/DNIs van por pedido en un `.in(...)`. Un `.in()` viaja en la
// URL del pedido: con TODOS los socios juntos (cientos de DNIs, o de uuids de
// 36 caracteres) la URL puede superar el largo máximo que acepta el servidor
// -- el pedido falla y, como estas funciones devolvían un Map vacío con solo
// un console.error, TODOS los socios pasaban a verse "Inactivo" en silencio.
// 100 uuids son ~4 KB de URL: lejos de cualquier límite.
export const TAMANO_LOTE_IDS = 100

// Igual que fetchTodasLasFilas, pero para consultas con `.in(columna, ids)`:
// parte `ids` en lotes de TAMANO_LOTE_IDS y pide cada lote por separado
// (cada uno paginado), así el resultado no depende del largo de la URL.
// `construirQuery(lote)` arma una consulta nueva para ese lote y TIENE que
// incluir un `.order()` fijo (la paginación con .range() sin orden no es
// determinística: una fila puede repetirse o saltearse entre páginas).
export async function fetchPorLotesDeIds(ids, construirQuery, { tamanoLote = TAMANO_LOTE_IDS, signal } = {}) {
  const lotes = []
  for (let i = 0; i < ids.length; i += tamanoLote) lotes.push(ids.slice(i, i + tamanoLote))

  const respuestas = await Promise.all(lotes.map((lote) => fetchTodasLasFilas(() => construirQuery(lote), { signal })))
  const conError = respuestas.find((r) => r.error)
  if (conError) return { data: null, error: conError.error }
  return { data: respuestas.flatMap((r) => r.data ?? []), error: null }
}

// Todos los socios de la tabla `socios`, paginados (sin esto, con más de 1000
// socios la respuesta se cortaba en silencio y todos los números de la
// pantalla quedaban cortos) y con orden fijo por id.
export async function fetchTodosLosSocios({ signal } = {}) {
  return fetchTodasLasFilas(() => supabase.from('socios').select('*').order('id', { ascending: true }), { signal })
}

// Qué hacer cuando una de las consultas de abajo falla: por defecto se
// devuelve el Map vacío de siempre (Home/Socios siguen funcionando, con el
// error en consola); con `{ lanzarSiFalla: true }` se lanza el error para que
// la pantalla lo MUESTRE en vez de dibujar números falsos (Reportes).
function fallar(opciones, mensaje, error, valorPorDefecto) {
  console.error(mensaje, error.message)
  if (opciones?.lanzarSiFalla) throw new Error(`${mensaje} ${error.message}`)
  return valorPorDefecto
}

export async function resolverUserIdPorDni(dni) {
  if (!dni) return null
  const { data } = await supabase.from('profiles').select('id').eq('dni', dni).maybeSingle()
  return data?.id ?? null
}

// T5 (R5) -- igual que resolverUserIdPorDni, pero un error de red/RLS (o dos
// perfiles con el mismo DNI) NO se confunde con "no tiene cuenta": lanza. Lo
// usa el cobro, donde "no tiene cuenta" cambia lo que se le dice a Seba.
export async function buscarCuentaPwaPorDni(dni) {
  if (!dni) return null
  const { data, error } = await supabase.from('profiles').select('id').eq('dni', dni).maybeSingle()
  if (error) throw new Error(error.message || 'error desconocido al buscar la cuenta')
  return data?.id ?? null
}

// El alta de socio dispara el trigger `on_socio_dni_upsert`, que crea la
// cuenta de la app de forma ASÍNCRONA (pg_net) -- apenas guardada la ficha,
// lo más probable es que la cuenta todavía no exista. Se reintenta unos
// segundos antes de concluir que no tiene cuenta. (Antes vivía solo en
// NuevoSocioModal.jsx; T5 también la usa al cobrar, D-T5d.)
// `buscar` permite elegir la búsqueda estricta (buscarCuentaPwaPorDni, lanza
// si falla) o la de siempre (resolverUserIdPorDni).
export async function esperarCuentaPwa(dni, { intentos = 6, esperaMs = 800, buscar = resolverUserIdPorDni } = {}) {
  for (let i = 0; i < intentos; i += 1) {
    const userId = await buscar(dni)
    if (userId) return userId
    if (i < intentos - 1) await new Promise((resolve) => setTimeout(resolve, esperaMs))
  }
  return null
}

// T5 -- lista "Pendientes de cargar": socios con cuenta en la app, ficha con
// fecha vigente y cobro reciente (últimos 35 días) y NINGÚN lote creado en
// user_credits desde el día de su último pago (ver
// admin_socios_pendientes_de_cargar() en
// supabase_migration_pendientes_desde_ultimo_pago.sql). R5: si falla, LANZA -- el
// llamador lo muestra en rojo; nunca se devuelve una lista vacía en silencio.
export async function fetchPendientesDeCargar() {
  const { data, error } = await supabase.rpc('admin_socios_pendientes_de_cargar')
  if (error) throw new Error(error.message || 'error desconocido')
  return (data ?? []).map((fila) => ({
    socioId: fila.socio_id,
    nombre: fila.nombre ?? '',
    apellido: fila.apellido ?? '',
    dni: fila.dni ?? null,
    plan: fila.plan ?? [],
    creditosFicha: fila.creditos_ficha ?? 0,
    fechaVencimientoFicha: fila.fecha_vencimiento_ficha ?? null,
    ultimoPago: fila.ultimo_pago ?? null,
  }))
}

// ============================================================
// Tabla principal: avatar + nivel de TODOS los socios listados, en 2
// queries batch (no 1 por fila) -- clave para que la tabla siga andando
// bien con cientos de socios.
// ============================================================

// Tanda A -- perfiles y XP en lotes de TAMANO_LOTE_IDS y paginados (antes:
// un solo `.in()` con TODOS los DNIs y TODOS los ids, sin `.range()`; con
// 1016 socios y 1596 xp_events en producción, la respuesta de XP se cortaba
// en 1000 en silencio y los niveles salían más bajos de lo real).
// `{ lanzarSiFalla: true }` (Socios.jsx): un error se LANZA en vez de
// devolver un Map vacío o niveles calculados con XP incompleto.
export async function fetchAvataresYNiveles(dnis, opciones) {
  const dnisValidos = Array.from(new Set((dnis ?? []).filter(Boolean)))
  if (dnisValidos.length === 0) return new Map()

  const { data: perfiles, error: perfilesError } = await fetchPorLotesDeIds(dnisValidos, (lote) =>
    supabase.from('profiles').select('id, dni, avatar_url').in('dni', lote).order('id', { ascending: true }),
    { signal: opciones?.signal },
  )
  if (perfilesError) {
    return fallar(opciones, 'No se pudieron traer los perfiles PWA para la tabla de socios:', perfilesError, new Map())
  }

  const userIds = (perfiles ?? []).map((p) => p.id)
  const xpPorUsuario = new Map()
  // Sin XP confiable, el nivel queda en null (badge oculto) -- nunca un
  // "nivel 1" inventado a partir de un XP que no se pudo leer.
  let xpConfiable = true
  if (userIds.length > 0) {
    const { data: eventos, error: xpError } = await fetchPorLotesDeIds(userIds, (lote) =>
      supabase.from('xp_events').select('id, user_id, xp_amount').in('user_id', lote).order('id', { ascending: true }),
      { signal: opciones?.signal },
    )
    if (xpError && !esErrorDeRelacionFaltante(xpError)) {
      fallar(opciones, 'No se pudo traer XP para la tabla de socios:', xpError, null)
      xpConfiable = false
    } else {
      for (const evento of eventos ?? []) {
        xpPorUsuario.set(evento.user_id, (xpPorUsuario.get(evento.user_id) ?? 0) + (evento.xp_amount ?? 0))
      }
    }
  }

  const resultado = new Map()
  for (const perfil of perfiles ?? []) {
    const totalXp = xpConfiable ? (xpPorUsuario.get(perfil.id) ?? 0) : null
    resultado.set(perfil.dni, {
      userId: perfil.id,
      avatarUrl: perfil.avatar_url ?? null,
      nivel: xpConfiable ? calcularNivel(totalXp) : null,
      totalXp,
    })
  }
  return resultado
}

// Créditos REALES de la app de socios, por disciplina, para TODA la lista
// visible en batch (mismo criterio que fetchAvataresYNiveles). Existe
// porque `socios.creditos` es un solo pozo GLOBAL (suma de TODAS las
// disciplinas de créditos que tenga el socio -- ver el comentario de
// planesDeCreditos() en utils/planes.js) mientras que `user_credits` de la
// PWA es una fila POR disciplina: un socio con CrossFit + Boxeo puede tener
// 6 créditos reales en uno y 0 en el otro, y `socios.creditos` por sí solo
// (un solo número) no alcanza para saber cuál es cuál. Esto lee directo de
// `user_credits` -- la fuente de verdad real que usa la PWA -- para que el
// ajuste rápido de créditos en la tabla de Socios (CreditosCell) muestre y
// edite el número correcto por disciplina, no un total ambiguo.
//
// Créditos por LOTES (ver supabase_migration_lotes_creditos_fase1/2.sql):
// una disciplina de créditos puede tener 2+ filas ACTIVAS al mismo tiempo
// (compras distintas, vencimientos distintos). Bug real reportado (caso
// Elena Castillo, DNI 34237434): esto se quedaba con "la fila más
// reciente" nada más -- el Admin mostraba 1 crédito mientras la PWA (ya
// corregida, ver fetchUserBalances() en creditsApi.ts) sumaba los 2 lotes
// y mostraba 9. Mismo criterio EXACTO acá: se suman TODOS los lotes
// activos (remaining_credits>0, expires_at>ahora) por disciplina -- el
// número que ve Seba tiene que ser SIEMPRE igual al que ve el socio.
export async function fetchCreditosPorDisciplina(dnis, opciones) {
  const dnisValidos = Array.from(new Set((dnis ?? []).filter(Boolean)))
  if (dnisValidos.length === 0) return new Map()

  const { data: perfiles, error: perfilesError } = await fetchPorLotesDeIds(dnisValidos, (lote) =>
    supabase.from('profiles').select('id, dni').in('dni', lote).order('id', { ascending: true }),
    { signal: opciones?.signal },
  )
  if (perfilesError) {
    return fallar(opciones, 'No se pudieron resolver las cuentas PWA para los créditos por disciplina:', perfilesError, new Map())
  }
  const dniPorUserId = new Map((perfiles ?? []).map((p) => [p.id, p.dni]))
  const userIds = Array.from(dniPorUserId.keys())
  if (userIds.length === 0) return new Map()

  const { data: filas, error: creditosError } = await fetchPorLotesDeIds(userIds, (lote) =>
    supabase
      .from('user_credits')
      .select('id, user_id, remaining_credits, expires_at, discipline:disciplines(id, name, kind)')
      .in('user_id', lote)
      .order('id', { ascending: true }),
    { signal: opciones?.signal },
  )
  if (creditosError) {
    if (esErrorDeRelacionFaltante(creditosError)) return new Map()
    return fallar(opciones, 'No se pudieron traer los créditos reales de la PWA:', creditosError, new Map())
  }

  // Agrupar TODAS las filas por (user_id, discipline_id) -- ya no solo la
  // más reciente.
  const filasPorClave = new Map()
  for (const fila of filas ?? []) {
    const disciplina = Array.isArray(fila.discipline) ? fila.discipline[0] : fila.discipline
    if (!disciplina || disciplina.kind !== 'credits') continue

    const clave = `${fila.user_id}:${disciplina.id}`
    const entrada = filasPorClave.get(clave) ?? { userId: fila.user_id, disciplina, filas: [] }
    entrada.filas.push(fila)
    filasPorClave.set(clave, entrada)
  }

  const ahora = Date.now()
  const resultado = new Map()
  for (const { userId, disciplina, filas: filasDisciplina } of filasPorClave.values()) {
    const dni = dniPorUserId.get(userId)
    if (!dni) continue

    // Lotes ACTIVOS (con saldo Y sin vencer), en orden FIFO (el que vence
    // antes, primero) -- mismo criterio que fetchUserBalances() (PWA).
    const lotesActivos = filasDisciplina
      .filter((f) => (f.remaining_credits ?? 0) > 0 && !!f.expires_at && new Date(f.expires_at).getTime() > ahora)
      .sort((a, b) => new Date(a.expires_at) - new Date(b.expires_at))

    const lotes = lotesActivos.map((f) => ({ id: f.id, remainingCredits: f.remaining_credits ?? 0, expiresAt: f.expires_at }))

    // FIX -- sin ningún lote activo, esta disciplina no se agrega, punto
    // (mismo criterio que fetchUserBalances() de la PWA). Antes esto
    // empujaba igual una entrada con remainingCredits=0 para CUALQUIER
    // disciplina que alguna vez tuviera una fila en user_credits -- no
    // rompía nada en SociosTabla.jsx (que ya hacía `?? 0` sobre una
    // búsqueda que podía no encontrar nada), pero sí en
    // CreditosEditablesSocio.jsx al dejar de depender de socios.plan para
    // decidir qué filas mostrar (ver ese componente): sin este guard,
    // volvía a aparecer una disciplina sin nada real (caso Boxeo de
    // Facundo Uria, DNI 44537978).
    if (lotes.length === 0) continue

    const remainingCredits = lotes.reduce((suma, lote) => suma + lote.remainingCredits, 0)

    const lista = resultado.get(dni) ?? []
    lista.push({ disciplineId: disciplina.id, disciplineName: disciplina.name, remainingCredits, lotes })
    resultado.set(dni, lista)
  }
  return resultado
}

// BUG REAL (caso Arianna Isgro, DNI 51705419): "¿Aparatos está activo?" se
// venía decidiendo mirando SOLO socios.fecha_vencimiento (un mirror que
// varias fuentes viejas -- import de CrossFy, el campo "Fecha de
// vencimiento" ya eliminado de Editar Socio -- pueden haber dejado con una
// fecha futura SIN que exista ninguna fila real detrás en user_credits).
// Esta función es la fuente real: en batch (mismo criterio que
// fetchCreditosPorDisciplina/fetchAvataresYNiveles), confirma que EXISTA
// una fila de disciplina kind='membership' con expires_at > ahora para
// cada socio -- no se lee fecha_vencimiento acá para nada.
//
// Devuelve un Map TRI-ESTADO, dni -> true | false | (ausente):
//   - true: tiene cuenta PWA Y una fila real de Aparatos vigente.
//   - false: tiene cuenta PWA CONFIRMADA, pero SIN ninguna fila vigente --
//     esto es justo lo que hace falta para el caso Agustina Aguero (DNI
//     43418750): una fecha_vencimiento futura fantasma NO puede ganarle a
//     este `false`, tiene que poder decirse explícitamente "no, esta cuenta
//     no tiene nada real" en vez de "no sé".
//   - ausente (dni ni siquiera aparece en el Map): el dni NO resolvió
//     ninguna cuenta PWA -- socio que nunca se registró en la app (ej.
//     cobrado 100% por mostrador, ver Registrar Pago). Para ESTOS,
//     socios.fecha_vencimiento es la ÚNICA fuente de verdad posible (no
//     hay ninguna fila de user_credits que pueda existir sin una cuenta
//     PWA detrás) -- los consumidores de este Map tienen que seguir
//     confiando en la fecha tal cual para este caso puntual, igual que
//     siempre. Por eso NO alcanza con un booleano simple (`.get(dni) ===
//     true`) -- hay que distinguir los tres casos, no solo dos.
//
// Consulta SEPARADA de fetchCreditosPorDisciplina a propósito -- esa
// función filtra kind='credits' por diseño (ver su comentario), mezclar
// las dos responsabilidades en una sola función/shape de retorno hubiera
// obligado a tocar todos sus call-sites por un fix que en los hechos solo
// necesita esta.
export async function fetchAparatosVigentePorDni(dnis, opciones) {
  const { vigentePorDni } = await fetchMembresiasVigentesPorDni(dnis, opciones)
  return vigentePorDni
}

// Misma consulta y mismo criterio que fetchAparatosVigentePorDni (que ahora
// es un atajo a esta), pero además devuelve QUÉ disciplina de membresía tiene
// vigente cada socio, con el nombre real del catálogo -- para el desglose por
// disciplina de Reportes. Devuelve:
//   - vigentePorDni: el Map TRI-ESTADO de siempre (true | false | ausente).
//   - disciplinasPorDni: Map dni -> [{ disciplineId, disciplineName, expiresAt }]
//     con las membresías vigentes (sin repetir disciplina).
export async function fetchMembresiasVigentesPorDni(dnis, opciones) {
  const vacio = () => ({ vigentePorDni: new Map(), disciplinasPorDni: new Map() })
  const dnisValidos = Array.from(new Set((dnis ?? []).filter(Boolean)))
  if (dnisValidos.length === 0) return vacio()

  const { data: perfiles, error: perfilesError } = await fetchPorLotesDeIds(dnisValidos, (lote) =>
    supabase.from('profiles').select('id, dni').in('dni', lote).order('id', { ascending: true }),
    { signal: opciones?.signal },
  )
  if (perfilesError) {
    return fallar(opciones, 'No se pudieron resolver las cuentas PWA para confirmar Aparatos vigente:', perfilesError, vacio())
  }
  const dniPorUserId = new Map((perfiles ?? []).map((p) => [p.id, p.dni]))
  const userIds = Array.from(dniPorUserId.keys())

  // Todos los que SÍ tienen cuenta PWA arrancan en `false` (sin Aparatos
  // vigente CONFIRMADO) -- se sube a `true` más abajo si aparece una fila
  // real. Los sin cuenta (dni ausente de `perfiles`) ni siquiera entran
  // acá -- quedan fuera del Map por completo.
  const resultado = new Map()
  const disciplinasPorDni = new Map()
  for (const dni of dniPorUserId.values()) resultado.set(dni, false)
  if (userIds.length === 0) return { vigentePorDni: resultado, disciplinasPorDni }

  const { data: filas, error: aparatosError } = await fetchPorLotesDeIds(userIds, (lote) =>
    supabase
      .from('user_credits')
      .select('id, user_id, expires_at, discipline:disciplines(id, name, kind)')
      .in('user_id', lote)
      .order('id', { ascending: true }),
    { signal: opciones?.signal },
  )
  if (aparatosError) {
    if (esErrorDeRelacionFaltante(aparatosError)) return { vigentePorDni: resultado, disciplinasPorDni }
    return fallar(opciones, 'No se pudo confirmar Aparatos vigente real de la PWA:', aparatosError, {
      vigentePorDni: resultado,
      disciplinasPorDni,
    })
  }

  const ahora = Date.now()
  for (const fila of filas ?? []) {
    const disciplina = Array.isArray(fila.discipline) ? fila.discipline[0] : fila.discipline
    if (!disciplina || disciplina.kind !== 'membership') continue
    if (!fila.expires_at || new Date(fila.expires_at).getTime() <= ahora) continue

    const dni = dniPorUserId.get(fila.user_id)
    if (!dni) continue
    resultado.set(dni, true)

    // `expiresAt`: la fecha real de vencimiento (la más lejana si hubiera
    // más de una fila vigente de la misma disciplina) -- ver fechaPlan.js.
    const lista = disciplinasPorDni.get(dni) ?? []
    const existente = lista.find((d) => d.disciplineId === disciplina.id)
    if (!existente) {
      lista.push({ disciplineId: disciplina.id, disciplineName: disciplina.name, expiresAt: fila.expires_at })
    } else if (new Date(fila.expires_at) > new Date(existente.expiresAt)) {
      existente.expiresAt = fila.expires_at
    }
    disciplinasPorDni.set(dni, lista)
  }
  return { vigentePorDni: resultado, disciplinasPorDni }
}

// ============================================================
// Ficha 360° -- Historial único de Asistencias y Entrenamientos
// ============================================================

// Bug real reportado: la pestaña "Asistencias" de la Ficha 360° dependía
// EXCLUSIVAMENTE de `attended = true` -- una columna que solo se pone en
// true a mano desde "Check-in Rápido" en el gimnasio. Un socio que reservó
// y fue a la clase pero nadie le hizo ese check-in puntual (lo más común)
// no aparecía NUNCA acá, aunque hubiera ido -- mostraba "Todavía no hay
// asistencias registradas" de forma permanente por más actividad real que
// tuviera. Regla de negocio correcta: toda reserva ACTIVA (cancelar borra
// la fila de `bookings` -- ver cancel_booking() -- así que cualquier fila
// que sigue existiendo NUNCA fue cancelada) cuya fecha ya pasó cuenta como
// "Asistió", haya o no check-in explícito de por medio. Por eso se saca el
// `.eq('attended', true)` y se filtra por fecha en su lugar -- el check-in
// explícito (attended=true) queda como un detalle informativo más, no
// como el ÚNICO camino para aparecer acá.
export async function fetchHistorialAsistencias(userId) {
  const [{ data: reservas, error: reservasError }, { data: checkins, error: checkinsError }] = await Promise.all([
    supabase
      .from('bookings')
      .select('id, booking_date, attended, classes(title, instructor)')
      .eq('user_id', userId)
      .lte('booking_date', ahoraEnArgentina().fecha)
      .order('booking_date', { ascending: false }),
    supabase
      .from('xp_events')
      .select('id, event_date')
      .eq('user_id', userId)
      .eq('event_type', 'asistencia')
      .is('reference_id', null) // sin reference_id = autoreportado ("¡Hoy entrené!"), no una clase reservada
      .order('event_date', { ascending: false }),
  ])
  if (reservasError && !esErrorDeRelacionFaltante(reservasError)) throw new Error(reservasError.message)
  if (checkinsError && !esErrorDeRelacionFaltante(checkinsError)) throw new Error(checkinsError.message)

  const itemsReservas = (reservas ?? []).map((booking) => {
    const clase = Array.isArray(booking.classes) ? booking.classes[0] : booking.classes
    return {
      id: `booking-${booking.id}`,
      fecha: booking.booking_date,
      tipo: `Clase: ${clase?.title ?? 'Sin nombre'}`,
      detalle: clase?.instructor ? `Prof. ${clase.instructor}` : '—',
      // Ya pasó y la reserva sigue activa (no cancelada) = Asistió, sin
      // importar si hubo check-in puntual -- ver el comentario de arriba.
      estado: 'Asistió',
    }
  })

  const itemsCheckins = (checkins ?? []).map((checkin) => ({
    id: `checkin-${checkin.id}`,
    fecha: checkin.event_date,
    tipo: 'Entrenamiento Libre: ¡Hoy entrené!',
    detalle: 'Autoreportado desde la app',
    estado: 'Registrado',
  }))

  return [...itemsReservas, ...itemsCheckins].sort((a, b) => (a.fecha < b.fecha ? 1 : -1))
}

// Ficha 360° -- Rutinas: la pestaña usa RutinasDelSocio (components/rutinas), el mismo
// componente que Rutinas > Asignación (rutina actual + historial de rutinas).

// ============================================================
// Ficha 360° -- Métricas Globales de Gamificación
// ============================================================

function formatFechaISO(date) {
  const anio = date.getFullYear()
  const mes = String(date.getMonth() + 1).padStart(2, '0')
  const dia = String(date.getDate()).padStart(2, '0')
  return `${anio}-${mes}-${dia}`
}

// Mismo criterio que calcularRachaDias de xpApi.ts en la PWA (días
// consecutivos contando hacia atrás desde hoy, se corta apenas hay un
// hueco) -- duplicado a propósito acá, son dos proyectos separados sin un
// paquete compartido entre PWA y panel admin.
export function calcularRacha(fechasAsistencia, hoy = new Date()) {
  const fechasSet = new Set(fechasAsistencia)
  const cursor = new Date(hoy)
  cursor.setHours(0, 0, 0, 0)
  if (!fechasSet.has(formatFechaISO(cursor))) cursor.setDate(cursor.getDate() - 1)
  let racha = 0
  while (fechasSet.has(formatFechaISO(cursor))) {
    racha += 1
    cursor.setDate(cursor.getDate() - 1)
  }
  return racha
}

export async function fetchMetricasGamificacion(userId) {
  const [{ data: eventos, error: eventosError }, { data: perfil, error: perfilError }] = await Promise.all([
    supabase.from('xp_events').select('event_type, event_date, xp_amount').eq('user_id', userId),
    supabase.from('profiles').select('created_at').eq('id', userId).maybeSingle(),
  ])
  if (eventosError && !esErrorDeRelacionFaltante(eventosError)) throw new Error(eventosError.message)
  if (perfilError) throw new Error(perfilError.message)

  const filas = eventos ?? []
  const totalXp = filas.reduce((acumulado, evento) => acumulado + (evento.xp_amount ?? 0), 0)
  const fechasAsistencia = Array.from(
    new Set(filas.filter((evento) => evento.event_type === 'asistencia').map((evento) => evento.event_date)),
  )

  return {
    nivel: calcularNivel(totalXp),
    totalXp,
    racha: calcularRacha(fechasAsistencia),
    totalAsistencias: fechasAsistencia.length,
    miembroDesde: perfil?.created_at ?? null,
  }
}

// ============================================================
// Ficha 360° -- Historial de Pagos y Suscripciones
// ============================================================

export async function fetchHistorialPagos(userId) {
  const { data, error } = await supabase.from('pagos_socio').select('*').eq('user_id', userId).order('fecha', { ascending: false })
  if (error) {
    if (esErrorDeRelacionFaltante(error)) return []
    throw new Error(error.message)
  }
  return (data ?? []).map((pago) => ({
    id: pago.id,
    fecha: pago.fecha,
    paquete: pago.paquete,
    monto: pago.monto,
    metodoPago: pago.metodo_pago,
    periodoDesde: pago.periodo_desde,
    periodoHasta: pago.periodo_hasta,
    estado: pago.estado,
    origen: pago.origen,
  }))
}

// Registra un cobro/renovación manual hecho por Seba desde "Registrar
// Pago". Silencioso si pagos_socio todavía no existe (migración sin
// correr) -- no debe cortar el resto del flujo de cobro (créditos/
// vencimiento en socios y en la PWA), que sigue funcionando igual que antes.
export async function registrarPago({ userId, paquete, monto, metodoPago, periodoDesde, periodoHasta, estado, creadoPor }) {
  const { error } = await supabase.from('pagos_socio').insert({
    user_id: userId,
    paquete,
    // `?? null` (no `||`) -- un cobro de $0 es un monto válido (ej. un pack
    // promocional gratis), `monto || null` lo hubiera convertido en null.
    monto: Number.isFinite(monto) ? monto : null,
    metodo_pago: metodoPago || null,
    periodo_desde: periodoDesde || null,
    periodo_hasta: periodoHasta || null,
    estado: estado ?? 'pagado',
    origen: 'manual',
    created_by: creadoPor || null,
  })
  if (error && !esErrorDeRelacionFaltante(error)) {
    console.error('ERROR pagos_socio INSERT SUPABASE:', {
      message: error.message,
      details: error.details,
      hint: error.hint,
      code: error.code,
    })
    // Se relanza el PostgrestError original (ya es instanceof Error) en vez
    // de envolverlo en `new Error(error.message)` -- así quien atrapa esto
    // río arriba (Socios.jsx) también puede leer `.details`/`.hint`/`.code`,
    // no solo el mensaje, para diagnosticar la causa exacta.
    throw error
  }
}

// ============================================================
// Check-in Rápido de Musculación (botón "Check-in Rápido ⚡" del Navbar)
// ============================================================

export async function buscarSociosParaCheckin(query) {
  const termino = query.trim()
  if (!termino) return []
  const { data, error } = await supabase
    .from('profiles')
    .select('id, full_name, dni, avatar_url')
    .eq('role', 'socio')
    .or(`full_name.ilike.%${termino}%,dni.ilike.%${termino}%`)
    .limit(10)
  if (error) throw new Error(error.message)
  return (data ?? []).map((p) => ({ userId: p.id, nombre: p.full_name, dni: p.dni, avatarUrl: p.avatar_url ?? null }))
}

export const CHECKIN_OTORGADO = 'otorgado'
export const CHECKIN_YA_REGISTRADO = 'ya_registrado_hoy'

// +100 XP de entreno libre (Aparatos), 1 vez por día por socio -- lo hace
// cumplir el índice único de xp_events del lado del servidor
// (idx_xp_events_asistencia_por_dia_disciplina): un segundo intento el
// mismo día tira 23505, que acá se trata como "ya registrado hoy", no
// como un error real.
export async function otorgarCheckinAparatos(userId) {
  const { error } = await supabase.rpc('admin_otorgar_checkin_aparatos', { p_user_id: userId })
  if (error) {
    if (error.code === '23505') return CHECKIN_YA_REGISTRADO
    throw new Error(error.message)
  }
  return CHECKIN_OTORGADO
}

// Le resta `minutos` a una hora "HH:MM:SS" -- para la ventana de "clase por
// arrancar" de abajo. Si cruza medianoche hacia atrás, ajusta el día
// (wrap-around simple, alcanza para franjas de gimnasio normales).
function restarMinutos(horaStr, minutos) {
  const [h, m, s] = (horaStr ?? '00:00:00').split(':').map(Number)
  const totalMin = (((h * 60 + m - minutos) % 1440) + 1440) % 1440
  const hh = String(Math.floor(totalMin / 60)).padStart(2, '0')
  const mm = String(totalMin % 60).padStart(2, '0')
  return `${hh}:${mm}:${String(s ?? 0).padStart(2, '0')}`
}

// "Sugerencias inteligentes" del Check-in Rápido: sin escribir nada en el
// buscador, esto trae a quién ya hay que darle presente AHORA MISMO --
// inscriptos (bookings de hoy) de cualquier clase que esté en curso o
// arranque dentro de los próximos 30 minutos. Si hay 2 turnos superpuestos
// (ej. CrossFit y Boxeo a la misma hora), aparecen las dos, cada fila con
// su propia disciplina/turno.
const VENTANA_PREVIA_MIN = 30

export async function buscarSociosClaseActiva() {
  // Fecha, día y hora del MISMO instante, en hora de Argentina -- antes la
  // fecha salía en UTC (toISOString) y de 21:00 a 23:59 buscaba las
  // reservas de mañana.
  const { fecha: hoyStr, hora: horaActual } = ahoraEnArgentina()

  const { data: clases, error: clasesError } = await supabase
    .from('classes')
    .select('id, title, start_time, end_time, days_of_week, fecha_unica, discipline_id, discipline:disciplines(name)')
  if (clasesError) {
    if (esErrorDeRelacionFaltante(clasesError)) return []
    throw new Error(clasesError.message)
  }

  const clasesActivas = (clases ?? []).filter((c) => {
    // Día de semana de hoy y, si es de una sola vez, que sea HOY su fecha.
    if (!filaSeDictaElDia(c, hoyStr)) return false
    if (!c.start_time || !c.end_time) return false
    const inicioConVentana = restarMinutos(c.start_time, VENTANA_PREVIA_MIN)
    return horaActual >= inicioConVentana && horaActual <= c.end_time
  })
  if (clasesActivas.length === 0) return []

  const { data: inscriptos, error: bookingsError } = await supabase
    .from('bookings')
    .select('id, user_id, class_id, attended, profiles(full_name, dni)')
    .in(
      'class_id',
      clasesActivas.map((c) => c.id),
    )
    .eq('booking_date', hoyStr)
  if (bookingsError) throw new Error(bookingsError.message)

  const claseById = new Map(clasesActivas.map((c) => [c.id, c]))
  const candidatos = (inscriptos ?? []).map((b) => {
    const clase = claseById.get(b.class_id)
    const disciplina = Array.isArray(clase?.discipline) ? clase.discipline[0] : clase?.discipline
    return {
      bookingId: b.id,
      userId: b.user_id,
      disciplineId: clase?.discipline_id ?? null,
      nombre: b.profiles?.full_name ?? '(sin nombre)',
      dni: b.profiles?.dni ?? null,
      turno: clase
        ? `${disciplina?.name ?? clase.title} · ${(clase.start_time ?? '').slice(0, 5)} a ${(clase.end_time ?? '').slice(0, 5)}`
        : '',
      yaRegistrado: !!b.attended,
    }
  })

  // Prevenir mejor que bloquear: si el socio ya no está habilitado para
  // esta disciplina (vencido/créditos agotados desde que reservó), ni
  // siquiera se lo ofrece como sugerencia de "Dar Presente" -- así Seba no
  // llega a tocar el botón y chocar recién ahí con el bloqueo real de
  // award_xp_asistencia() (ver supabase_migration_fix_checkin_rapido_
  // sin_vencimiento.sql). Los que YA tienen `attended=true` se dejan
  // igual -- ya se registraron, no hay nada que prevenir ahí.
  //
  // Fail-open a propósito en ESTE chequeo puntual (no en el RPC real que
  // realmente acredita/marca presente): si `esta_habilitado_para_disciplina`
  // todavía no está desplegada o el chequeo falla por lo que sea, se deja
  // el candidato visible en vez de romper toda la lista de sugerencias --
  // la protección real sigue siendo el trigger, esto es solo una ayuda
  // visual para no ofrecer un botón condenado a fallar.
  const resultados = await Promise.all(
    candidatos.map(async (c) => {
      if (c.yaRegistrado || !c.disciplineId) return c
      const { data: habilitado, error } = await supabase.rpc('esta_habilitado_para_disciplina', {
        p_user_id: c.userId,
        p_discipline_id: c.disciplineId,
      })
      if (error) {
        console.warn(`No se pudo chequear habilitación de ${c.nombre} para "${c.turno}":`, error.message)
        return c
      }
      return habilitado ? c : null
    }),
  )

  return resultados.filter(Boolean).map(({ disciplineId, ...resto }) => resto)
}

// "Dar Presente" de un inscripto real (viene de buscarSociosClaseActiva) --
// marca su booking de HOY como asistido, lo mismo que ya hace la pantalla
// de Clases fila por fila. Dispara el trigger award_xp_asistencia() en
// Supabase, que acredita los +100 XP con el discipline_id correcto de esa
// clase (a diferencia del Check-in de Musculación, que siempre usa la
// disciplina de membresía).
export async function darPresenteClase(bookingId) {
  const { error } = await supabase.from('bookings').update({ attended: true }).eq('id', bookingId)
  if (error) throw new Error(error.message)
}

// ============================================================
// Actividad Reciente (Dashboard) -- unifica Reservas creadas, Check-ins de
// Musculación, Asistencias confirmadas a clases y sus Reversiones en un
// solo stream cronológico.
// ============================================================

function formatMontoActividad(monto) {
  return new Intl.NumberFormat('es-AR', { style: 'currency', currency: 'ARS', maximumFractionDigits: 0 }).format(monto ?? 0)
}

export async function fetchActividadReciente(limite = 20) {
  const [
    { data: bookings, error: bookingsError },
    { data: eventos, error: eventosError },
    { data: pagosMp, error: pagosMpError },
  ] = await Promise.all([
    supabase
      .from('bookings')
      .select('id, created_at, profiles(full_name), classes(title)')
      .order('created_at', { ascending: false })
      .limit(limite),
    supabase
      .from('xp_events')
      // `xp_events` tiene DOS foreign keys a `profiles` (user_id -- quién
      // recibió el XP -- y created_by -- quién lo otorgó, ej. el admin desde
      // Check-in Rápido), así que el embed implícito `profiles(...)` es
      // ambiguo para PostgREST ("Could not embed because more than one
      // relationship was found for 'xp_events' and 'profiles'"). Se fuerza
      // la FK exacta -- acá siempre queremos el nombre del SOCIO (user_id),
      // no de quién otorgó el evento.
      .select('id, event_type, xp_amount, reference_id, created_at, profiles!xp_events_user_id_fkey(full_name), disciplines(name)')
      .in('event_type', ['asistencia', 'reversion'])
      .order('created_at', { ascending: false })
      .limit(limite),
    // Compras aprobadas por Mercado Pago (mp_process_payment las inserta acá
    // -- no hay una tabla de "actividad" aparte, se reusa pagos_socio como
    // ya se hacía con reservas/xp_events, mismo criterio de "una sola
    // fuente de verdad" que el resto del panel). Filtrado a estado='pagado':
    // un intento pendiente o rechazado no es "actividad" todavía.
    supabase
      .from('pagos_socio')
      // FK explícita: pagos_socio tiene DOS columnas que referencian
      // profiles (user_id Y created_by, ver supabase_migration_
      // ficha360.sql) -- sin el hint, PostgREST no puede elegir cuál usar y
      // tira "Could not embed because more than one relationship was
      // found for 'pagos_socio' and 'profiles'" (mismo motivo por el que
      // xp_events, más arriba, ya usa profiles!xp_events_user_id_fkey).
      .select('id, user_id, paquete, monto, created_at, mercado_pago_payment_id, profiles!pagos_socio_user_id_fkey(full_name)')
      .eq('origen', 'mercado_pago')
      .eq('estado', 'pagado')
      .order('created_at', { ascending: false })
      .limit(limite),
  ])
  if (bookingsError) throw new Error(bookingsError.message)
  if (eventosError && !esErrorDeRelacionFaltante(eventosError)) throw new Error(eventosError.message)
  if (pagosMpError && !esErrorDeRelacionFaltante(pagosMpError)) throw new Error(pagosMpError.message)

  const eventosFilas = eventos ?? []
  // Qué eventos de XP ya tienen una reversión registrada -- para no ofrecer
  // "Revertir" dos veces sobre el mismo (el RPC igual lo bloquea del lado
  // servidor, esto es solo para no mostrar un botón que va a fallar).
  const revertidos = new Set(
    eventosFilas.filter((e) => e.event_type === 'reversion' && e.reference_id).map((e) => e.reference_id),
  )

  const itemsReservas = (bookings ?? []).map((b) => {
    const clase = Array.isArray(b.classes) ? b.classes[0] : b.classes
    const perfil = Array.isArray(b.profiles) ? b.profiles[0] : b.profiles
    return {
      id: `reserva-${b.id}`,
      tipo: 'reserva',
      fecha: b.created_at,
      socioNombre: perfil?.full_name ?? 'Socio',
      detalle: `Reservó ${clase?.title ?? 'una clase'}`,
      xpEventId: null,
      xpAmount: null,
      revertido: false,
    }
  })

  const itemsXp = eventosFilas.map((e) => {
    const disciplina = Array.isArray(e.disciplines) ? e.disciplines[0] : e.disciplines
    const perfil = Array.isArray(e.profiles) ? e.profiles[0] : e.profiles
    const esReversion = e.event_type === 'reversion'
    const esClase = !esReversion && e.reference_id != null
    return {
      id: `xp-${e.id}`,
      tipo: esReversion ? 'reversion' : esClase ? 'asistencia_clase' : 'checkin_musculacion',
      fecha: e.created_at,
      socioNombre: perfil?.full_name ?? 'Socio',
      detalle: esReversion
        ? `Reversión de ${disciplina?.name ?? 'un evento'} (${e.xp_amount} XP)`
        : esClase
          ? `Asistencia confirmada: ${disciplina?.name ?? 'clase'}`
          : `Check-in de ${disciplina?.name ?? 'Aparatos'}`,
      xpEventId: esReversion ? null : e.id,
      xpAmount: e.xp_amount,
      revertido: !esReversion && revertidos.has(e.id),
    }
  })

  // El nombre del socio queda separado del detalle (mismo criterio que
  // reservas/asistencias arriba: el render ya antepone "{socioNombre} —
  // {detalle}") en vez de repetirlo dentro del texto.
  const itemsPagosMp = (pagosMp ?? []).map((p) => {
    const perfil = Array.isArray(p.profiles) ? p.profiles[0] : p.profiles
    return {
      id: `pago-mp-${p.id}`,
      tipo: 'pago_mercado_pago',
      fecha: p.created_at,
      socioNombre: perfil?.full_name ?? 'Socio',
      detalle: `Compró ${p.paquete} por ${formatMontoActividad(p.monto)} (Mercado Pago)`,
      xpEventId: null,
      xpAmount: null,
      revertido: false,
    }
  })

  return [...itemsReservas, ...itemsXp, ...itemsPagosMp]
    .sort((a, b) => new Date(b.fecha) - new Date(a.fecha))
    .slice(0, limite)
}

// Revierte un evento de XP (clase confirmada o check-in de Musculación) --
// inserta una fila de compensación NEGATIVA server-side (admin_revertir_xp_evento),
// nunca borra el evento original: la Actividad Reciente y el historial de
// la Ficha 360° siguen mostrando ambos movimientos.
export async function revertirXpEvento(xpEventId) {
  const { error } = await supabase.rpc('admin_revertir_xp_evento', { p_xp_event_id: xpEventId })
  if (error) throw new Error(error.message)
}
