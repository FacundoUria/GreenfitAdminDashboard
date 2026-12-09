import { useEffect, useState } from 'react'
import { Loader2, Minus, Pencil, Plus, RefreshCw } from 'lucide-react'
import {
  ESPERA_CUENTA_CREDITOS,
  TEXTO_CUENTA_EN_CREACION,
  TEXTO_CUENTA_NO_CREADA,
  tieneDniValido,
} from '../utils/avisoSinCuenta'
import { fechaMasUnAnio, formatFecha } from '../utils/fecha'
import { diaArgentinaISO } from '../utils/fechaPlan'
import { ahoraEnArgentina } from '../utils/ahoraArgentina'
import { resolverUserIdPorDni, fetchCreditosPorDisciplina, fetchMembresiasVigentesPorDni } from '../utils/fichaSocioPwa'
import {
  fijarCreditosDisciplina,
  ajustarCreditoDisciplina,
  agregarAparatosSocio,
  editarFechaVencimientoSocio,
} from '../utils/creditosPwa'
import { creditosSinConfirmar } from '../utils/creditosSinConfirmar'

// Tanda PSC (D1) -- Enter en un campo de Créditos hace la acción de SU fila
// («Agregar», su «Guardar» o «Guardar fecha»), nunca el «Guardar» grande del
// modal: este componente vive adentro del <form> de Editar Socio y, sin el
// preventDefault, Enter mandaba ese form (y la fila se perdía).
const alPresionarEnter = (accion) => (event) => {
  if (event.key !== 'Enter') return
  event.preventDefault()
  accion()
}

// CAMBIO 5 (re-agregar Aparatos) -- mismo criterio PLAN-INDEPENDIENTE que ya
// usan aparatosActivoReal() en SociosTabla.jsx y NuevoSocioModal.jsx
// (duplicado a propósito, mismo patrón que esos dos).
//
// BUG REAL (caso Arianna Isgro, DNI 51705419, fix aplicado a las 3 copias
// de esta función): ANTES esto comparaba `socio.fechaVencimiento` (mirror
// de socios.fecha_vencimiento) contra hoy -- un residuo (import de CrossFy,
// campo viejo ya eliminado) podía dejar esa fecha en el futuro SIN ninguna
// fila real de Aparatos detrás, y esta función decía "ya está vigente"
// justo cuando el botón de abajo ("+ Agregar Aparatos") era LO ÚNICO que
// podía corregirlo -- quedaba oculto, sin ninguna forma de arreglarlo desde
// acá. Ahora lee `socio.aparatosVigenteReal`, resuelto contra user_credits
// de verdad (fetchAparatosVigentePorDni, Socios.jsx).
// `aparatosVigenteReal` es TRI-ESTADO (ver fetchAparatosVigentePorDni en
// fichaSocioPwa.js) -- true | false | undefined: `false` es "tiene cuenta
// PWA confirmada, sin nada real" (gana sobre cualquier fecha_vencimiento
// fantasma, caso Agustina Aguero); `undefined` es "sin cuenta PWA, no hay
// ninguna fila posible" -- ahí sí se cae a fecha_vencimiento directa (caso
// real: Lucía Paz, cobrada 100% por mostrador, nunca se registró en la app).
function aparatosActivoReal(socio) {
  const vigente = socio?.aparatosVigenteReal
  if (vigente === true) return true
  if (vigente === false) return false
  if (!socio?.fechaVencimiento) return false
  return new Date(`${socio.fechaVencimiento}T00:00:00`).getTime() > Date.now()
}

// CAMBIO 3 ("editar la fecha del plan") -- bajo "plan único", Aparatos +
// todas las disciplinas de créditos vigentes de un socio comparten la MISMA
// fecha (`fila.proximoVencimiento`, ya resuelto por fetchCreditosPorDisciplina
// -- mismo dato que ya se ve en cada fila de crédito). Se toma la más
// lejana entre las fuentes reales vigentes -- deberían coincidir todas; si
// por algo raro no coincidieran, la más lejana es la que sigue vigente
// después. `null` = sin ningún plan activo (mismo criterio que el guard del
// RPC admin_editar_fecha_vencimiento_socio) -- ahí esta sección no se
// ofrece en absoluto, mismo criterio que "+ Agregar disciplina"/"+ Agregar
// Aparatos" ya usan para casos sin nada real.
//
// T2 -- la fecha de Aparatos sale de la fila REAL vigente
// (`fechaAparatosReal`, se vuelve a leer en cada cargar()) y no del espejo
// `socio.fechaVencimiento`: ese es una foto de cuando se abrió el modal y,
// al ACORTAR la fecha del plan, seguía ganando como "la más lejana" con la
// fecha vieja. El espejo queda solo para quien no tiene fila real.
function fechaPlanActual(socio, filas, fechaAparatosReal) {
  const candidatos = []
  if (fechaAparatosReal) candidatos.push(fechaAparatosReal)
  else if (aparatosActivoReal(socio) && socio.fechaVencimiento) candidatos.push(socio.fechaVencimiento)
  for (const fila of filas) {
    if (fila.proximoVencimiento) candidatos.push(fila.proximoVencimiento)
  }
  if (candidatos.length === 0) return null
  return candidatos.reduce((masLejana, actual) => (new Date(actual) > new Date(masLejana) ? actual : masLejana))
}

// "YYYY-MM-DD" para precargar el <input type="date"> -- un valor "solo
// fecha" se usa tal cual; un timestamp, con su día en hora ARGENTINA (T2:
// antes getDate() local -- en una PC fuera de hora Argentina, un corte a fin
// del día precargaba el día siguiente y "Guardar fecha" sin tocar nada le
// sumaba un día al socio).
function aFechaInput(valor) {
  if (!valor) return ''
  if (typeof valor === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(valor)) return valor
  return diaArgentinaISO(valor) ?? ''
}

// Reemplaza a los steppers -/+1/+4/+8/+12 que vivían sueltos en cada fila
// de SociosTabla.jsx -- con datos sucios de la migración de CrossFy,
// corregir a alguien con muchos créditos de más obligaba a tocar "-1"
// decenas de veces. Acá, dentro de "Editar Socio": una fila por disciplina
// de créditos, con el TOTAL editable a mano (número exacto) + +1/-1 para
// el ajuste rápido de siempre. La fecha de vencimiento (la más próxima
// entre los lotes activos) es solo informativa en esta versión -- no
// editable acá.
//
// FIX (modelo de "plan único", caso real Facundo Uria DNI 44537978) --
// ANTES las filas venían de planesDeCreditos(socio.plan) (el checkbox de
// "Editar Socio"), resolviendo cada nombre contra el catálogo aparte. Eso
// tenía dos problemas bajo el modelo nuevo: (1) una disciplina con
// créditos reales y vigentes pero SIN tildar en el plan (comprada por
// pack, nunca tildada a mano -- caso Kickstrike) no aparecía; (2) una
// disciplina tildada pero sin nada vigente (residuo viejo -- caso Boxeo)
// sí aparecía, con 0. Ahora las filas salen DIRECTO de
// fetchCreditosPorDisciplina() (ya filtra a "tiene al menos un lote
// activo", ver fichaSocioPwa.js) -- el `disciplineId` de cada fila ya
// viene resuelto real desde ahí (el join contra user_credits), así que ya
// no hace falta resolverDisciplinaId() por nombre acá tampoco.
//
// "+ Agregar disciplina" -- ANTES esta sección solo podía AJUSTAR lo que
// ya existía: para darle a un socio créditos de una disciplina sin ningún
// lote activo todavía (su primera vez ahí) había que pasar sí o sí por
// "Registrar Pago". Ahora `disciplinasActivas` (catálogo real, kind=
// 'credits') menos las que ya están en `filas` da el combo de disciplinas
// "agregables" -- elegir una y poner una cantidad llama al MISMO
// fijarCreditosDisciplina() de siempre (admin_fijar_creditos_disciplina),
// sin ningún cambio de RPC: esa función ya resuelve sola la fecha
// correcta (la del plan vigente del socio si tiene algo activo, o
// now()+30 días si no tiene nada), así que la disciplina nueva queda
// automáticamente con la MISMA fecha que el resto sin que este componente
// tenga que calcular ni pasar nada de fechas.
function CreditosEditablesSocio({
  socio,
  disciplinasActivas = [],
  onCreditosActualizados,
  // Cuánto seguir buscando una cuenta que se está creando. Solo los tests lo achican.
  esperaCuenta = ESPERA_CUENTA_CREDITOS,
  // Tanda PSC (parte 1) -- avisa al modal la lista de lo que quedó sin
  // confirmar (creditosSinConfirmar) cada vez que cambia; `marcarPendientes`
  // (el modal ya frenó un cierre) pone en rojo esas filas.
  onPendientesChange,
  marcarPendientes = false,
}) {
  const [userId, setUserId] = useState(null)
  const [filas, setFilas] = useState([])
  const [cargando, setCargando] = useState(true)
  const [error, setError] = useState(null)
  // Texto que el admin escribió en el input, SOLO de las filas que tocó, por
  // disciplineId; el resto muestra el saldo real (`fila.remainingCredits`).
  // Tanda PSC: antes era una copia de TODAS las filas que cargar() pisaba
  // después de cada guardado -- un número tipeado en otra fila sin su
  // «Guardar» se borraba sin aviso. Ahora sobrevive a la recarga y se limpia
  // solo al guardar (o ajustar) esa misma fila.
  const [editados, setEditados] = useState({})
  // Disciplina en vuelo -- deshabilita SOLO esa fila, no el resto. Clave
  // por `fila.disciplina` (nombre, siempre truthy) y NO por
  // `fila.disciplineId`: aunque hoy todo `disciplineId` viene resuelto
  // real (ver más abajo), usar el nombre es más robusto igual -- no
  // depende de que ese invariante se mantenga para siempre.
  const [procesando, setProcesando] = useState(null)

  // Contador que se bumpea después de guardar/ajustar para volver a pedir
  // los datos -- mismo criterio que FichaSocioHistorial.jsx: `cargar()`
  // vive DENTRO del efecto (no como una función de component-scope que el
  // efecto llama) para que el efecto "sincronice con el sistema externo"
  // en vez de ejecutar un setState directo en su cuerpo. `cancelado` evita
  // pisar el estado si el socio cambia (o el modal se cierra) a mitad de
  // una carga en vuelo.
  const [refrescarTick, setRefrescarTick] = useState(0)

  // Cuenta en creación: el DNI se acaba de guardar y on_socio_dni_upsert crea
  // la cuenta de la app en segundo plano (unos segundos). Antes se buscaba UNA
  // vez al abrir y, si todavía no estaba, cada botón decía "no tiene cuenta".
  // Ahora, con DNI válido y sin cuenta, se sigue buscando sola un rato
  // (esperaCuenta); al aparecer se recarga todo. `intentoCuenta` lo bumpea
  // "Reintentar"; `agotadoEn` marca qué búsqueda (dni#intento) terminó sin
  // encontrarla, para no arrastrarlo si cambia el socio.
  const [intentoCuenta, setIntentoCuenta] = useState(0)
  const [agotadoEn, setAgotadoEn] = useState(null)
  const claveBusqueda = `${socio.dni}#${intentoCuenta}`
  const buscandoCuenta = !cargando && !error && !userId && tieneDniValido(socio.dni)
  const cuentaAgotada = buscandoCuenta && agotadoEn === claveBusqueda

  // "+ Agregar disciplina" -- estado del mini-form inline, separado del de
  // las filas existentes (valores/procesando) para no pisarse entre sí.
  const [agregando, setAgregando] = useState(false)
  const [disciplinaNuevaId, setDisciplinaNuevaId] = useState('')
  const [cantidadNueva, setCantidadNueva] = useState('')
  const [guardandoNueva, setGuardandoNueva] = useState(false)

  // "+ Agregar Aparatos" (CAMBIO 5) -- `aparatosAgregado` es un flag LOCAL
  // que evita mostrar el botón de nuevo en la misma sesión del modal ANTES
  // de que termine el refetch real: `onCreditosActualizados` (Socios.jsx,
  // refrescarCreditosPwa) sí vuelve a pedir aparatosVigenteReal (ver
  // fetchAparatosVigentePorDni), pero eso es async y el `socio` que este
  // componente recibe por prop no se actualiza hasta que el padre
  // re-renderice con el resultado -- este flag cubre ese instante.
  const [aparatosAgregado, setAparatosAgregado] = useState(false)
  const [guardandoAparatos, setGuardandoAparatos] = useState(false)
  const aparatosVigente = aparatosActivoReal(socio) || aparatosAgregado
  // Sin cuenta PWA resuelta (userId null -- ej. socio sin DNI cargado, ver
  // creditos-sin-dni.spec.js), "+ Agregar Aparatos" está destinado a fallar
  // siempre (mismo alert que el resto de esta sección) -- mismo criterio de
  // "ausencia de UI en vez de alert en runtime" que ya rige acá: se puede
  // agregar Aparatos solo si hay un userId real sobre el que hacerlo.
  const puedeAgregarAparatos = !aparatosVigente && !!userId

  // "Vencimiento del plan" (CAMBIO 3) -- estado del editor inline, mismo
  // patrón que "+ Agregar disciplina" (abrir/cancelar/guardar separado del
  // resto).
  const [fechaAparatosReal, setFechaAparatosReal] = useState(null)
  const [editandoFecha, setEditandoFecha] = useState(false)
  const [nuevaFechaPlan, setNuevaFechaPlan] = useState('')
  const [guardandoFecha, setGuardandoFecha] = useState(false)

  useEffect(() => {
    let cancelado = false

    async function cargar() {
      setCargando(true)
      setError(null)
      try {
        const [idResuelto, mapaCreditos, membresias] = await Promise.all([
          resolverUserIdPorDni(socio.dni),
          fetchCreditosPorDisciplina([socio.dni]),
          fetchMembresiasVigentesPorDni([socio.dni]),
        ])
        if (cancelado) return
        setUserId(idResuelto)
        // La más lejana entre las membresías vigentes reales (Aparatos).
        const vencimientosAparatos = (membresias?.disciplinasPorDni?.get(socio.dni) ?? []).map((m) => m.expiresAt)
        setFechaAparatosReal(
          vencimientosAparatos.length > 0
            ? vencimientosAparatos.reduce((max, f) => (new Date(f) > new Date(max) ? f : max))
            : null,
        )

        // Las filas salen DIRECTO de lo que fetchCreditosPorDisciplina ya
        // trae -- esa función filtra a "tiene al menos un lote activo" (ver
        // fichaSocioPwa.js), y el disciplineId de cada entrada ya es el
        // real (viene del join contra user_credits, no de resolver un
        // nombre de plan contra el catálogo).
        const entradas = mapaCreditos.get(socio.dni) ?? []
        const nuevasFilas = entradas.map((entrada) => ({
          disciplina: entrada.disciplineName,
          disciplineId: entrada.disciplineId,
          remainingCredits: entrada.remainingCredits,
          proximoVencimiento: entrada.lotes?.[0]?.expiresAt ?? null,
        }))
        setFilas(nuevasFilas)
      } catch (err) {
        if (cancelado) return
        setError(err instanceof Error ? err.message : 'No se pudieron cargar los créditos.')
      } finally {
        if (!cancelado) setCargando(false)
      }
    }

    cargar()
    return () => {
      cancelado = true
    }
  }, [socio.dni, refrescarTick])

  // Primitivos (no el objeto) en las dependencias: un objeto nuevo en cada
  // render reiniciaría la búsqueda.
  const { intentos: intentosCuenta, esperaMs: esperaMsCuenta } = esperaCuenta

  useEffect(() => {
    if (!buscandoCuenta || agotadoEn === claveBusqueda) return undefined
    let cancelado = false

    async function buscar() {
      for (let i = 0; i < intentosCuenta; i += 1) {
        await new Promise((resolve) => setTimeout(resolve, esperaMsCuenta))
        if (cancelado) return
        const id = await resolverUserIdPorDni(socio.dni)
        if (cancelado) return
        if (id) {
          setRefrescarTick((tick) => tick + 1)
          return
        }
      }
      if (!cancelado) setAgotadoEn(claveBusqueda)
    }

    buscar()
    return () => {
      cancelado = true
    }
  }, [buscandoCuenta, agotadoEn, claveBusqueda, socio.dni, intentosCuenta, esperaMsCuenta])

  const handleChangeValor = (disciplineId) => (event) => {
    setEditados((prev) => ({ ...prev, [disciplineId]: event.target.value }))
  }

  // Lo que se ve en el input de una fila: lo tipeado, o el saldo real.
  const valorDe = (fila) => editados[fila.disciplineId] ?? String(fila.remainingCredits)

  const olvidarEditado = (disciplineId) => {
    setEditados((prev) => {
      if (!(disciplineId in prev)) return prev
      const siguiente = { ...prev }
      delete siguiente[disciplineId]
      return siguiente
    })
  }

  const handleGuardar = async (fila) => {
    if (!fila.disciplineId) {
      window.alert(`No se encontró "${fila.disciplina}" en el catálogo de Disciplinas -- revisalo en Configuración.`)
      return
    }
    if (!userId) {
      window.alert('Este socio todavía no tiene cuenta en la app -- no se pueden editar créditos acá todavía.')
      return
    }

    const texto = valorDe(fila).trim()
    const nuevoValor = Number(texto)
    if (texto === '' || !Number.isInteger(nuevoValor) || nuevoValor < 0) {
      window.alert('Ingresá un número entero mayor o igual a 0.')
      return
    }
    if (nuevoValor === fila.remainingCredits) return // nada que confirmar

    const confirmado = window.confirm(`¿Confirmás modificar los créditos de ${fila.disciplina} a ${nuevoValor}?`)
    if (!confirmado) return

    setProcesando(fila.disciplina)
    try {
      await fijarCreditosDisciplina(userId, fila.disciplineId, nuevoValor)
      olvidarEditado(fila.disciplineId)
      setRefrescarTick((t) => t + 1)
      onCreditosActualizados?.()
    } catch (err) {
      window.alert(err instanceof Error ? err.message : 'No se pudieron actualizar los créditos.')
    } finally {
      setProcesando(null)
    }
  }

  const handleAjustar = async (fila, delta) => {
    if (!fila.disciplineId) {
      window.alert(`No se encontró "${fila.disciplina}" en el catálogo de Disciplinas -- revisalo en Configuración.`)
      return
    }
    if (!userId) {
      window.alert('Este socio todavía no tiene cuenta en la app -- no se pueden editar créditos acá todavía.')
      return
    }

    setProcesando(fila.disciplina)
    try {
      await ajustarCreditoDisciplina(userId, fila.disciplineId, delta)
      // El +1/-1 va sobre el saldo real: el input vuelve a mostrarlo (como antes).
      olvidarEditado(fila.disciplineId)
      setRefrescarTick((t) => t + 1)
      onCreditosActualizados?.()
    } catch (err) {
      window.alert(err instanceof Error ? err.message : 'No se pudo ajustar el crédito.')
    } finally {
      setProcesando(null)
    }
  }

  // Disciplinas de créditos del catálogo real que el socio NO tiene activas
  // hoy -- las candidatas para "+ Agregar disciplina". Las que ya están en
  // `filas` quedan afuera a propósito: para esas ya existe "Fijar en" (no
  // tiene sentido duplicar el mismo flujo dos veces en la misma sección).
  const disciplinasDisponibles = disciplinasActivas.filter(
    (d) => d.kind === 'credits' && !filas.some((f) => f.disciplineId === d.id),
  )

  const handleAgregarDisciplina = async () => {
    if (!disciplinaNuevaId) return
    if (!userId) {
      window.alert('Este socio todavía no tiene cuenta en la app -- no se pueden editar créditos acá todavía.')
      return
    }

    const texto = cantidadNueva.trim()
    const cantidad = Number(texto)
    if (texto === '' || !Number.isInteger(cantidad) || cantidad <= 0) {
      window.alert('Ingresá un número entero mayor a 0.')
      return
    }

    setGuardandoNueva(true)
    try {
      // Mismo RPC de siempre (admin_fijar_creditos_disciplina) -- ya
      // resuelve sola la fecha del plan vigente del socio (o now()+30 días
      // si no tiene nada activo todavía), sin que haga falta pasarle ni
      // calcular ninguna fecha acá.
      await fijarCreditosDisciplina(userId, disciplinaNuevaId, cantidad)
      setRefrescarTick((t) => t + 1)
      onCreditosActualizados?.()
      setAgregando(false)
      setDisciplinaNuevaId('')
      setCantidadNueva('')
    } catch (err) {
      window.alert(err instanceof Error ? err.message : 'No se pudo agregar la disciplina.')
    } finally {
      setGuardandoNueva(false)
    }
  }

  const handleAgregarAparatos = async () => {
    if (!userId) {
      window.alert('Este socio todavía no tiene cuenta en la app -- no se pueden editar créditos acá todavía.')
      return
    }
    const confirmado = window.confirm(`¿Confirmás agregarle Aparatos a ${socio.nombre} ${socio.apellido}?`)
    if (!confirmado) return

    setGuardandoAparatos(true)
    try {
      // Mismo RPC-chico-y-separado de siempre (admin_agregar_aparatos_socio)
      // -- resuelve sola la fecha (la del plan vigente del socio, o
      // now()+30 días si no tiene nada activo todavía), sin que este
      // componente tenga que calcular ni pasar ninguna fecha.
      await agregarAparatosSocio(userId)
      setAparatosAgregado(true)
      // Tanda PSC -- se vuelve a leer, así aparece "Vencimiento del plan" con
      // el lápiz en el mismo modal (antes había que cerrar y volver a abrir
      // para llevar la fecha a la que pagó según la ficha).
      setRefrescarTick((t) => t + 1)
      onCreditosActualizados?.()
    } catch (err) {
      window.alert(err instanceof Error ? err.message : 'No se pudo agregar Aparatos.')
    } finally {
      setGuardandoAparatos(false)
    }
  }

  const handleAbrirEditorFecha = (fechaActual) => {
    setNuevaFechaPlan(aFechaInput(fechaActual))
    setEditandoFecha(true)
  }

  const handleGuardarFecha = async () => {
    if (!userId) {
      window.alert('Este socio todavía no tiene cuenta en la app -- no se puede editar la fecha acá todavía.')
      return
    }
    if (!nuevaFechaPlan) {
      window.alert('Elegí una fecha.')
      return
    }
    // Mismos topes y mismos textos que admin_editar_fecha_vencimiento_socio
    // (el RPC es la guarda real; esto evita el viaje cuando la fecha se tipeó
    // a mano, que el min/max del <input> no frena).
    const hoy = ahoraEnArgentina().fecha
    if (nuevaFechaPlan < hoy) {
      window.alert(`No se puede poner un vencimiento anterior a hoy (${formatFecha(hoy)}).`)
      return
    }
    if (nuevaFechaPlan > fechaMasUnAnio(hoy)) {
      window.alert(`El vencimiento no puede pasar de un año desde hoy (${formatFecha(fechaMasUnAnio(hoy))}). Revisá la fecha.`)
      return
    }

    const confirmado = window.confirm(
      `¿Confirmás cambiar el vencimiento de TODO el plan de ${socio.nombre} ${socio.apellido} a ${formatFecha(nuevaFechaPlan)}? Esto afecta a todas sus disciplinas activas por igual.`,
    )
    if (!confirmado) return

    setGuardandoFecha(true)
    try {
      // admin_editar_fecha_vencimiento_socio -- RPC chico y separado, NO
      // toca remaining_credits de ninguna disciplina, solo mueve expires_at
      // de las filas ya activas. No reemplaza a "Cobrar": si el socio no
      // tiene nada activo, esta sección ni siquiera se ofrece (ver
      // fechaPlanActual/tienePlanActivo más abajo).
      await editarFechaVencimientoSocio(userId, nuevaFechaPlan)
      setEditandoFecha(false)
      setRefrescarTick((t) => t + 1)
      onCreditosActualizados?.()
    } catch (err) {
      window.alert(err instanceof Error ? err.message : 'No se pudo editar la fecha del plan.')
    } finally {
      setGuardandoFecha(false)
    }
  }

  // CAMBIO 3 -- fecha única del plan (null = sin nada activo). Se calcula
  // acá, no dentro del guard de abajo, porque también decide si mostrar
  // "Vencimiento del plan" en absoluto.
  const fechaPlan = fechaPlanActual(socio, filas, fechaAparatosReal)
  const tienePlanActivo = fechaPlan !== null
  // Rango que acepta el RPC: de hoy (en Argentina) a hoy + 1 año.
  const hoyArgentina = ahoraEnArgentina().fecha
  const topeFechaPlan = fechaMasUnAnio(hoyArgentina)

  // Tanda PSC (parte 1) -- lo que quedó sin confirmar. Lo que se está
  // guardando en este momento no cuenta como "sin confirmar" (va aparte, como
  // "se está guardando"). Con la sección en error no se ve ninguna fila para
  // corregir: no se frena nada (si no, el modal quedaría sin poder cerrarse).
  const nombreDisciplinaNueva = disciplinasActivas.find((d) => d.id === disciplinaNuevaId)?.name ?? ''
  const guardandoAhora =
    procesando ??
    (guardandoNueva ? nombreDisciplinaNueva || 'la disciplina nueva' : null) ??
    (guardandoFecha ? 'el vencimiento del plan' : null) ??
    (guardandoAparatos ? 'Aparatos' : null)
  const pendientes = error
    ? []
    : creditosSinConfirmar({
        filas: filas.filter((fila) => fila.disciplina !== procesando),
        editados,
        agregar: agregando && !guardandoNueva ? { disciplina: nombreDisciplinaNueva, cantidad: cantidadNueva } : null,
        fecha: tienePlanActivo && editandoFecha && !guardandoFecha ? { nueva: nuevaFechaPlan, actual: aFechaInput(fechaPlan) } : null,
        guardando: guardandoAhora,
      })
  // Se avisa por texto (no por el array, que es nuevo en cada render) para no
  // avisar de más.
  const firmaPendientes = JSON.stringify(pendientes)
  useEffect(() => {
    onPendientesChange?.(JSON.parse(firmaPendientes))
  }, [firmaPendientes, onPendientesChange])
  const claveMarcada = new Set(marcarPendientes ? pendientes.map((p) => p.clave) : [])
  const bordeFila = (clave, normal) => (claveMarcada.has(clave) ? 'border-red-500/70 ring-1 ring-red-500/40' : normal)

  // Antes esto era un chequeo síncrono sobre socios.plan (se sabía sin
  // esperar ninguna respuesta de red) -- ahora "¿hay algo que mostrar?"
  // depende de la carga real, así que solo se puede decidir DESPUÉS de
  // que termine (mientras carga, se muestra igual el spinner de abajo).
  // Sin nada que mostrar, sin error, sin ninguna disciplina para agregar,
  // sin poder agregar Aparatos (ya vigente, o sin userId real) Y sin ningún
  // plan activo que editar la fecha, la sección entera desaparece -- si hay
  // algo para agregar/editar, se muestra igual (aunque `filas` esté vacío)
  // para que esos botones sigan disponibles en un socio sin nada activo
  // todavía.
  if (
    !cargando &&
    !error &&
    filas.length === 0 &&
    disciplinasDisponibles.length === 0 &&
    !puedeAgregarAparatos &&
    !tienePlanActivo &&
    !buscandoCuenta
  )
    return null

  return (
    <div className="flex flex-col gap-3 rounded-lg border border-white/10 bg-greenfit-dark/40 p-4 sm:col-span-2">
      <h3 className="text-sm font-semibold text-white">Créditos</h3>

      {buscandoCuenta && (
        <div
          role="status"
          data-testid="cuenta-en-creacion"
          className={`flex flex-col gap-2 rounded-lg border p-3 text-sm sm:flex-row sm:items-center sm:justify-between ${
            cuentaAgotada ? 'border-red-500/30 bg-red-500/5 text-red-300' : 'border-amber-400/30 bg-amber-400/5 text-amber-200'
          }`}
        >
          <p className="flex items-start gap-2">
            {!cuentaAgotada && <Loader2 className="mt-0.5 h-4 w-4 shrink-0 animate-spin" />}
            {cuentaAgotada ? TEXTO_CUENTA_NO_CREADA : TEXTO_CUENTA_EN_CREACION}
          </p>
          <button
            type="button"
            onClick={() => setIntentoCuenta((n) => n + 1)}
            className="flex min-h-[44px] shrink-0 items-center justify-center gap-2 rounded-lg border border-white/15 px-3 py-1.5 text-xs font-medium hover:bg-white/5"
          >
            <RefreshCw className="h-3.5 w-3.5" />
            Reintentar
          </button>
        </div>
      )}

      {cargando ? (
        <div className="flex items-center gap-2 py-2 text-sm text-gray-400">
          <Loader2 className="h-4 w-4 animate-spin" /> Cargando créditos...
        </div>
      ) : error ? (
        <p className="text-sm text-red-400">{error}</p>
      ) : (
        <div className="flex flex-col gap-3">
          {/* CAMBIO 3 -- "Vencimiento del plan": SOLO si el socio tiene algo
              activo (mismo criterio que "+ Agregar disciplina"/"+ Agregar
              Aparatos" ya usan para ausencia de UI). Editar acá mueve la
              fecha de TODAS las disciplinas activas a la vez -- no
              reemplaza a "Cobrar" (que además ajusta cantidades). */}
          {tienePlanActivo &&
            (editandoFecha ? (
              <div
                data-testid="editor-fecha-plan"
                className={`flex flex-wrap items-center gap-2 rounded-lg border border-dashed bg-greenfit-card px-3 py-2.5 ${bordeFila('fecha', 'border-white/15')}`}
              >
                <span className="text-sm text-gray-300">Nuevo vencimiento:</span>
                <input
                  type="date"
                  value={nuevaFechaPlan}
                  min={hoyArgentina}
                  max={topeFechaPlan}
                  onChange={(e) => setNuevaFechaPlan(e.target.value)}
                  onKeyDown={alPresionarEnter(handleGuardarFecha)}
                  disabled={guardandoFecha}
                  aria-label="Nueva fecha de vencimiento del plan"
                  className="rounded-md border border-white/10 bg-greenfit-dark px-2 py-1.5 text-sm text-white outline-none focus:border-greenfit-primary disabled:opacity-50"
                />
                <button
                  type="button"
                  onClick={handleGuardarFecha}
                  disabled={guardandoFecha || !nuevaFechaPlan}
                  className="flex h-9 shrink-0 items-center justify-center rounded-md bg-greenfit-primary/15 px-3 text-xs font-semibold text-greenfit-primary transition-colors hover:bg-greenfit-primary/25 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  {/* "Guardar fecha", no "Guardar" a secas -- con filas de
                      crédito visibles a la vez, cada una ya tiene su propio
                      botón "Guardar" (fijar cantidad); un texto distinto
                      evita la ambigüedad tanto para el admin como para
                      cualquier query por texto/rol. */}
                  {guardandoFecha ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : 'Guardar fecha'}
                </button>
                <button
                  type="button"
                  onClick={() => setEditandoFecha(false)}
                  disabled={guardandoFecha}
                  className="text-xs font-medium text-gray-400 underline transition-colors hover:text-white disabled:opacity-50"
                >
                  Cancelar
                </button>
              </div>
            ) : (
              <div className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-white/5 bg-greenfit-card px-3 py-2.5">
                <p className="text-sm text-gray-300">
                  {/* Dos <span> separados (no texto+span inline) -- para que
                      getByText en los tests pueda matchear cada uno por
                      separado sin que el textContent combinado del <p>
                      (que SÍ incluye el de sus hijos) ambigüe la búsqueda. */}
                  <span>Vencimiento del plan:</span> <span className="font-semibold text-white">{formatFecha(fechaPlan)}</span>
                </p>
                <button
                  type="button"
                  title="Editar vencimiento del plan"
                  aria-label="Editar vencimiento del plan"
                  onClick={() => handleAbrirEditorFecha(fechaPlan)}
                  className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md text-gray-400 transition-colors hover:bg-white/10 hover:text-white"
                >
                  <Pencil className="h-3.5 w-3.5" />
                </button>
              </div>
            ))}

          {filas.map((fila) => {
            const enVuelo = procesando === fila.disciplina
            return (
              <div
                key={fila.disciplina}
                className={`flex flex-wrap items-center gap-3 rounded-lg border bg-greenfit-card px-3 py-2.5 ${bordeFila(`fila:${fila.disciplineId}`, 'border-white/5')}`}
              >
                <div className="min-w-[110px] flex-1">
                  <p className="text-sm font-medium text-white">{fila.disciplina}</p>
                  <p className="text-[11px] text-gray-500">
                    {fila.proximoVencimiento ? `Vence el ${formatFecha(fila.proximoVencimiento)}` : 'Sin lotes activos'}
                  </p>
                </div>

                <button
                  type="button"
                  title={`Restar 1 crédito de ${fila.disciplina}`}
                  onClick={() => handleAjustar(fila, -1)}
                  disabled={enVuelo}
                  className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md border border-white/10 text-gray-300 transition-colors hover:bg-white/10 hover:text-white disabled:opacity-50"
                >
                  <Minus className="h-3.5 w-3.5" />
                </button>

                <input
                  type="number"
                  min="0"
                  step="1"
                  value={valorDe(fila)}
                  onChange={handleChangeValor(fila.disciplineId)}
                  onKeyDown={alPresionarEnter(() => handleGuardar(fila))}
                  disabled={enVuelo}
                  aria-label={`Créditos de ${fila.disciplina}`}
                  className="w-16 rounded-md border border-white/10 bg-greenfit-dark px-2 py-1.5 text-center text-sm text-white outline-none focus:border-greenfit-primary disabled:opacity-50"
                />

                <button
                  type="button"
                  title={`Sumar 1 crédito a ${fila.disciplina}`}
                  onClick={() => handleAjustar(fila, 1)}
                  disabled={enVuelo}
                  className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md border border-white/10 text-gray-300 transition-colors hover:bg-white/10 hover:text-greenfit-primary disabled:opacity-50"
                >
                  <Plus className="h-3.5 w-3.5" />
                </button>

                <button
                  type="button"
                  onClick={() => handleGuardar(fila)}
                  disabled={enVuelo || Number(valorDe(fila)) === fila.remainingCredits}
                  className="flex h-9 shrink-0 items-center justify-center rounded-md bg-greenfit-primary/15 px-3 text-xs font-semibold text-greenfit-primary transition-colors hover:bg-greenfit-primary/25 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  {enVuelo ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : 'Guardar'}
                </button>
              </div>
            )
          })}

          {disciplinasDisponibles.length > 0 &&
            (agregando ? (
              // <div>, no <form> -- este componente vive DENTRO del <form>
              // de todo el modal de "Editar Socio" (NuevoSocioModal.jsx) --
              // un <form> anidado ahí adentro es HTML inválido (el submit
              // del botón termina sin comportamiento predecible). El botón
              // de abajo llama a handleAgregarDisciplina() directo por
              // onClick, no por onSubmit.
              <div
                data-testid="fila-agregar-disciplina"
                className={`flex flex-wrap items-center gap-3 rounded-lg border border-dashed bg-greenfit-card px-3 py-2.5 ${bordeFila('agregar', 'border-white/15')}`}
              >
                <select
                  value={disciplinaNuevaId}
                  onChange={(e) => setDisciplinaNuevaId(e.target.value)}
                  disabled={guardandoNueva}
                  aria-label="Disciplina a agregar"
                  className="min-w-[140px] flex-1 rounded-md border border-white/10 bg-greenfit-dark px-2 py-1.5 text-sm text-white outline-none focus:border-greenfit-primary disabled:opacity-50"
                >
                  <option value="">Elegí una disciplina...</option>
                  {disciplinasDisponibles.map((d) => (
                    <option key={d.id} value={d.id}>
                      {d.name}
                    </option>
                  ))}
                </select>

                <input
                  type="number"
                  min="1"
                  step="1"
                  placeholder="Créditos"
                  value={cantidadNueva}
                  onChange={(e) => setCantidadNueva(e.target.value)}
                  onKeyDown={alPresionarEnter(handleAgregarDisciplina)}
                  disabled={guardandoNueva}
                  aria-label="Créditos a agregar"
                  className="w-20 rounded-md border border-white/10 bg-greenfit-dark px-2 py-1.5 text-center text-sm text-white outline-none focus:border-greenfit-primary disabled:opacity-50"
                />

                <button
                  type="button"
                  onClick={handleAgregarDisciplina}
                  disabled={guardandoNueva || !disciplinaNuevaId}
                  className="flex h-9 shrink-0 items-center justify-center rounded-md bg-greenfit-primary/15 px-3 text-xs font-semibold text-greenfit-primary transition-colors hover:bg-greenfit-primary/25 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  {guardandoNueva ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : 'Agregar'}
                </button>

                <button
                  type="button"
                  onClick={() => {
                    setAgregando(false)
                    setDisciplinaNuevaId('')
                    setCantidadNueva('')
                  }}
                  disabled={guardandoNueva}
                  className="text-xs font-medium text-gray-400 underline transition-colors hover:text-white disabled:opacity-50"
                >
                  Cancelar
                </button>
              </div>
            ) : (
              <button
                type="button"
                onClick={() => setAgregando(true)}
                className="flex h-9 items-center justify-center gap-1.5 self-start rounded-md border border-dashed border-white/20 px-3 text-xs font-semibold text-gray-300 transition-colors hover:border-greenfit-primary hover:text-greenfit-primary"
              >
                <Plus className="h-3.5 w-3.5" />
                Agregar disciplina
              </button>
            ))}

          {/* CAMBIO 5 -- sin cantidad, solo confirmar (Aparatos no tiene
              créditos que contar). Visible SOLO si Aparatos no está vigente
              hoy (si ya lo está, no hay nada que "agregar" -- para cambiarle
              la fecha existe "Registrar Pago"/"Cobrar", no este atajo) Y hay
              un userId real resuelto (sin cuenta PWA, el botón siempre
              fallaría -- mismo criterio de "ausencia de UI" que el resto). */}
          {puedeAgregarAparatos && (
            <button
              type="button"
              onClick={handleAgregarAparatos}
              disabled={guardandoAparatos}
              className="flex h-9 items-center justify-center gap-1.5 self-start rounded-md border border-dashed border-white/20 px-3 text-xs font-semibold text-gray-300 transition-colors hover:border-greenfit-primary hover:text-greenfit-primary disabled:cursor-not-allowed disabled:opacity-50"
            >
              {guardandoAparatos ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Plus className="h-3.5 w-3.5" />}
              Agregar Aparatos
            </button>
          )}
        </div>
      )}
    </div>
  )
}

export default CreditosEditablesSocio
