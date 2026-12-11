# Presentaciones y entrega de TOMATE

## Para mostrarle a Mica

1. En **Productos → Nuevo producto**, registra el nombre y la categoría. En **Inventario**, elige la unidad con que se cuenta el stock. Guarda y abre el producto para completar sus presentaciones y precios.
2. En **Editar producto → Presentaciones**, agrega **Caja de tomate**, escribe **CAJA** como nombre corto, indica **22,5 KG** y marca **Pedidos**. Puedes habilitar **Compras** y **Ventas** según el uso del empaque. Cada presentación se guarda por separado y puede desactivarse desde la misma lista.
3. La vista previa muestra **1 CAJA = 22,5 KG** y **2 CAJAS descontarán 45 KG al confirmar una entrega íntegra de bodega**. Puedes agregar un saco con su propia equivalencia. Si una caja o un saco se pesa en cada operación, usa la opción de **peso variable** para pedidos. Esa opción conserva las unidades comerciales y la medición diferida del flujo existente.
4. En **Precios**, registra la tarifa en Bs por CAJA. Para pedidos nuevos, QB guarda esa tarifa en la línea. Al preparar y entregar conserva la cantidad comercial. El recibo usa las cajas efectivamente entregadas, mientras el costo FIFO se calcula sobre los kilos de bodega.
5. En **Matriz operativa → Entrega**, **Confirmar entrega** mide al menos 48 px de alto en Tabla y Formulario. En Tabla aparece junto al selector de pedido. En móvil ambos tienen una fila propia.

La configuración anterior ya permitía una caja fija mediante **Parametrización → Presentaciones** y la habilitación de una unidad permitida para **Pedidos**. El editor guarda ambos pasos juntos y conserva las herramientas avanzadas. La modalidad variable del editor usa la unidad comercial existente por producto y está disponible para pedidos. Las tarifas por presentación del editor corresponden a presentaciones de cantidad fija.

## Pedido histórico de Mica

Consulta de solo lectura en Production del 11/12/2026. **QB-20261208-38756C**, cliente **02 SOS PRADO**, fecha operativa **07/12/2026**. La línea TOMATE conserva 2 CAJAS solicitadas, 2 preparadas y 2 registradas en Entrega. Inventario en KG, factor y peso real ausentes, medición diferida activa, ambos checks marcados. Versiones de pedido, preparación y entrega **1, 3 y 1**. Estado **en preparación**. Sin origen externo o plan de origen confirmado, movimientos de entrega, confirmación ni recibos. La consulta tampoco encontró una CAJA activa de 22,5 KG para pedidos de este producto.

Procedimiento después de autorización explícita y con las migraciones instaladas:

1. Verificar de nuevo la referencia, el cliente, el producto y la línea con una consulta de solo lectura. Si cambió el estado, volver a revisar el caso.
2. Configurar la presentación fija específica de TOMATE en el editor. Usar el nombre corto **CAJA** y **22,5 KG**. Si coexistirá una CAJA variable, distinguir las dos opciones en el selector de pedidos. Las líneas existentes conservan sus snapshots.
3. Con la sesión autenticada de un administrador, invocar `review_qb_standard_presentation(item_id, presentation_id)`. Revisar en la respuesta los checks, las tres versiones, el factor y las cantidades físicas. Para este estado se esperan 45 KG solicitados, preparados y registrados para la entrega.
4. Aplicar con los mismos identificadores, `p_apply = true`, la respuesta completa como `p_expected` y el motivo aprobado en `p_reason`. Usar la vista previa inspeccionada como argumento, sin generarla de nuevo al aplicar. Si las versiones o el factor cambiaron, la operación se bloquea. También se bloquea si hay peso real, origen que requiere revisión, movimientos de entrega o recibos.
5. Confirmar que quedó la auditoría `review_qb_standard_presentation` y que siguen los dos checks. La corrección guarda el nuevo snapshot sin registrar stock ni confirmar la entrega. La entrega normal registra la salida FIFO una vez. En el borrador del recibo, un administrador debe aprobar la tarifa comercial de esta línea con su motivo. El peso estándar no determina el precio.

## Evidencia de QA

- PostgreSQL 17 local, en una base separada restaurada desde el esquema de QA sin pedidos. Se aplicaron PR #31 y las tres migraciones de esta rama. El arranque desde cero del stack no llegó a PR #31 porque la migración heredada `20260725010300` exige 38 plantillas y 330 líneas no incluidas en el arranque vacío.
- `supabase/tests/qb_standard_presentation_rollback.sql` ejecutó los RPC de presentación, pedidos, preparación, entrega, reversión, FIFO, corrección histórica, tarifas y recibos. Finalizó con `DO` y `ROLLBACK`. Se comprobaron 22,5/45/67,5 KG, bloqueo sin medición para la unidad variable, ambos checks conservados, costo FIFO independiente, reintento idempotente y reversión/reconfirmación. Un cambio de tarifa de 47 a 53 Bs conservó 47 Bs en el primer pedido. El recibo del caso histórico quedó pendiente hasta aprobar 58 Bs/CAJA en el fixture.
- Chromium, con los componentes reales montados en una ruta local temporal y datos sintéticos, verificó la vista previa y el diálogo de confirmación en **390, 1280 y 1600 px**. El botón de la barra midió **348 × 48 px** en Tabla móvil y **330 × 48 px** en Formulario móvil. En laptop y escritorio midió **157 × 48 px** en ambas vistas. Se comprobó la presencia del selector en Tabla, dimensiones visibles y ausencia de desborde horizontal de la página. El diálogo se canceló en la prueba visual. Las escrituras y reversiones se probaron en la base de QA con el fixture SQL.
- [Editor móvil](presentaciones-2026-12-11/producto-movil.png) · [Tabla móvil](presentaciones-2026-12-11/entrega-tabla-390.png) · [Formulario móvil](presentaciones-2026-12-11/entrega-formulario-390.png) · [Tabla en laptop](presentaciones-2026-12-11/entrega-tabla-1280.png)

Validación de código: `npm run lint`, `npm run build`, `test:matrix`, `test:matrix-units`, `test:delivery-polish`, `test:receipt-calculations`, `test:main-flow`, `test:receipt-market`, `test:unit-compatibility`, `test:deferred-unit-weight`, `test:receipt-line-pricing`, `test:receipt-line-display` y `test:receipt-cost-basis`. El contrato de Entrega de `test:owner-observations` pasa. El conjunto completo conserva tres fallos ya presentes en el ancestro de trabajo, en la descripción de faltantes de stock, las opciones antiguas de origen y la columna histórica de costo de provisión. `npm ci` detectó dos dependencias opcionales ausentes en el lockfile de partida. Se usó `npm install --no-package-lock` para verificar sin modificarlo.

No se aplicó la corrección al pedido de Mica. La rama excluye el despliegue automático en Vercel.
