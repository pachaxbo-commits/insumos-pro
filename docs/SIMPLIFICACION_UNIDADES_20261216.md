# Simplificación de unidades: auditoría y resultado

Se conserva PR #34 (`f59db03fe47d76bddc2fc0d0c13d7dd3bde1b313`) y se amplía únicamente la rama de PR #35, dependiente de #34. Durante la implementación no hubo escrituras, migraciones ni despliegues en Production. El cierre posterior obtuvo exclusivamente un baseline de lectura, documentado en `docs/PUBLICACION_CONTROLADA_PR34_PR35.md`. El inventario real de PIMENTÓN en UNIDAD se toma de la indicación del usuario; QA utiliza productos sintéticos separados con base KG y UNIDAD.

## Auditoría previa

| Necesidad | Ya existía en #34/#35 | Simplificación añadida |
|---|---|---|
| Comprar por SACO y medir KG | Captura comercial separada de cantidad física, costo derivado y peso manual prioritario. | SACO/CAJA/PAQUETE/BOLSA y otras etiquetas comunes se eligen directamente; escribir otra unidad es opcional. No se repite un campo de nombre para las comunes. |
| Recordar una presentación | Había etiqueta en la compra, pero no memoria reutilizable en el flujo. | Se recuerda la etiqueta por producto al guardar; compras anteriores también alimentan sugerencias sin modificar sus registros. |
| Pedir una unidad nueva | El catálogo exigía una unidad previamente habilitada. | En el pedido interno se elige SACO o se escribe otra unidad; el sistema resuelve una opción fija aprobada o registra una etiqueta variable en segundo plano. |
| Equivalencia fija sin volver a pesar | El motor podía resolverla, pero UI y un trigger final exigían la marca de medición para confirmar Compras. | Se admite confirmar una cantidad calculada cuando el snapshot y el motor prueban la equivalencia física. `actual_base_quantity_recorded` permanece falso: no se finge un pesaje. |
| Variable con mediciones anteriores | Se conservaban mediciones por compra, sin orientación en preparación. | Se muestra la última medición compatible del mismo producto/etiqueta, con fecha y la indicación de orientación. No se rellena el peso real ni se guarda un promedio como factor. |
| Peso preparado → entrega → recibo | El RPC ya hereda el peso preparado cuando no se modifica en Entrega. | Se reutiliza sin reescribir el flujo. QA comprueba una sola medición y un solo descuento. |
| Inventario UNIDAD y peso KG | #35 separaba el peso documental del saldo. | Se puede guardar SACO con KG documentales aun sin conocer el conteo físico; el stock queda pendiente, no se inventa un saldo KG. |

## Respuestas para Mica

1. **Pasos eliminados:** salir a Productos/Parametrización para registrar una etiqueta comercial, repetir el nombre de SACO en otro campo, volver a escribir un peso fijo aprobado para confirmar Compras y repetir en Entrega el peso ya preparado.
2. **Compra por SACO:** producto → SACO → cantidad 2 → Bs 225 por SACO → 45 KG recibidos, si la base de inventario es masa. Se guardan 2 SACOS, Bs 450 y 45 KG separados; costo Bs 10/KG. Se conserva la confirmación normal de ingreso; no se añade otra.
3. **Venta de 1 SACO:** elegir SACO en el pedido. Si existe presentación fija aprobada, se usa su snapshot. Si es variable, se registra 1 SACO y queda pendiente su cantidad física real.
4. **Cuánto descontar:** la presentación fija válida o la medición de esta preparación determina la cantidad física. Ejemplo variable: compra anterior orienta 22,5 KG/SACO; preparar realmente 21 KG descuenta 21 KG, una vez. Pedido y recibo siguen mostrando 1 SACO.
5. **Sin peso conocido:** se pide únicamente la cantidad física necesaria. La orientación de una compra anterior no habilita el descuento ni sustituye una medición. Entrega reutiliza lo preparado salvo modificación explícita.
6. **PIMENTÓN con inventario UNIDAD:** conserva su saldo y FIFO en UNIDAD. Puede guardarse la compra de 2 SACOS y documentar 45 KG, pero si no se conoce cuántas UNIDADES ingresan, no se confirma stock. Tampoco puede venderse 1 SACO descontando KG de ese saldo. Puede seguir comprando/vendiendo en UNIDADES y documentar peso separado. No hay un saldo KG nuevo.
7. **Qué cambió respecto de lo aprobado:** #34 no cambió de SHA. En #35 se mantienen precios manuales, historia, simulador, referencias, Provisión, Excel y rectificaciones. Se añaden memoria de etiquetas, resolución inline en pedidos, orientación de compras anteriores y confirmación de equivalencias fijas sin fingir pesaje. La captura documental puede quedar pendiente de conteo físico.
8. **QA:** cinco escenarios completos por RPC en el esquema real local; recorrido autenticado Compra→Pedido y lectura de preparación; cinco anchuras, Excel y regresiones de recibos/Provisión/FIFO. Véase evidencia en `docs/qa-simplificacion-20261216/` y runners `qa-commercial-memory*.mjs`.
9. **Pendiente por seguridad:** coexistencia de lotes KG y UNIDAD en el mismo producto. La arquitectura actual no los separa; se entrega la propuesta técnica mínima aparte, sin aplicarla.

## Decisiones internas y protecciones

- Una etiqueta recordada pertenece a una dimensión técnica no física `comercial`. No contiene factor hacia KG, UNIDAD ni ARROBA. El valor identitario exigido por el esquema de unidades no se utiliza como equivalencia física; el motor existente resuelve el pedido variable como medición diferida, sin factor físico.
- Las etiquetas generadas no pueden renombrarse ni convertirse en una equivalencia física global; un trigger protege su identidad y factor. Las presentaciones fijas aprobadas siguen administrándose por producto.
- Las opciones se vinculan por producto/contexto. No se duplican productos ni se crea una tarifa comercial. Unidades o presentaciones deshabilitadas no se reactivan automáticamente.
- Al elegir por primera vez una etiqueta variable para un producto cuya base ya es masa canónica, se activa internamente `controls_actual_weight` para reutilizar el camino existente de medición diferida. El registro es auditado. No se cambia ninguna unidad de inventario ni snapshot histórico.
- La selección de una unidad nueva es local al formulario. La etiqueta y la habilitación se consolidan únicamente en la transacción de un pedido guardado; cancelar o fallar el guardado no deja cambios permanentes. Véase `docs/CIERRE_PR35_MEMORIA_ATOMICA.md`.
- Una equivalencia fija existente tiene prioridad al resolver la etiqueta. Una observación histórica no crea ni edita una presentación fija.
- La confirmación calculada exige snapshot coherente, unidad física activa, factor aprobado y compatibilidad del motor. Una etiqueta comercial nunca puede configurarse como base de inventario; hay validación en servidor y se oculta de esos selectores físicos.
- El peso documental no alimenta FIFO ni una disponibilidad secundaria. Se conserva en pantalla, auditoría y Excel.
- La memoria de compras es de lectura, sin costos ni precios. Usa la proyección operativa autorizada. Reparto no recibe este historial; solo ve el peso de preparación ya permitido en Entrega.
- No se alteran CUARTILLA, equivalencias existentes, precios maestros ni recibos emitidos. No hay backfill ni regularización de `legacy_dump`.

## Pruebas de uso y resultados

| Escenario | Resultado comprobado por RPC |
|---|---|
| TOMATE, 2 CAJAS de 22,5 KG; venta 1 CAJA | Ingreso 45 KG calculados, sin marca de pesaje. Entrega 22,5 KG, saldo 22,5 KG. Recibo conserva 1 CAJA; no pide nueva medición. |
| Producto base KG, 2 SACOS y 45 KG; venta 1 SACO | Se recuerda SACO. Preparar 21 KG los conserva en Entrega/Recibo y deja 24 KG. Reconfirmar no duplica el descuento. |
| Producto base UNIDAD | Compra 5 UNIDADES con 2 LIBRAS documentales; entrega 2 UNIDADES, saldo 3. Otra compra de SACOS con 45 KG documentales queda pendiente de conteo sin cambiar ese saldo. |
| PAPA, 2 ARROBAS | Ingreso 22,5 KG; venta 1 ARROBA y luego 2 KG; saldo 9,25 KG. Unidad comercial conservada. |
| SACOS de pesos distintos | La segunda compra conserva su medición propia. La etiqueta continúa sin equivalencia fija y el próximo pedido requiere peso real. Otra prueba añade una presentación fija de SACO mediante aprobación sintética explícita: la nueva opción tiene prioridad, descuenta 22,5 KG y no cambia el recibo variable anterior. |

También se verifican idempotencia de etiquetas y confirmaciones, exclusión de unidades deshabilitadas, rechazo anónimo, precios maestros intactos y hashes idénticos de productos/unidades/lotes/recibos previos tras los ensayos con rollback. Las capturas finales esperan formularios/tablas cargados y comprueban HTTP 200; la matriz se revisa en su vista Tabla, disponible también en móvil. Los datos persistidos de UI son exclusivamente sintéticos en Supabase local.

TypeScript, lint, build y las pruebas de compatibilidad, referencias y Provisión forman parte de la verificación final. La regresión autenticada de Recibos verifica recarga, precio anterior, simulación sin persistencia y los Excel reales de Recibos/Provisión.

La migración nueva `20261216120000_qb_commercial_unit_memory.sql` contiene las definiciones determinísticas y no ejecuta reemplazos de texto contra funciones al aplicarse. No modifica el almacenamiento de lotes/FIFO. Requiere revisión y autorización antes de cualquier aplicación productiva.

## Guía operativa breve

- **Base KG:** elegir SACO y medir lo recibido; después elegir SACO en el pedido y pesar lo preparado solo si no existe una equivalencia fija aprobada.
- **Base UNIDAD:** ingresar el conteo en UNIDADES; el peso adicional es documental. Si falta el conteo, guardar el borrador y completarlo antes de ingresar stock.
- **CAJA fija:** conservar el cálculo aprobado o escribir la medición real si difiere. No confundir la cantidad calculada con un pesaje.
- En Entrega, confirmar lo preparado; cambiar el peso únicamente si cambió lo realmente entregado.
- En Recibos, consultar cantidades comerciales, costo FIFO y “Ver cálculo”; no reingresar pesos conocidos.
