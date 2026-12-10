import { AlertTriangle, CheckCircle2 } from 'lucide-react'

// Tanda ES-1 -- aviso de la baja / reactivación en Socios.jsx. Queda en
// pantalla hasta "Entendido":
// - tipo 'error' (rojo): no se pudo dar de baja / reactivar, con el texto de
//   errorCambioEstado() o errorRevisarBaja() (utils/cambiarEstadoSocio.js);
// - tipo 'resumen': la baja canceló reservas ("Se cancelaron 2 reservas; se
//   devolvieron 2 créditos."), con lo que no se devolvió, si hubo algo.
// Sin reservas canceladas el resumen va en el toast de siempre.
function AvisoEstadoSocio({ aviso, onCerrar }) {
  if (!aviso) return null
  const esError = aviso.tipo === 'error'
  const Icono = esError ? AlertTriangle : CheckCircle2
  return (
    <div className="fixed inset-0 z-[60] flex items-center justify-center bg-black/60 p-4">
      <div
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="aviso-estado-socio-titulo"
        aria-describedby="aviso-estado-socio-mensaje"
        data-tipo={aviso.tipo}
        className={`w-full max-w-md rounded-xl bg-greenfit-card p-5 shadow-xl ring-1 ${
          esError ? 'ring-red-500/50' : 'ring-greenfit-primary/30'
        }`}
      >
        <div className="mb-3 flex items-center gap-2">
          <Icono className={`h-5 w-5 shrink-0 ${esError ? 'text-red-400' : 'text-greenfit-primary'}`} />
          <h2 id="aviso-estado-socio-titulo" className={`text-base font-semibold ${esError ? 'text-red-300' : 'text-white'}`}>
            {aviso.titulo}
          </h2>
        </div>
        <p id="aviso-estado-socio-mensaje" className={`text-sm ${esError ? 'text-red-200' : 'text-gray-200'}`}>
          {aviso.mensaje}
        </p>
        {aviso.lista && aviso.lista.items?.length > 0 && (
          <div className="mt-3 rounded-lg bg-white/5 px-3 py-2 text-sm text-amber-300">
            <p className="font-medium">{aviso.lista.titulo}</p>
            <ul className="mt-1 list-disc space-y-0.5 pl-5">
              {aviso.lista.items.map((item, i) => (
                <li key={i}>{item}</li>
              ))}
            </ul>
          </div>
        )}
        <div className="mt-5 flex justify-end">
          <button
            type="button"
            autoFocus
            onClick={onCerrar}
            className="min-h-[44px] rounded-lg bg-greenfit-primary px-5 py-2 text-sm font-semibold text-greenfit-dark transition-opacity hover:opacity-90"
          >
            Entendido
          </button>
        </div>
      </div>
    </div>
  )
}

export default AvisoEstadoSocio
