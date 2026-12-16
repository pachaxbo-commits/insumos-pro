# Reunión del 15/12/2026: diagnóstico y entrega por fases

Base revisada: main 5e383604d33ed2b0c29213a83e12beda7eff56af (PR #33). No se ejecutaron consultas ni escrituras en Production durante este trabajo.

## Fase 1: recibos, Provisión y claridad operativa

| Solicitud | Diagnóstico comprobado | Cambio |
|---|---|---|
| Precio anterior | `attachPreviousPrices` dependía de los recibos cargados y perdía la unidad comercial anterior; la pantalla lo etiquetaba con la unidad actual. | RPC de lectura busca el último emitido del mismo cliente/producto en la base completa. Divide el importe realmente cobrado entre la cantidad comercial congelada y conserva su unidad. Nunca rellena la venta nueva. |
| Referencia por ARROBA | Se usaba la unidad de tarifa para interpretar una cantidad física; se excluían tarifas por presentación. | Se divide la venta total entre la cantidad física entregada y se aplica el factor de masa validado. Una entrega de 45 KG no necesita otro pesaje para mostrar su equivalente. |
| FIFO en UNIDAD con peso | La referencia de costo admitía derivar un factor a partir del peso de la entrega aunque el costo fuera por unidades. | Costo/@ requiere unidad física de masa válida; el peso documentado por sí solo no convierte el costo por UNIDAD en costo/KG. |
| Ver cálculo | Había vista previa editable, sin explicación consultable ni simulador aislado. | Diálogo muestra origen, cantidades y ecuaciones sustituidas. Simulación local sin Server Actions ni persistencia; edición excepcional sigue usando el flujo auditado existente. |
| Provisión comercial | Las filas se agrupaban por producto/unidad física, sumando cantidades comerciales de unidades distintas. | Matriz comercial adicional por unidad, presentación y factor congelado. Los snapshots inválidos quedan separados. El resumen físico y su asignación de stock no cambian. |
| Excel e impresión | La exportación física usaba textos con unidades por celda. | Nueva hoja `Pedido comercial` con celdas numéricas y UD separada; hoja física `Provisiones` conservada. Impresión comercial en páginas de dos clientes y resumen físico separado. |
| Parametrización | Dimensiones, unidades generales y heredadas compartían protagonismo visual. | Equivalencias consultables, búsqueda, presentaciones por producto, advertencia legacy y configuración avanzada plegable. Factores leídos del catálogo, sin modificar CUARTILLA. |
| Precio de presentación | PR #32 ya separó equivalencia y tarifa. | Se mantiene ese contrato y se explica que guardar la equivalencia no obliga a fijar tarifa. |
| Legibilidad | Recibos tenía pestañas que se superponían a 390 px por la altura condicional del componente Tabs. | Altura automática explícita y cifras mayores en las tablas modificadas. Desplazamiento horizontal dentro de cada tabla. |

### Validación de esta fase

- `npx --no-install tsc --noEmit`, `npm run lint`, `npm run build`.
- Pruebas de Provisión/Excel, compatibilidad de unidades, cálculo, visualización y bases de costo de recibos.
- `node scripts/qa-meeting-rpc.mjs`: esquema Supabase real de QA posterior a PR #33; migración aplicada dos veces. Reutiliza compra, dos lotes, preparación y entrega del fixture FIFO y añade persistencia del recibo e historial de venta. Verifica aislamiento por cliente, exclusión de borradores, roles y supervisor sin sedes asignadas. Las operaciones de negocio hacen rollback.
- `node scripts/qa-meeting-ui.mjs`: sesión sintética autenticada; recarga, simulación sin cambios en hashes de recibo/líneas ni sumas de stock/lotes; seis páginas a 390/768/1024/1280/1600 px y descargas reales de Excel. Evidencia en `docs/qa-reunion-20261216/`.
- No se modifican fórmulas globales, costos FIFO definitivos, tarifas, recibos emitidos ni unidades históricas al consultar.

## Fase 2: captura física de Compras

La edición del borrador ya permitía cantidad efectiva y unidad compatible. Se añade esa captura en la fila nueva mediante `create_qb_measured_warehouse_purchase_draft`, que llama los RPC existentes de creación y edición dentro de una transacción. Una medición incompatible rechaza toda la creación.

Se comprobó y corrigió que una presentación fija medida con otro peso conservaba la referencia del factor fijo. Ahora el valor medido tiene prioridad al calcular la referencia automática; el total comercial y las referencias manuales se conservan. La estimación se muestra separada y no se guarda como un pesaje automático.

Para inventario en UNIDAD se puede documentar peso adicional al crear: valor, unidad, factor, KG normalizados, actor y fecha quedan en el snapshot y en auditoría. El peso es documental, se conserva al editar el costo y al confirmar, y nunca alimenta otro saldo ni el costo FIFO por masa. La pantalla y Excel identifican el peso original; no se añade un editor libre para cambiar ese snapshot después.

La migración `20261216110000_qb_purchase_measured_capture.sql` contiene las definiciones completas y determinísticas de edición y rectificación: mantiene firmas y controles y cambia la prioridad del cálculo medido; también amplía la evidencia de unidad/valor/factor en auditoría. No utiliza reemplazos de texto al ejecutarse. Las cantidades se normalizan a seis decimales y las referencias a ocho, igual que PostgreSQL. El runner compara 158 definiciones/ACL ajenas, los contratos y permisos originales de Compras y los conteos/saldos QA antes/después: permanecen idénticos.

## Decisiones que requieren revisión administrativa

- Un inventario en UNIDAD conserva ese saldo. Registrar peso no autoriza convertir el stock a KG.
- El peso adicional implementado es un snapshot documental de la operación original. Su suma no constituye existencias disponibles en KG. Corregir ese peso original en un registro existente requiere diseñar la rectificación de ese dato con motivo y auditoría; no se permite sobrescribirlo desde el editor normal.
- Cambiar el inventario principal requiere propuesta y autorización con conteo, conciliación de movimientos, remanentes de lotes y valorización; no forma parte de estas migraciones.
- Las equivalencias reales de SACO/CAJA/legacy deben confirmarse por producto con Mica. No se deducen del nombre.

## Guía breve para Mica

1. En Provisión, usar `Pedido comercial` para cantidades de cada cliente. Consultar `Resumen físico para almacén` para faltantes y stock.
2. En Recibos, `Última venta al cliente` conserva la unidad de aquella venta. Si es distinta, no comparar los números directamente.
3. Abrir `Ver cálculo` para revisar cantidades, costo y factores. Activar `Simular sin guardar` no cambia el recibo; cerrar descarta la simulación.
4. En Parametrización, buscar producto/unidad; configurar equivalencia y tarifa son pasos distintos.
5. Un aviso sin equivalencia requiere configuración o medición válida. Nunca elegir KG solo porque el nombre comercial parezca un peso.

## Ejemplos verificados

- SACO: 2 × Bs 225 = Bs 450; 45 KG medidos → Bs 10/KG y Bs 112,50/ARROBA.
- CAJA: 2 × 22,5 KG propone 45 KG. Si se miden 44,6 KG y se pagan 2 × Bs 270 = Bs 540, el costo es Bs 12,10762332/KG y la referencia Bs 136,21076233/ARROBA. El precio manual de Bs 148 permanece al cambiar el costo comercial. En una rectificación explícita QA a 44 KG y Bs 600, volver al cálculo automático da Bs 153,40909091/ARROBA; el snapshot anterior de Bs 148 permanece en auditoría.
- Inventario UNIDAD: 5 UNIDADES, 2 LIBRAS documentadas = 0,907184 KG documentales. Confirmar ingresa 5 UNIDADES; no ingresa 0,907184 KG a ese saldo.
- Inventario KG: 5 unidades comerciales sin factor universal y 2 LIBRAS realmente recibidas → 0,907184 KG físicos para esta compra. Se calcula el costo por masa únicamente porque la base de inventario y de costo es KG.
- FIFO real: compras de 2 KG a Bs 10 y 3 KG a Bs 14 → costo total Bs 62 y promedio consumido Bs 12,40/KG. Pedido, preparación, entrega, recibo guardado y emisión ejecutados por RPC. Con factor 10%: venta Bs 68,20 y utilidad Bs 6,20. La referencia de costo es Bs 139,50/ARROBA.
- Última venta: Bs 480 cobrados por 2 CAJAS en un recibo emitido → Bs 240/CAJA para ese cliente/producto, aunque el recibo nuevo use KG. Un borrador posterior y la venta de otro cliente no reemplazan esta referencia.

## Cobertura de los 15 casos solicitados

| Caso | Evidencia |
|---|---|
| 1 SACO con KG | RPC completo de creación medida, persistencia, confirmación y lote valorizado. |
| 2 UNIDAD y peso separado | RPC + UI autenticada + recarga + Excel + confirmación de 5 UNIDADES. |
| 3 CAJA fija 22,5 KG | Motor de referencia y UI; estimación 45 y medición 44,6. |
| 4 ARROBA 11,25 KG | Pruebas del motor y compatibilidad de snapshot: 2 ARROBAS = 22,5 KG. |
| 5 Cinco unidades / dos LIBRAS | RPC con inventario KG y UI con inventario UNIDAD; conceptos separados. |
| 6 Estimación y medición manual | UI comprueba prioridad del peso medido y conservación al cambiar costo. |
| 7 FIFO de costos distintos | `qb_measured_fifo_receipt_rollback.sql`: compra→stock→pedido→preparación→entrega→recibo→emisión, 2 KG a Bs 10 + 3 KG a Bs 14. |
| 8 Precio anterior | SQL de historial con mismo cliente/producto, unidad CAJA, cliente distinto, borrador excluido y roles. |
| 9 Simulación sin guardar | Hashes de recibo y líneas y sumas de stock/lotes idénticos antes/después. |
| 10 Provisión varios clientes | Prueba de modelo/Excel: 2 + 3 KG = 5 KG, celdas numéricas. |
| 11 Unidades distintas | Filas KG/LIBRA separadas; CAJAS con factores históricos 22,5 y 20 separadas. |
| 12 Histórico pendiente | Compatibilidad rechaza snapshots corruptos; Provisión separa los inválidos y no inventa cantidades físicas. |
| 13 Reversión/reconfirmación | `qa-meeting-regressions.mjs`: ocho comprobaciones de compensación, permisos, rollback atómico, historial protegido e idempotencia. |
| 14 Excel e impresión | Descargas autenticadas de Provisión, recibo interno y Compras; hojas y celdas verificadas. Impresión conserva su CSS y páginas comerciales separadas; no se realizó prueba en impresora física. |
| 15 Responsive | Seis páginas a 390/768/1024/1280/1600; compras medidas en las cinco anchuras, sin desborde del documento. |

También se verifican rechazo de actualización obsoleta y rechazo atómico de KG para inventario UNIDAD, conservación de precios manuales, normalización decimal y error de red antes de guardar sin perder la fila. Los ensayos de negocio SQL hacen rollback; los datos UI son sintéticos y están exclusivamente en QA local.

## Pendientes reales

- Confirmar con Mica las equivalencias reales de cada presentación variable y de las unidades `legacy_dump`. No se regularizó ninguna unidad ni compra histórica.
- Cambiar el inventario principal de UNIDAD a KG requiere revisión y autorización independiente. Los lotes actuales no guardan un `base_unit_id` propio; hay que reconstruir y conciliar su base de unidad antes de plantear una migración física, sin reetiquetar saldos ni consumos existentes.
- El peso adicional de una compra es una observación de esa operación, no prueba del peso de futuras entregas ni de cada unidad del lote. No se prorratea silenciosamente hacia pedidos o FIFO.
- Queda fuera de esta implementación el editor auditado para corregir el peso documental original de una compra ya existente. Hasta definirlo, ese campo se consulta y conserva, sin edición libre.
- No se probó una impresora física ni una desconexión que ocurra después del commit del servidor. En una respuesta de red incierta la UI conserva los datos y pide revisar los borradores antes de reintentar; no afirma que la compra no se haya guardado.
- Publicación, merge y ejecución de las dos migraciones en Production pendientes de autorización. No se consultó ni alteró Production durante esta entrega.

### Orden de revisión

PR #34 sobre main: Recibos, Provisión, Parametrización y legibilidad; migración de historial de venta. PR dependiente de Compras sobre la rama de #34: captura medida, peso documental y migración determinística. Revisar en ese orden; no aplicar SQL ni fusionar sin aprobación.
