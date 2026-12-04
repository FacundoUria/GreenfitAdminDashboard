// Tanda CD -- cambiarle el DNI a un socio que YA tiene cuenta en la app.
// Lo hace la Edge Function admin-cambiar-dni (solo admin): cambia el login de
// la app con la API oficial y, en una transacción, la cuenta y la ficha. Si
// algo falla, la función vuelve el login atrás y contesta qué pasó; acá solo
// se traduce esa respuesta a lo que ve Seba. Ningún error queda en silencio.
import { supabase } from '../lib/supabaseClient'

export const TEXTO_DNI_OCUPADO = 'Ese DNI ya tiene una cuenta. Avisale a Facundo.'

export const TEXTO_CAMBIO_DNI_SIN_RESPUESTA =
  'No se pudo confirmar si el DNI se cambió (sin conexión o la app no respondió). Antes de reintentar, cerrá y volvé a abrir la ficha para ver qué DNI quedó.'

export function textoConfirmarCambioDni(nombreCompleto) {
  return `Vas a cambiar el usuario de la app de ${nombreCompleto}. Va a entrar con el DNI nuevo.`
}

// Lo que ve Seba adentro del modal, hasta que aprieta "Entendido". Depende de
// lo que hizo la función (claveReiniciada), no solo de la casilla: si la
// casilla estaba tildada pero la clave no se pudo reiniciar, el socio sigue
// con su clave de siempre (y el modal muestra además el aviso).
export function textoDniCambiado({ dniViejo, dniNuevo, claveReiniciada }) {
  return claveReiniciada
    ? `✓ DNI cambiado de ${dniViejo} a ${dniNuevo}. Avisale al socio: entra con DNI ${dniNuevo} y clave ${dniNuevo}.`
    : `✓ DNI cambiado. Avisale al socio: ahora entra con DNI ${dniNuevo} y su misma clave de siempre.`
}

// Devuelve { ok: true, dniNuevo, claveReiniciada, aviso } o { ok: false, error, estado? }.
// `dniNuevo` es el que la función dice que guardó (null si no lo manda).
// Nunca lanza.
export async function cambiarDniConCuenta({ socioId, dniNuevo, reiniciarClave }) {
  let respuesta
  try {
    respuesta = await supabase.functions.invoke('admin-cambiar-dni', {
      body: { socioId, dniNuevo, reiniciarClave: reiniciarClave !== false },
    })
  } catch (err) {
    console.error('admin-cambiar-dni: no respondió', err)
    return { ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' }
  }

  const { data, error } = respuesta ?? {}
  if (!error) {
    if (data?.ok === true) {
      return {
        ok: true,
        dniNuevo: typeof data.dniNuevo === 'string' && data.dniNuevo !== '' ? data.dniNuevo : null,
        claveReiniciada: data.claveReiniciada === true,
        aviso: data.aviso ?? null,
      }
    }
    console.error('admin-cambiar-dni: respuesta inesperada', data)
    return { ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' }
  }

  // FunctionsHttpError: la función contestó con un error; el cuerpo trae el
  // mensaje para Seba. Otros (FunctionsFetchError / RelayError): no se sabe
  // si llegó a cambiar algo.
  const contexto = error.context
  if (contexto && typeof contexto.json === 'function') {
    try {
      const cuerpo = await contexto.json()
      console.error('admin-cambiar-dni: error', contexto.status, cuerpo)
      if (cuerpo && typeof cuerpo.error === 'string' && cuerpo.error) {
        return { ok: false, error: cuerpo.error, estado: cuerpo.estado ?? null }
      }
    } catch (err) {
      console.error('admin-cambiar-dni: error sin cuerpo legible', contexto.status, err)
    }
    // Sin el cuerpo de la función (se cortó a mitad de camino, límite del
    // servidor, etc.): no se sabe en qué quedó.
    return { ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' }
  }
  console.error('admin-cambiar-dni: no respondió', error)
  return { ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' }
}
