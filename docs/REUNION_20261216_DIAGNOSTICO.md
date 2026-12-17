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

La edición del borrador ya permite cantidad efectiva y unidad compatible. Falta capturarlas en la fila nueva. También se comprobó que una presentación fija medida con otro peso puede conservar la referencia calculada desde el factor fijo. Se abordará separadamente, reutilizando los RPC existentes y una transacción única.

## Decisiones que requieren revisión administrativa

- Un inventario en UNIDAD conserva ese saldo. Registrar peso no autoriza convertir el stock a KG.
- Para documentar peso secundario en compras se propone un snapshot de medición por operación: valor, unidad/factor, KG normalizados, actor y fecha, sin otro saldo de stock. Debe persistirse y rectificarse por el mismo flujo auditado de la compra; su suma no constituye existencias disponibles en KG.
- Cambiar el inventario principal requiere propuesta y autorización con conteo, conciliación de movimientos, remanentes de lotes y valorización; no forma parte de estas migraciones.
- Las equivalencias reales de SACO/CAJA/legacy deben confirmarse por producto con Mica. No se deducen del nombre.

## Guía breve para Mica

1. En Provisión, usar `Pedido comercial` para cantidades de cada cliente. Consultar `Resumen físico para almacén` para faltantes y stock.
2. En Recibos, `Última venta al cliente` conserva la unidad de aquella venta. Si es distinta, no comparar los números directamente.
3. Abrir `Ver cálculo` para revisar cantidades, costo y factores. Activar `Simular sin guardar` no cambia el recibo; cerrar descarta la simulación.
4. En Parametrización, buscar producto/unidad; configurar equivalencia y tarifa son pasos distintos.
5. Un aviso sin equivalencia requiere configuración o medición válida. Nunca elegir KG solo porque el nombre comercial parezca un peso.
