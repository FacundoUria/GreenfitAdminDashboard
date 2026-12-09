# Tanda PSC — "Pagos sin cargar en la app"

Aprobada por Facundo el 09/12/2026, con D1 a D5 tal como se recomendaron. La ES-1 (baja) queda en pausa hasta terminar PSC.

## Por qué

Auditoría del 09/12/2026 (video de Seba) y consulta `investigacion_pagos_sin_cargar_leo_enrique.sql`, ya corrida:

- **Leo Ortiz (42168782): falso positivo.** Tiene Aparatos vigente hasta el 02/01/2027, creado el 01/12 a las 20:32 AR, y `ultimo_pago = 02/12`. Lo más probable es un alta de Nuevo Socio con Fecha de Inicio futura: el alta escribe `ultimo_pago = fechaInicio`. La lista solo cuenta lotes **creados** desde el último pago, así que no lo saca.
- **Enrique Vazquez (123123123):** `plan = []` y 0 lotes. Al plan vacío solo se llega con el «Guardar» de Editar Socio en edición, que escribía `plan = lo activo en la app`. Lo que pagó no se puede recuperar. El DNI parece de prueba: preguntarle a Seba y no tocarlo.
- En Editar Socio, una fila de «Agregar disciplina» completa se perdía sin aviso con «Guardar», «Cancelar», la X o Enter.
- El cobro sin cuenta y el alta no escriben `pagos_socio` (decisión S2), así que la ficha es el único registro de lo que pagó.

## Partes

### Parte 1 — Panel: Editar Socio no se cierra con algo sin confirmar

- Función pura `src/utils/creditosSinConfirmar.js`. Casos y textos:
  - fila «Agregar» abierta con disciplina o cantidad: `CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.`
  - número de una fila distinto al saldo: `Boxeo: pusiste 8 (tiene 6) sin tocar su «Guardar». Tocá «Guardar» o volvé a 6.`
  - editor de fecha abierto con otra fecha: `Vencimiento del plan: elegiste 15/01/2027 sin «Guardar fecha». Tocá «Guardar fecha» o «Cancelar».`
  - algo guardándose: `Se está guardando CrossFit, esperá un segundo.`
- `CreditosEditablesSocio` avisa la lista con `onPendientesChange` y recibe `marcarPendientes` para poner borde rojo a esas filas.
- `NuevoSocioModal`: «Guardar» (antes de cualquier validación o escritura), «Cancelar», la X y «Editar este socio» no cierran. Aparece un recuadro rojo arriba de los botones: "No se guardó nada. En Créditos quedó algo sin confirmar: …". El recuadro se va solo cuando no queda nada pendiente.
- Enter (D1): en la fila «Agregar» hace «Agregar»; en una fila existente, su «Guardar»; en la fecha, «Guardar fecha». Nunca el «Guardar» grande.
- D2: no hay botón "Descartar todo".

### Parte 2 — Panel: «Guardar» en edición no escribe `plan`

`plan` entra en el UPDATE de `socios` solo si Seba destildó algo (`disciplinasARemover.length > 0`).

### Parte 3 — Base: `admin_socios_pendientes_de_cargar`

Se agrega una condición más (un AND, así que solo saca gente). El socio tampoco figura si cada entrada no vacía del plan de la ficha tiene, en su cuenta, un lote vigente (`expires_at > now()`) de esa disciplina cuyo día de vencimiento en Argentina sea igual o posterior a `fecha_vencimiento`.

- Los nombres se comparan sin distinguir mayúsculas ni espacios, igual que RegistrarPago. "Pase Libre" cuenta como la disciplina de membresía (Aparatos).
- D3: no se mira el saldo; un lote en 0 que cubre cuenta como cargado.
- D4: un nombre que no está en el catálogo (salvo "Pase Libre") deja al socio en el aviso.
- Plan vacío: no se puede comprobar nada, así que sigue figurando (Enrique).

Archivos (los corre Facundo, en este orden):
- `supabase_migration_tanda_psc_pendientes_cubiertos.sql`. Huella de antes, sin espacios: `8cda04917dba702ca97fcf3b917a4614`. Respaldo en `respaldo.psc_funciones`. Guarda de "solo saca": toma una foto de la lista real antes y después.
- `prueba_tanda_psc.sql`, con la cuenta de test 44537978. Deshace todo al final.
- `rollback_tanda_psc.sql`.

### Parte 4 — Panel: "Lo que pagó según la ficha"

Recuadro ámbar arriba de Créditos cuando el socio está en el aviso. Los datos salen de la fila del aviso (`pendientes.lista`), sin consultas nuevas.
- Texto: `Lo que pagó según la ficha: Aparatos · hasta el 02/01/2027` (más `· N créditos` si la ficha tiene créditos), y debajo: `Cargá eso abajo, en Créditos. Si queda con otra fecha, cambiala a 02/01/2027 con el lápiz de «Vencimiento del plan».`
- Sin plan: `La ficha no dice qué pagó (sin plan) · hasta el 07/01/2027.` y `Preguntale al socio qué pagó antes de cargar.`
- D5: si era pendiente al abrir y deja de serlo, se ve en verde: `Listo: ya no figura en «Pagos sin cargar en la app».`

## Tests

- e2e nuevos en `e2e/pagos-sin-cargar.spec.js`, con `mockPendientesDeCargar(tables)` en `e2e/support/rpcMocks.js`, que calcula la lista a partir de las tablas con el criterio de PSC:
  1. Aviso → «Cargar créditos» → recuadro → «Agregar Aparatos» → sale del aviso y aparece la línea verde.
  2. Fila sin «Agregar»: a) «Guardar» bloqueado; b) «Cancelar» y X bloqueados; c) Enter = Agregar; d) número sin su «Guardar» y fecha sin «Guardar fecha» bloquean, y al deshacerlos se puede guardar.
  3. Pendiente + «Guardar» sin tocar nada: `plan` queda igual.
  4. «Agregar Aparatos» + lápiz a la fecha de la ficha: lote y ficha con esa fecha, y sale del aviso.
  5. Lote viejo vigente que no cubre: figura, no hay «Agregar Aparatos»; al editar el vencimiento, sale.
  6. Lote vigente que cubre lo pagado (caso Leo): no aparece el cartel.
  7. Plan vacío: sigue figurando y el recuadro dice que la ficha no dice qué pagó.
- Unitarios de vitest: `creditosSinConfirmar`, `CreditosEditablesSocio` (avisa la lista, Enter), `NuevoSocioModal` (bloqueo, `plan`, recuadro).
- vitest completo, lint y e2e completo.

## Orden

1. Base: migración → prueba → (rollback solo si falla). Independiente del panel.
2. Panel: partes 1, 2 y 4 juntas. Diff resumido a Facundo; commit solo con su OK.

## Estado

- [x] Diseño aprobado (09/12/2026).
- [x] SQL armado y **corrido en producción el 09/12/2026, prueba 22/22 OK** (lo corrió Facundo; el rollback no se corrió). Antes se probó en una base local de juguete (PGlite): 22 de 22 después de migrar y 14 de 22 antes, como se esperaba; huella de después en esa base: `3d2f259f8ba55680afa0af4b142ce252`.
- [x] Panel armado (09/12/2026): vitest 771/771, e2e 143/143 (incluye los 8 de `pagos-sin-cargar.spec.js`), lint sin errores nuevos (queda el de `disciplineId` en fichaSocioPwa.js:728, que es de otra tanda).
  - Contra el código de antes, 7 de los 8 e2e nuevos fallan. El 6 prueba el criterio de la base en el mock, no el panel.
  - Agregado al armar: un número tipeado en una fila sin su «Guardar» ya no se borra cuando se guarda otra fila. «Agregar Aparatos» vuelve a leer los datos, así aparece el lápiz de la fecha sin cerrar el modal.
  - El aviso rojo dice "No se guardó nada." si se tocó «Guardar», y "No se cerró." si se tocó «Cancelar», la X o «Editar este socio».
- [x] OK de Facundo y commit en main (09/12/2026).
