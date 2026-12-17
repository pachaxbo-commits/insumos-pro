# Publicación preparada: primero #34, después #35

Este documento prepara el cierre; no autoriza ni ejecuta una publicación. Se requiere autorización para aplicar migraciones, fusionar o desplegar. Detenerse ante diferencias de SHA, SQL, contratos, historial de migraciones o datos protegidos; no improvisar SQL alternativo ni intentar una reversión destructiva.

## Baseline observado

Production `tekfwbhvqtojpfqusosg`, consulta en transacción `READ ONLY` el 17/12/2026 UTC: **148 migraciones**, última `20261215120000_qb_purchase_reference_commercial_equivalence`. La lista completa de versiones coincide con `origin/main` `5e383604d33ed2b0c29213a83e12beda7eff56af`. Se guardaron hashes de definiciones/ACL de siete contratos y conteos/hashes de trece tablas protegidas. No se devolvieron filas personales ni cuerpos de funciones.

Evidencia: `docs/qa-pr35-atomic-20261216/production-baseline.json`. SHA-256 del SQL revisado: `publication-manifest.json` en la misma carpeta. Este baseline es temporal: **volver a consultar inmediatamente antes de cada fase**. Las operaciones legítimas de usuarios pueden cambiar hashes entre consultas; investigarlas y separar sus cambios de cualquier efecto de publicación, nunca sobrescribirlas.

Runner exclusivamente de lectura: `node scripts/qa-pr35-publication-baseline.mjs`. Comprueba el project-ref del enlace CLI antes de consultar. El SQL fija `READ ONLY` y solo devuelve agregados. Archivar cada baseline con fecha antes del siguiente, para no perder la comparación.

## Fase 1: PR #34

1. Confirmar autorización, PR abierta, head `f59db03fe47d76bddc2fc0d0c13d7dd3bde1b313` y main sin cambios desde el baseline aprobado. Verificar sesión Vercel, proyecto, dominio `qb-insumos.vercel.app` y SHA actualmente servido, sin lanzar despliegues de prueba.
2. Repetir baseline productivo: exactamente las 148 versiones esperadas, contratos compatibles y ausencia de drift de esquema. Capturar conteos/hashes/saldos antes del cambio; contrastar los contratos completos con QA. Comparar SHA-256 del archivo con el manifiesto.
3. Aplicar exclusivamente `20261216100000_qb_previous_customer_sale_reference.sql` mediante el mecanismo canónico que registre la migración. Esperado: **149 migraciones**. No ejecutar un push indiscriminado que incluya SQL de #35.
4. Verificar que los datos protegidos no cambiaron por la migración. Fusionar #34 y verificar Vercel Production READY, SHA servido y dominio. Smoke autenticado de lectura: Recibos, precio anterior, Ver cálculo, simulación sin guardar, Provisión y Excel; sin operaciones ficticias ni emisiones.
5. Registrar merge SHA, deployment ID/URL, resultado y baseline posterior. No continuar a #35 si falla cualquier comprobación.

## Fase 2: PR #35

1. Confirmar la autorización correspondiente y el nuevo head aprobado de #35. Tras fusionar #34, dirigir la misma PR #35 a main y comprobar que su diff conserva únicamente los cambios de #35; no volver a incluir #34. Cualquier rebase o conflicto que cambie código exige revisar el nuevo SHA.
2. Repetir baseline desde Production: **149 migraciones**, exactamente el baseline anterior más la de #34; main y deployment deben corresponder al cierre de esa fase. Volver a capturar contratos, permisos, conteos/hashes/saldos y comparar con QA y el manifiesto.
3. Aplicar, en este orden, únicamente:
   - `20261216110000_qb_purchase_measured_capture.sql` → 150.
   - `20261216120000_qb_commercial_unit_memory.sql` → 151.
   - `20261216130000_qb_order_commercial_memory_atomic.sql` → **152**.
4. Mantener las tres como un bloque de publicación sin usuarios del nuevo flujo entre ellas: la última revoca el acceso directo al registro y añade el guardado atómico. Si hay fallo parcial, detenerse y documentar versiones realmente registradas; no fusionar ni inventar una migración de recuperación.
5. Verificar contratos, permisos y datos protegidos tras SQL. Fusionar #35; comprobar Vercel READY, SHA y dominio. La configuración de ambas ramas deshabilita despliegues automáticos de rama; comprobar la configuración efectiva de Production antes del merge.
6. Smoke autenticado sin escrituras: Compras, borradores/confirmadas, referencia manual/calculada/informativa, peso documental, Pedidos, Preparación, Recibos y Excel. No guardar pedidos/compras de prueba en Production. Cancelar selección de unidad es ahora local, pero la prueba completa de guardado pertenece a QA.
7. Comparar productos, unidades, mappings, compras históricas, movimientos, lotes, consumos y recibos, además de saldos por producto, con el baseline inmediato. Los DDL no deben generar backfill, movimientos ni rectificaciones. Registrar SHA de merge, deployment, migraciones 152 y comprobaciones.

No cambiar inventarios históricos, unidades legacy, CUARTILLA, tarifas ni pesos documentales originales. El modelo de lotes con varias unidades sigue fuera de esta publicación.
