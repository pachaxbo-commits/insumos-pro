# Publicación controlada y recuperación — PR #36

Estado: preparada para revisión; PR en borrador. Este documento no autoriza publicar. No se ejecutó ninguna migración ni despliegue en Production.

## Precondiciones de publicación futura

1. Obtener autorización para el SHA final de #36; verificar que su head y main no cambiaron. Baseline auditado de main: `aeaa4a4c2ac44d73d816db54b7a72373d70700b0`.
2. Verificar dominio `qb-insumos.vercel.app` y proyecto Supabase exclusivo `tekfwbhvqtojpfqusosg`. No usar `.env.local` como fuente del destino. Comprobar que Production conserva exactamente 152 migraciones y los contratos originales auditados. Si cambió, detenerse y repetir auditoría.
3. Revalidar respaldo, productos, clientes, configuraciones, relaciones y saldos contra Production en lectura. El respaldo manual protegido `C:/Users/Raumzeit/.codex/backups/qb-pr36-20261219` se restauró en `qb_pr36_backup_verify_20261219`: 75 tablas, 378 productos y 43 clientes. Revalidación del 20/12 en `qa-pr36-cierre/respaldo-revalidado.json`. Si hubo cambios posteriores, producir y restaurar un nuevo respaldo antes de continuar.
4. Coordinar una ventana sin nuevas operaciones mientras se aplican los dos cambios de esquema y se comprueba la aplicación. No activar ahora bloqueos ni cambiar configuraciones de usuarios. No se requiere PITR o respaldo automático como condición adicional.
5. Verificar los dos SQL contra los SHA-256 de `qa-pr36-cierre/publicacion-manifiesto.json`. El hash corresponde al blob Git normalizado a LF: extraer desde el SHA autorizado; no confundir una conversión CRLF del checkout con un cambio SQL.

## Orden obligatorio

| Paso | Archivo canónico | Conteo esperado |
| --- | --- | --- |
| Baseline | Ninguna ejecución | 152 |
| 1 | `20261217100000_qb_inventory_physical_basis.sql` | 153 |
| 2 | `20261219230000_qb_physical_inventory_operational_contracts.sql` | 154 |

Aplicar exclusivamente estos archivos, cada uno en su transacción, mediante el mecanismo autorizado que registra su versión en `supabase_migrations.schema_migrations`. No ejecutar el SQL histórico de la raíz ni la copia del esquema como una migración. No ejecutar `db push` indiscriminadamente. Verificar firma, retorno, permisos, cuerpos previstos y conteos antes y después de cada paso.

Ambos archivos son idempotentes y se ensayaron dos veces sobre una copia completa restaurada del baseline vigente. No contienen backfill de unidades históricas ni de precios. Los campos nuevos quedan NULL en registros anteriores. La comparación EXCEPT ALL verificó todos los valores de las columnas existentes y multiplicidades de filas.

Si el paso 1 falla, no continuar. Si el paso 1 queda aplicado y el 2 falla, no desplegar la aplicación nueva, no fusionar ni improvisar SQL alternativo: conservar main y revisar el fallo. El código anterior sigue utilizando el saldo original; no se habrán creado operaciones físicas nuevas durante la ventana acordada.

## Aplicación y comprobación posterior

Solo después de ambos pasos correctos y autorización vigente: fusionar el SHA revisado, verificar Vercel Production READY, comprobar deployment/commit y dominio. La rama de trabajo conserva `deploymentEnabled=false`; no se genera un despliegue de prueba por subir commits.

Comprobar con sesión autenticada y sin escrituras: Hoja de Provisión (tabla única), Compras (borradores/confirmadas y unidades), Recibos (referencias y diálogo), Stock/Kardex, Reportes por sede, Excel e impresión. Comprobar restricciones de Supervisor. No crear compras o movimientos ficticios en Production.

Repetir conteos y hashes de las 75 tablas, productos/clientes/configuraciones, saldos originales y lotes. No deben cambiar por aplicar el esquema o por leer pantallas. Las operaciones nuevas, después de reabrir la ventana, deben conciliar por producto y base física; nunca sumar KG y UNIDADES ni reinterpretar `legacy_dump`.

## Recuperación

- Un fallo dentro de cualquiera de las migraciones revierte esa transacción completa. No hay scripts de relleno para ejecutar después de un fallo.
- Si falla solamente el deployment y todavía no se registraron nuevas operaciones físicas, mantener la ventana sin escrituras y volver al deployment previo; las columnas nuevas NULL conservan la compatibilidad original. No eliminar columnas, funciones o lotes para intentar volver atrás.
- Si ya existen operaciones con bases independientes, no volver ciegamente a una aplicación que no las represente y no restaurar el respaldo encima de registros posteriores. Tomar otro respaldo, conciliar movimientos/lotes por unidad y preparar recuperación auditada con autorización. Conservar ambos respaldos.
- La recuperación del respaldo fue ensayada en una base vacía aislada: bootstrap de extensiones y funciones Auth de plataforma, esquema public/private, identidades UUID necesarias para FK y datos. Validar después restricciones, funciones y hashes de las 75 tablas. El procedimiento y SHA-256 están en la carpeta protegida; no versionar sus datos.
- El bootstrap local replica `USAGE` de `authenticated` en el esquema Auth y ejecución de `auth.uid()/role()/email()`, comprobados en Production en lectura. No es una migración de la aplicación y no debe ejecutarse para reemplazar Auth en Production.
- El respaldo de aplicación conserva productos, clientes, unidades, equivalencias, configuraciones e historial PostgreSQL. No exporta contraseñas, tokens ni sesiones Auth, ni binarios de Storage. Al recuperar en el proyecto existente se conserva Auth/Storage gestionado; para un proyecto nuevo se necesita un procedimiento específico de identidades y archivos. No se ofrece esta copia como backup completo de todos los servicios Supabase.

No regularizar las siete compras `legacy_dump` ni completar sus referencias antiguas durante esta publicación. Esas decisiones administrativas siguen requiriendo equivalencias reales y autorización separada.

## Contratos por etapa

Comparar contra `qa-pr36-cierre/contratos-baseline-152.json`, `contratos-qa-153.json` y `contratos-qa-154.json` según el paso. Incluyen identidad, firma, retorno, permisos, configuración de seguridad y hash del cuerpo completo. `contratos-rpc.json` resume los cambios esperados; un cambio adicional o un baseline distinto obliga a detener la publicación. Los hashes SQL canónicos están en `publicacion-manifiesto.json`.
