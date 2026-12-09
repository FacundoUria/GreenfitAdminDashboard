// Simulaciones server-side de RPCs compartidas entre specs -- mismo
// criterio que ya usa cada spec para sus propios mocks puntuales (ver
// rpcAjustarCredito en creditos-por-disciplina.spec.js): no reimplementa
// el SQL entero, solo lo suficiente para que la UI reciba éxito/error
// reales y las tablas del fixture queden en el estado que produciría el
// RPC de verdad -- así los asserts de después pueden confiar en `tables`.

function isoUTC(date) {
  return date.toISOString().slice(0, 10)
}

function sumarDiasUTC(iso, dias) {
  const fecha = new Date(`${iso}T00:00:00.000Z`)
  fecha.setUTCDate(fecha.getUTCDate() + dias)
  return isoUTC(fecha)
}

// T2 (regla D) -- el corte de una fecha elegida es el FIN de ese día en
// Argentina (UTC-3 fijo): ((fecha + 1)::timestamp at time zone AR) - 1 µs.
// En JS, al milisegundo: "YYYY-MM-DD" -> "...(día siguiente)T02:59:59.999Z".
export function finDelDiaArgentinaISO(fechaISO) {
  return new Date(`${fechaISO}T23:59:59.999-03:00`).toISOString()
}

// (ts at time zone 'America/Argentina/Mendoza')::date -- ultimo_dia_plan() del SQL.
function diaArgentinaISO(timestampISO) {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/Argentina/Mendoza',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date(timestampISO))
}

// admin_acreditar_creditos_manual() (Fase 1,
// supabase_migration_admin_acreditar_creditos_manual.sql) -- la usan
// NuevoSocioModal.jsx (alta con créditos iniciales) y Socios.jsx
// (handleConfirmarPago, "Cobrar") desde la Fase 2. Mismo modelo de "plan
// único" que acreditar_pack(): resetea TODOS los créditos del socio a 0 y
// apaga cualquier Aparatos vigente, después acredita exactamente lo que
// vino en p_creditos/p_incluye_aparatos con una sola fecha (p_fecha_inicio,
// o hoy si es null, + p_dias_vigencia), y espeja socios.creditos/
// fecha_vencimiento desde ese resultado real -- nunca desde lo que el
// admin haya tipeado en el formulario.
export function mockAdminAcreditarCreditosManual(tables) {
  // tablasBase() no incluye `user_credits` por defecto (varias specs nunca
  // lo necesitan) -- se inicializa acá, mutando la misma referencia de
  // `tables`, para no romper si esta es la primera escritura de la sesión.
  if (!tables.user_credits) tables.user_credits = []

  return (request) => {
    const {
      p_user_id: userId,
      p_creditos: creditos,
      p_incluye_aparatos: incluyeAparatos,
      p_dias_vigencia: diasVigencia,
      p_fecha_inicio: fechaInicio,
    } = request.postDataJSON()

    if (!diasVigencia || diasVigencia <= 0) {
      return { __e2eError: { status: 400, body: { message: `p_dias_vigencia inválido: ${diasVigencia}` } } }
    }
    if ((!creditos || creditos.length === 0) && !incluyeAparatos) {
      return {
        __e2eError: {
          status: 400,
          body: {
            message:
              'No se especificó ningún crédito ni Aparatos para acreditar -- no se resetea el plan del socio sin darle algo a cambio.',
          },
        },
      }
    }

    const disciplinaPorId = new Map((tables.disciplines ?? []).map((d) => [d.id, d]))
    const aparatosDiscipline = (tables.disciplines ?? []).find((d) => d.kind === 'membership')

    const vistos = new Set()
    for (const { discipline_id: disciplineId } of creditos ?? []) {
      const disciplina = disciplinaPorId.get(disciplineId)
      if (!disciplina) {
        return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} no existe.` } } }
      }
      if (disciplina.kind !== 'credits') {
        return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} (${disciplina.kind}) no es de créditos.` } } }
      }
      if (vistos.has(disciplineId)) {
        return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} está repetida más de una vez en la carga.` } } }
      }
      vistos.add(disciplineId)
    }

    const ahoraISO = new Date().toISOString()

    // RESETEO -- créditos a 0 en TODAS las disciplinas de créditos del
    // socio, Aparatos vigente apagado (ayer, no hoy -- mismo fix que el
    // RPC real).
    //
    // T1 (R2, supabase_migration_t1_r2_lotes_en_cero.sql): igual que el RPC
    // real, se resetean los lotes con saldo O con fecha futura (también los
    // que ya estaban en 0): remaining_credits = 0 y expires_at = el menor
    // entre su fecha y ahora - 1 día (least() del SQL: los que ya venían
    // vencidos conservan su fecha real).
    const ayerISO = new Date(Date.now() - 86_400_000).toISOString()
    for (const fila of tables.user_credits ?? []) {
      if (fila.user_id !== userId) continue
      const disciplina = disciplinaPorId.get(fila.discipline_id)
      if (disciplina?.kind === 'credits' && ((fila.remaining_credits ?? 0) > 0 || (fila.expires_at && fila.expires_at > ahoraISO))) {
        fila.remaining_credits = 0
        if (fila.expires_at && fila.expires_at > ayerISO) fila.expires_at = ayerISO
      }
      if (aparatosDiscipline && fila.discipline_id === aparatosDiscipline.id && fila.expires_at && fila.expires_at > ahoraISO) {
        fila.expires_at = `${sumarDiasUTC(isoUTC(new Date()), -1)}T12:00:00.000Z`
      }
    }

    // Fecha única del plan nuevo. T2 (regla D): con fecha de inicio, el corte
    // es el FIN del día inicio + días en Argentina, igual que el RPC real. Sin
    // fecha de inicio, now() + días (como el RPC).
    const expiresAtPlanNueva = fechaInicio
      ? finDelDiaArgentinaISO(sumarDiasUTC(fechaInicio, diasVigencia))
      : new Date(Date.now() + diasVigencia * 86_400_000).toISOString()

    // ACREDITACIÓN -- solo lo que trae esta carga.
    let totalCreditos = 0
    for (const { discipline_id: disciplineId, credits } of creditos ?? []) {
      totalCreditos += credits
      tables.user_credits.push({
        id: `uc-e2e-${tables.user_credits.length + 1}-${disciplineId}`,
        user_id: userId,
        discipline_id: disciplineId,
        remaining_credits: credits,
        expires_at: expiresAtPlanNueva,
        created_at: new Date().toISOString(),
        discipline: disciplinaPorId.get(disciplineId),
      })
    }

    let aparatosExpiresAt = null
    if (incluyeAparatos && aparatosDiscipline) {
      tables.user_credits.push({
        id: `uc-e2e-aparatos-${tables.user_credits.length + 1}`,
        user_id: userId,
        discipline_id: aparatosDiscipline.id,
        remaining_credits: null,
        expires_at: expiresAtPlanNueva,
        created_at: new Date().toISOString(),
        discipline: aparatosDiscipline,
      })
      aparatosExpiresAt = expiresAtPlanNueva
    } else if (aparatosDiscipline) {
      // Estado REAL post-reseteo -- la fila más reciente de Aparatos de
      // este socio (la que se acaba de apagar arriba, si tenía alguna).
      const filasAparatos = (tables.user_credits ?? [])
        .filter((f) => f.user_id === userId && f.discipline_id === aparatosDiscipline.id)
        .sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
      aparatosExpiresAt = filasAparatos[0]?.expires_at ?? null
    }

    // Espejo en socios -- recalculado desde cero, mismo criterio que el RPC real.
    const profile = (tables.profiles ?? []).find((p) => p.id === userId)
    const socio = profile ? (tables.socios ?? []).find((s) => s.dni === profile.dni) : null
    if (socio) {
      socio.creditos = totalCreditos
      if (aparatosExpiresAt) {
        socio.fecha_vencimiento = diaArgentinaISO(aparatosExpiresAt)
      }
    }

    return null
  }
}

// fecha_plan_socio() de T2 (supabase_migration_t2_fecha_plan_editar_fecha.sql):
// con saldo o Aparatos vigente, la más lejana entre lo usable; todo en 0 pero
// con lotes vigentes, la del lote de créditos creado más recientemente
// (empate: la más lejana); nada, null.
function fechaPlanSocio(tables, userId, ahoraISO) {
  const kindDe = (fila) => (tables.disciplines ?? []).find((d) => d.id === fila.discipline_id)?.kind
  const vigentes = (tables.user_credits ?? []).filter(
    (fila) => fila.user_id === userId && fila.expires_at && fila.expires_at > ahoraISO,
  )
  const usables = vigentes.filter(
    (fila) => kindDe(fila) === 'membership' || (kindDe(fila) === 'credits' && (fila.remaining_credits ?? 0) > 0),
  )
  if (usables.length > 0) return usables.map((f) => f.expires_at).sort().at(-1)
  const enCero = vigentes
    .filter((fila) => kindDe(fila) === 'credits')
    .sort((a, b) => (b.created_at ?? '').localeCompare(a.created_at ?? '') || b.expires_at.localeCompare(a.expires_at))
  return enCero[0]?.expires_at ?? null
}

// Ficha del socio en socios por el DNI de su perfil. T3 (D-T3c), igual que el
// RPC real: con DNI y sin ficha, error -- acá se chequea antes de tocar nada
// (el RPC real revierte todo).
function fichaDelSocio(tables, userId) {
  const profile = (tables.profiles ?? []).find((p) => p.id === userId)
  const socio = profile ? (tables.socios ?? []).find((s) => s.dni === profile.dni) : null
  if (profile?.dni && !socio) {
    return {
      error: {
        __e2eError: {
          status: 400,
          body: { message: `El socio tiene DNI ${profile.dni} pero no hay ninguna ficha en Socios con ese DNI -- no se cambió nada.` },
        },
      },
    }
  }
  return { socio }
}

function totalCreditosVigentes(tables, userId, ahoraISO) {
  return (tables.user_credits ?? [])
    .filter((f) => {
      if (f.user_id !== userId || !f.expires_at || f.expires_at <= ahoraISO || (f.remaining_credits ?? 0) <= 0) return false
      const d = (tables.disciplines ?? []).find((disc) => disc.id === f.discipline_id)
      return d?.kind === 'credits'
    })
    .reduce((suma, f) => suma + f.remaining_credits, 0)
}

// admin_fijar_creditos_disciplina() -- la usa CreditosEditablesSocio.jsx tanto
// para "Fijar en" (disciplina ya activa) como para "+ Agregar disciplina"
// (CAMBIO 2, disciplina sin ningún lote todavía). A diferencia de
// admin_acreditar_creditos_manual, esta NO resetea el resto del plan -- solo
// pone en 0 los lotes activos de LA disciplina que se está fijando.
//
// T3 (supabase_migration_t3_fecha_plan_editor_creditos.sql), igual que el RPC
// real: la fecha del plan (fecha_plan_socio, o now()+30 días) se calcula ANTES
// de poner nada en 0; en esa disciplina, los lotes en 0 de OTRO día que el plan
// se vencen (D-T3a); fijar en 0 no crea un lote (D-T3b); si el plan nace acá,
// la ficha refleja su fecha.
export function mockAdminFijarCreditosDisciplina(tables) {
  if (!tables.user_credits) tables.user_credits = []

  return (request) => {
    const { p_user_id: userId, p_discipline_id: disciplineId, p_creditos: creditos } = request.postDataJSON()

    if (creditos == null || creditos < 0) {
      return { __e2eError: { status: 400, body: { message: `p_creditos inválido: ${creditos}` } } }
    }

    const disciplina = (tables.disciplines ?? []).find((d) => d.id === disciplineId)
    if (!disciplina) {
      return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} no existe.` } } }
    }
    if (disciplina.kind !== 'credits') {
      return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} no es de créditos.` } } }
    }

    const { socio, error } = fichaDelSocio(tables, userId)
    if (error) return error

    const ahoraISO = new Date().toISOString()
    const fechaExistente = fechaPlanSocio(tables, userId, ahoraISO)
    const fechaPlan = fechaExistente ?? new Date(Date.now() + 30 * 86_400_000).toISOString()
    const diaPlan = diaArgentinaISO(fechaPlan)
    const ayerISO = new Date(Date.now() - 86_400_000).toISOString()

    for (const fila of tables.user_credits) {
      if (fila.user_id !== userId || fila.discipline_id !== disciplineId) continue
      if ((fila.remaining_credits ?? 0) > 0) fila.remaining_credits = 0
      if (fila.expires_at && fila.expires_at > ahoraISO && diaArgentinaISO(fila.expires_at) !== diaPlan) {
        fila.expires_at = ayerISO
      }
    }

    if (creditos > 0) {
      tables.user_credits.push({
        id: `uc-e2e-fijar-${tables.user_credits.length + 1}`,
        user_id: userId,
        discipline_id: disciplineId,
        remaining_credits: creditos,
        expires_at: fechaPlan,
        created_at: new Date().toISOString(),
        discipline: disciplina,
      })
    }

    if (socio) {
      socio.creditos = totalCreditosVigentes(tables, userId, ahoraISO)
      if (!fechaExistente && creditos > 0) socio.fecha_vencimiento = diaArgentinaISO(fechaPlan)
    }

    return null
  }
}

// admin_ajustar_credito_disciplina() -- +1/-1 de CreditosEditablesSocio.jsx.
// T3, igual que el RPC real: al sumar, primero el lote del plan de esa
// disciplina (mismo día en Argentina, aunque esté en 0; entre varios, el que
// tiene saldo y después el más nuevo); si no hay, un lote nuevo con la fecha
// del plan. Al restar, FIFO; si no alcanza, error y no cambia nada (D-T3d).
export function mockAdminAjustarCreditoDisciplina(tables) {
  if (!tables.user_credits) tables.user_credits = []

  return (request) => {
    const { p_user_id: userId, p_discipline_id: disciplineId, p_delta: delta } = request.postDataJSON()

    const disciplina = (tables.disciplines ?? []).find((d) => d.id === disciplineId)
    if (!disciplina) {
      return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} no existe.` } } }
    }
    if (disciplina.kind !== 'credits') {
      return { __e2eError: { status: 400, body: { message: `La disciplina ${disciplineId} no es de créditos.` } } }
    }
    if (!delta) return null

    const { socio, error } = fichaDelSocio(tables, userId)
    if (error) return error

    const ahoraISO = new Date().toISOString()
    const deEstaDisciplina = tables.user_credits.filter(
      (f) => f.user_id === userId && f.discipline_id === disciplineId && f.expires_at && f.expires_at > ahoraISO,
    )
    let planNuevo = false
    let fechaPlan = null

    if (delta > 0) {
      const fechaExistente = fechaPlanSocio(tables, userId, ahoraISO)
      fechaPlan = fechaExistente ?? new Date(Date.now() + 30 * 86_400_000).toISOString()
      const diaPlan = diaArgentinaISO(fechaPlan)
      const [lotePlan] = deEstaDisciplina
        .filter((f) => diaArgentinaISO(f.expires_at) === diaPlan)
        .sort(
          (a, b) =>
            Number((b.remaining_credits ?? 0) > 0) - Number((a.remaining_credits ?? 0) > 0) ||
            (b.created_at ?? '').localeCompare(a.created_at ?? '') ||
            b.expires_at.localeCompare(a.expires_at),
        )
      if (lotePlan) {
        lotePlan.remaining_credits = (lotePlan.remaining_credits ?? 0) + delta
      } else {
        tables.user_credits.push({
          id: `uc-e2e-ajustar-${tables.user_credits.length + 1}`,
          user_id: userId,
          discipline_id: disciplineId,
          remaining_credits: delta,
          expires_at: fechaPlan,
          created_at: new Date().toISOString(),
          discipline: disciplina,
        })
        planNuevo = !fechaExistente
      }
    } else {
      const conSaldo = deEstaDisciplina
        .filter((f) => (f.remaining_credits ?? 0) > 0)
        .sort((a, b) => a.expires_at.localeCompare(b.expires_at))
      const disponible = conSaldo.reduce((suma, f) => suma + f.remaining_credits, 0)
      if (disponible < Math.abs(delta)) {
        return {
          __e2eError: {
            status: 400,
            body: {
              message: `El socio no tiene ${Math.abs(delta)} crédito(s) vigentes de ${disciplina.name} para descontar -- no se cambió nada.`,
            },
          },
        }
      }
      let restante = Math.abs(delta)
      for (const fila of conSaldo) {
        if (restante <= 0) break
        const descuento = Math.min(fila.remaining_credits, restante)
        fila.remaining_credits -= descuento
        restante -= descuento
      }
    }

    if (socio) {
      socio.creditos = totalCreditosVigentes(tables, userId, ahoraISO)
      if (planNuevo) socio.fecha_vencimiento = diaArgentinaISO(fechaPlan)
    }

    return null
  }
}

// admin_agregar_aparatos_socio() -- "+ Agregar Aparatos". T3 (D3), igual que
// el RPC real: exactamente UNA disciplina de membresía (D-T3e); si ya tiene
// Aparatos vigente, error; la fecha es fecha_plan_socio() o now()+30 días, y la
// ficha refleja ese día.
export function mockAdminAgregarAparatosSocio(tables) {
  if (!tables.user_credits) tables.user_credits = []
  const error = (message) => ({ __e2eError: { status: 400, body: { message } } })

  return (request) => {
    const { p_user_id: userId } = request.postDataJSON()

    const membresias = (tables.disciplines ?? []).filter((d) => d.kind === 'membership')
    if (membresias.length === 0) return error('No hay ninguna disciplina de tipo membresía (Aparatos) en el catálogo.')
    if (membresias.length > 1) {
      return error(
        `Hay ${membresias.length} disciplinas de tipo membresía en el catálogo y tiene que haber una sola (Aparatos) -- revisalo en Configuración. No se cambió nada.`,
      )
    }
    const [aparatos] = membresias

    const ahoraISO = new Date().toISOString()
    const yaVigente = tables.user_credits.some(
      (f) => f.user_id === userId && f.discipline_id === aparatos.id && f.expires_at && f.expires_at > ahoraISO,
    )
    if (yaVigente) return error('El socio ya tiene Aparatos vigente -- no hay nada que agregar.')

    const { socio, error: errorFicha } = fichaDelSocio(tables, userId)
    if (errorFicha) return errorFicha

    const fechaPlan = fechaPlanSocio(tables, userId, ahoraISO) ?? new Date(Date.now() + 30 * 86_400_000).toISOString()
    tables.user_credits.push({
      id: `uc-e2e-aparatos-${tables.user_credits.length + 1}`,
      user_id: userId,
      discipline_id: aparatos.id,
      remaining_credits: null,
      expires_at: fechaPlan,
      created_at: new Date().toISOString(),
      discipline: aparatos,
    })

    if (socio) socio.fecha_vencimiento = diaArgentinaISO(fechaPlan)

    return null
  }
}

// admin_socios_pendientes_de_cargar() -- "Pagos sin cargar en la app",
// calculada en cada llamada desde las MISMAS `tables` del spec (así, cargar
// algo desde Editar Socio saca al socio de verdad). Mismo criterio que el SQL
// (supabase_migration_tanda_psc_pendientes_cubiertos.sql):
// - ficha activa, fecha_vencimiento >= hoy, ultimo_pago >= hoy - 35 (días en
//   Argentina), y una cuenta (profile) con su DNI;
// - Pendientes-UP: ningún lote creado desde las 00:00 AR del día del pago;
// - Tanda PSC: tampoco figura si cada entrada no vacía del plan de la ficha
//   tiene un lote vigente de esa disciplina (sin distinguir mayúsculas ni
//   espacios; "Pase Libre" = la de membresía) que vence (día AR) el día de la
//   ficha o después. Plan vacío: sigue figurando.
export function mockPendientesDeCargar(tables) {
  const normalizar = (texto) => String(texto ?? '').trim().toLowerCase()

  return () => {
    const ahoraISO = new Date().toISOString()
    const hoy = diaArgentinaISO(ahoraISO)
    const disciplinaPorId = new Map((tables.disciplines ?? []).map((d) => [d.id, d]))

    const lotesDe = (dni) => {
      const ids = new Set((tables.profiles ?? []).filter((p) => p.dni === dni).map((p) => p.id))
      return (tables.user_credits ?? []).filter((uc) => ids.has(uc.user_id))
    }

    const cubierta = (socio, entrada) =>
      lotesDe(socio.dni).some((uc) => {
        const disciplina = disciplinaPorId.get(uc.discipline_id) ?? uc.discipline
        if (!disciplina || !uc.expires_at || uc.expires_at <= ahoraISO) return false
        if (diaArgentinaISO(uc.expires_at) < socio.fecha_vencimiento) return false
        return (
          normalizar(disciplina.name) === normalizar(entrada) ||
          (normalizar(entrada) === 'pase libre' && disciplina.kind === 'membership')
        )
      })

    return (tables.socios ?? [])
      .filter((s) => s.activo !== false)
      .filter((s) => s.fecha_vencimiento && s.fecha_vencimiento >= hoy)
      .filter((s) => s.ultimo_pago && s.ultimo_pago >= sumarDiasUTC(hoy, -35))
      .filter((s) => (tables.profiles ?? []).some((p) => p.dni === s.dni))
      .filter((s) => {
        const desde = new Date(`${s.ultimo_pago}T00:00:00-03:00`).getTime()
        return !lotesDe(s.dni).some((uc) => new Date(uc.created_at).getTime() >= desde)
      })
      .filter((s) => {
        const entradas = (s.plan ?? []).filter((entrada) => normalizar(entrada) !== '')
        return entradas.length === 0 || !entradas.every((entrada) => cubierta(s, entrada))
      })
      .sort((a, b) => b.ultimo_pago.localeCompare(a.ultimo_pago) || String(a.id).localeCompare(String(b.id)))
      .map((s) => ({
        socio_id: s.id,
        nombre: s.nombre,
        apellido: s.apellido,
        dni: s.dni,
        plan: s.plan,
        creditos_ficha: s.creditos,
        fecha_vencimiento_ficha: s.fecha_vencimiento,
        ultimo_pago: s.ultimo_pago,
      }))
  }
}

// admin_editar_fecha_vencimiento_socio() (CAMBIO 3 "editar la fecha del
// plan", supabase_migration_admin_editar_fecha_vencimiento_socio.sql) --
// ADITIVO, no reemplaza a admin_acreditar_creditos_manual/
// admin_fijar_creditos_disciplina de arriba. Mismo guard que el RPC real:
// rechaza si el socio no tiene ninguna disciplina de créditos con saldo Y
// vigente, ni Aparatos vigente. Si tiene algo activo, mueve expires_at de
// TODAS esas filas al mismo valor nuevo -- nunca remaining_credits.
//
// T2 (supabase_migration_t2_fecha_plan_editar_fecha.sql), igual que el RPC
// real: rechaza fechas anteriores a hoy o a más de 1 año (hoy en Argentina);
// el corte es el FIN del día elegido en Argentina; vence los lotes en 0 de
// OTRA fecha y mueve Aparatos, los lotes con saldo (de cualquier fecha) y los
// lotes en 0 del plan (mismo día en Argentina que la fecha del plan).
export function mockAdminEditarFechaVencimientoSocio(tables) {
  const error = (message) => ({ __e2eError: { status: 400, body: { message } } })
  const ddmmaaaa = (fechaISO) => fechaISO.split('-').reverse().join('/')

  return (request) => {
    const { p_user_id: userId, p_nueva_fecha: nuevaFecha } = request.postDataJSON()
    const ahoraISO = new Date().toISOString()
    const hoy = diaArgentinaISO(ahoraISO)
    const [anio, mes, dia] = hoy.split('-').map(Number)
    const tope = `${anio + 1}-${String(mes).padStart(2, '0')}-${String(Math.min(dia, new Date(Date.UTC(anio + 1, mes, 0)).getUTCDate())).padStart(2, '0')}`

    if (!nuevaFecha) return error('Elegí una fecha.')
    if (nuevaFecha < hoy) return error(`No se puede poner un vencimiento anterior a hoy (${ddmmaaaa(hoy)}).`)
    if (nuevaFecha > tope) return error(`El vencimiento no puede pasar de un año desde hoy (${ddmmaaaa(tope)}). Revisá la fecha.`)

    const disciplinaPorId = new Map((tables.disciplines ?? []).map((d) => [d.id, d]))
    const kindDe = (fila) => disciplinaPorId.get(fila.discipline_id)?.kind
    const vigentes = (tables.user_credits ?? []).filter(
      (fila) => fila.user_id === userId && fila.expires_at && fila.expires_at > ahoraISO && kindDe(fila),
    )
    const usables = vigentes.filter(
      (fila) => kindDe(fila) === 'membership' || (kindDe(fila) === 'credits' && (fila.remaining_credits ?? 0) > 0),
    )
    if (usables.length === 0) {
      return error('Este socio no tiene ningún plan activo -- para asignarle una fecha nueva, hay que usar Cobrar, no editar la fecha.')
    }

    // DNI sin ficha en socios: el RPC real revierte todo -- acá se chequea antes de tocar nada.
    const profile = (tables.profiles ?? []).find((p) => p.id === userId)
    const socio = profile ? (tables.socios ?? []).find((s) => s.dni === profile.dni) : null
    if (profile?.dni && !socio) {
      return error(`El socio tiene DNI ${profile.dni} pero no hay ninguna ficha en Socios con ese DNI -- no se cambió nada.`)
    }

    // fecha_plan_socio(): con algo usable, la más lejana entre lo usable.
    const diaPlan = diaArgentinaISO(usables.map((f) => f.expires_at).sort().at(-1))
    const corte = finDelDiaArgentinaISO(nuevaFecha)
    const enCero = (fila) => kindDe(fila) === 'credits' && (fila.remaining_credits ?? 0) <= 0

    // 1) Lotes en 0 de OTRA fecha: vencidos (least(expires_at, now() - 1 día)).
    const ayerISO = new Date(Date.now() - 86_400_000).toISOString()
    for (const fila of vigentes) {
      if (enCero(fila) && diaArgentinaISO(fila.expires_at) !== diaPlan) fila.expires_at = ayerISO
    }
    // 2) El resto de lo vigente, al fin del día elegido.
    let movidas = 0
    for (const fila of vigentes) {
      if (fila.expires_at <= ahoraISO) continue
      if (!enCero(fila) || diaArgentinaISO(fila.expires_at) === diaPlan) {
        fila.expires_at = corte
        movidas++
      }
    }

    if (socio) socio.fecha_vencimiento = nuevaFecha

    return movidas
  }
}
