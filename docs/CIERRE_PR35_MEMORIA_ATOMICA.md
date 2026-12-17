# Cierre de revisión: memoria comercial al guardar

El efecto secundario señalado existía en `f644dd1`: seleccionar una etiqueta llamaba al RPC de registro y podía activar `controls_actual_weight` aunque se cerrara el formulario. Se corrigió exclusivamente en la rama de PR #35, sin modificar #34.

La selección ahora es síncrona y local al formulario. Su identificador provisional `commercial:ETIQUETA` no representa una unidad persistida. No ejecuta Server Actions ni RPCs. Una presentación existente sigue usando su UUID y el camino habitual. Cerrar, abandonar o recargar no modifica productos, unidades, permisos, auditoría ni inventario por esa selección.

El guardado pasa por `save_qb_internal_order_commercial`, que resuelve etiquetas dentro de la misma transacción del escritor existente. Delega creación, edición y edición posterior a Preparación a sus RPC originales, conservando autorización, versiones, auditoría e idempotencia. Los errores revierten también la memoria y la habilitación de peso; cuando creación devuelve un código de validación sin excepción, un subbloque revierte esos cambios y devuelve el resultado original. Los bloqueos por producto/etiqueta tienen orden estable en pedidos con varios productos.

La nueva migración `20261216130000_qb_order_commercial_memory_atomic.sql` retira el permiso de ejecución directa de `ensure_qb_order_commercial_unit` a authenticated/public/anon. Permanece como pieza interna del guardado. No se modificó ninguna migración anterior, ni se cambia la semántica física de etiquetas, presentaciones o lotes.

## Evidencia

| Caso | Resultado |
|---|---|
| Seleccionar SACO y cerrar | QA autenticada compara el producto completo, mappings y auditoría antes/después: idénticos. Recargar no conserva la selección. |
| Seleccionar y guardar | Se conserva 1 SACO en el pedido, se habilita la medición diferida cuando hace falta y no se mueve stock. |
| Presentación fija | CAJA aprobada conserva factor 22,5, unidad y configuración. Compra fija confirma sin volver a pesar. |
| Dos usuarios | Administrador y supervisor guardan concurrentemente dos pedidos: un único mapping SACO y el mismo UUID en ambos. Seleccionar localmente no requiere coordinación. |
| Error de red | Se bloquea el POST antes de llegar al servidor: producto/mappings/auditoría intactos, formulario conserva cantidad y etiqueta. Reintento guarda. Repetir RPC después de una respuesta perdida devuelve `already_created` sin duplicados. |
| Unidad deshabilitada | Guardado rechazado; no se reactiva ni se cambia producto/auditoría. |
| Peso real ya configurado | Sigue activo y no se registra una falsa activación. |
| Validación o excepción al guardar | No quedan mappings ni activaciones huérfanas. |
| Edición con versión obsoleta | Rechazada; también revierte la etiqueta nueva. |

Runners: `qa-order-commercial-atomic-rpc.mjs`, `qa-order-commercial-atomic-ui.mjs`. Evidencia: `docs/qa-pr35-atomic-20261216/`. La prueba autenticada también conserva los resultados de compra fija/medida, preparación de 21 KG, referencia informativa sin convertirla en medición, Excel HTTP 200 y cinco anchuras; sin errores runtime.

Validaciones: TypeScript, lint, build; 50 pruebas de inputs, pedidos internos, edición, memoria y compatibilidad; regresión real de reversión/reconfirmación FIFO con rollback. No se reejecutó indiscriminadamente la suite histórica. Se preserva la evidencia aprobada de #34/#35.

No hubo merge, despliegue, migraciones ni escrituras en Production. Se obtuvo únicamente un baseline de lectura para preparar la publicación. No se regularizaron unidades ni se implementaron lotes con unidades físicas distintas.
