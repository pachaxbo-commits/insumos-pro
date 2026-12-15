import { chromium, expect } from '@playwright/test';
import { mkdir, readFile, writeFile, rm } from 'node:fs/promises';
import { resolve } from 'node:path';
import { spawn } from 'node:child_process';
const root = process.cwd();
const route = resolve(root, 'src/app/qa-reference');
if (route !== resolve(root, 'src', 'app', 'qa-reference')) throw new Error('Unexpected QA route');
await mkdir(route); // Refuse to overwrite an existing route.
const server = spawn(process.execPath, ['node_modules/next/dist/bin/next', 'dev', '--port', '3107'], { cwd: root, stdio: 'ignore', windowsHide: true });
let browser;
try {
await writeFile(resolve(route, 'page.tsx'), await readFile(resolve(root, 'scripts/fixtures/purchase-reference-page.tsx.fixture')));
for (let attempt=0; attempt<120; attempt++) {
  try { if ((await fetch('http://localhost:3107/qa-reference')).ok) break; } catch {}
  await new Promise(resolve=>setTimeout(resolve,500));
}
browser = await chromium.launch({headless:true, channel:"chrome"});
const page = await browser.newPage({viewport:{width:1700,height:1050}});
page.on('pageerror',error=>console.error(error.message));
await page.goto('http://localhost:3107/qa-reference');
await expect(page.getByRole('heading',{name:'QA local · Hoja de Compras · Datos sintéticos'})).toBeVisible();
const draft=page.locator('tr').filter({has:page.getByLabel('Precio unitario de Producto QA sintético',{exact:true})});
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('139.5');
await draft.getByLabel('Precio unitario de Producto QA sintético',{exact:true}).fill('20');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('225');
await draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true}).fill('160');
await draft.getByLabel('Precio unitario de Producto QA sintético',{exact:true}).fill('30');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('160');
await draft.getByRole('button',{name:'Volver al cálculo automático'}).click();
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('337.5');
await draft.getByLabel('Unidad de compra de Producto QA sintético',{exact:true}).selectOption('mapping-box');
await draft.getByLabel('Precio unitario de Producto QA sintético',{exact:true}).fill('270');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('135');
await draft.getByLabel('Unidad referencial de Producto QA sintético',{exact:true}).selectOption('kg');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('12');
await draft.getByLabel('Unidad de compra de Producto QA sintético',{exact:true}).selectOption('commercial:unmeasured');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('');
await expect(draft.getByText(/Falta equivalencia física fija/)).toBeVisible();
await draft.getByLabel('Cantidad efectiva para Producto QA sintético',{exact:true}).fill('22.5');
await expect(draft.getByLabel('Precio referencial de Producto QA sintético',{exact:true})).toHaveValue('24');
await draft.getByLabel('Cantidad efectiva para Producto QA sintético',{exact:true}).fill('');
await draft.getByLabel('Unidad de compra de Producto QA sintético',{exact:true}).selectOption('mapping-kg');
await draft.getByLabel('Precio unitario de Producto QA sintético',{exact:true}).fill('12.4');
await draft.getByLabel('Unidad referencial de Producto QA sintético',{exact:true}).selectOption('arroba');
await expect(page.getByText('Histórico guardado: Bs 150,00 / ARROBA')).toBeVisible();
const payload = await draft.locator('form').evaluate(form => Object.fromEntries(new FormData(form)));
expect(payload.reference_price).toBe('139.5');
expect(payload.reference_price_origin).toBe('calculated');
expect(payload.reference_unit_id).toBe('arroba');
await page.getByLabel('Precio unitario de Borrador manual QA',{exact:true}).fill('30');
await expect(page.getByLabel('Precio referencial de Borrador manual QA',{exact:true})).toHaveValue('147');
await page.getByLabel('Precio unitario de Borrador heredado QA',{exact:true}).fill('30');
await expect(page.getByLabel('Precio referencial de Borrador heredado QA',{exact:true})).toHaveValue('151');
await page.screenshot({path:'docs/qa/purchase-reference-prices/draft-and-confirmed.png',fullPage:true});
await page.getByRole('button',{name:'Rectificar con auditoría'}).click();
const rectification = page.getByRole('form',{name:'Rectificación de Producto QA sintético'});
await rectification.getByLabel('Origen del precio').selectOption('calculated');
await expect(rectification.getByLabel('Precio referencial',{exact:true})).toHaveValue('139.5');
await rectification.getByLabel('Costo unitario Bs').fill('20');
await expect(rectification.getByLabel('Precio referencial',{exact:true})).toHaveValue('225');
await rectification.getByLabel('Precio referencial',{exact:true}).fill('148');
await rectification.getByLabel('Costo unitario Bs').fill('30');
await expect(rectification.getByLabel('Precio referencial',{exact:true})).toHaveValue('148');
await page.screenshot({path:'docs/qa/purchase-reference-prices/rectification-manual.png',fullPage:true});
await rectification.getByRole('button',{name:'Cancelar',exact:true}).click();
await page.getByRole('button',{name:'Agregar fila'}).click();
await page.getByRole('button',{name:'Seleccionar producto…'}).click();
await page.getByPlaceholder(/Buscar producto/).fill('Producto QA');
await page.getByRole('option',{name:/Producto QA/}).first().click();
await page.getByLabel('Unidad de compra fila 1',{exact:true}).selectOption('unit:kg');
await page.getByLabel('Cantidad fila 1',{exact:true}).fill('2');
await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('12.4');
await page.getByLabel('Unidad de referencia fila 1',{exact:true}).selectOption('arroba');
await expect(page.getByLabel('Precio referencial fila 1',{exact:true})).toHaveValue('139.5');
await page.getByLabel('Precio referencial fila 1',{exact:true}).fill('148');
await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('20');
await expect(page.getByLabel('Precio referencial fila 1',{exact:true})).toHaveValue('148');
await page.getByRole('button',{name:'Usar cálculo',exact:true}).click();
await expect(page.getByLabel('Precio referencial fila 1',{exact:true})).toHaveValue('225');
await page.screenshot({path:'docs/qa/purchase-reference-prices/new-row-auto.png',fullPage:true});
console.log('PASS UI: saved draft, manual preservation/return, cost/unit changes, fixed box, unmeasured, confirmed history, new row');
} finally {
  await browser?.close();
  server.kill();
  await rm(route, {recursive:true});
  await rm(resolve(root, ".next/dev/types"), {recursive:true, force:true});
}

