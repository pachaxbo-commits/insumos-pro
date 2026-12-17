import "server-only";

import ExcelJS from "exceljs";

import type { MarketSheetModel } from "@/lib/market-sheet/model";

function safeArgb(color: string | null) {
  const value = color?.trim().replace(/^#/, "").toUpperCase();
  return value && /^[0-9A-F]{6}$/.test(value) ? `FF${value}` : "FFFFFFFF";
}

function columnLetter(column: number) {
  let value = column;
  let result = "";
  while (value > 0) {
    const remainder = (value - 1) % 26;
    result = String.fromCharCode(65 + remainder) + result;
    value = Math.floor((value - 1) / 26);
  }
  return result;
}

function formatUnitSummaryForExcel(item: MarketSheetModel["rows"][number]) {
  const differs =
    item.commercialUnitLabel.trim().toLocaleLowerCase("es") !==
    item.inventoryUnitSymbol.trim().toLocaleLowerCase("es");
  const commercialPart =
    item.commercialUnits.length > 1
      ? `${item.commercialUnitLabel} (${item.commercialUnits.join(" / ")})`
      : item.commercialUnitLabel;
  return differs ? `${commercialPart}\nInv: ${item.inventoryUnitSymbol}` : commercialPart;
}

function quantityUnitNumFmt(unitSymbol: string) {
  const safe = unitSymbol.replace(/"/g, "");
  return `0.### "${safe}"`;
}

function quantityText(value: number) {
  return new Intl.NumberFormat("es-BO", { maximumFractionDigits: 3 }).format(value);
}

export async function buildMarketWorkbook(model: MarketSheetModel) {
  const workbook = new ExcelJS.Workbook();
  workbook.creator = "QB Insumos";
  workbook.created = new Date();
  workbook.modified = new Date();

  if (model.commercialRows) {
    const commercial = workbook.addWorksheet("Pedido comercial", {
      views: [{ state: "frozen", xSplit: 2, ySplit: 2 }],
      pageSetup: { orientation: "landscape", fitToPage: true, fitToWidth: 1, fitToHeight: 0, printTitlesRow: "1:2" },
    });
    commercial.addRow([`QB INSUMOS · ${model.operationalDate}`]);
    commercial.addRow(["PRODUCTO", "UD", ...model.customers.map(c => c.name), "TOTAL", "EQUIVALENCIA REGISTRADA"]);
    for (const item of model.commercialRows) commercial.addRow([item.productName, item.unit, ...item.quantities, item.total, item.equivalence]);
    commercial.columns.forEach((column,index) => { column.width = index === 0 ? 32 : 20; });
    commercial.eachRow((row,index) => {
      row.font = { size: 12, bold: index <= 2 };
      row.eachCell((cell, col) => { if (index > 2 && col >= 3 && col <= model.customers.length + 3) cell.numFmt = "0.###"; });
    });
  }
  const sheet = workbook.addWorksheet("Provisiones", {
    views: [{ state: "frozen", xSplit: 3, ySplit: 5 }],
    pageSetup: {
      paperSize: 9,
      orientation: "landscape",
      fitToPage: true,
      fitToWidth: 0,
      fitToHeight: 0,
      margins: {
        left: 0.2,
        right: 0.2,
        top: 0.45,
        bottom: 0.45,
        header: 0.15,
        footer: 0.15,
      },
      printTitlesRow: "1:5",
      printTitlesColumn: "A:C",
    },
    properties: { defaultRowHeight: 18 },
  });
  sheet.properties.showGridLines = false;

  const lastColumn = 8 + model.customers.length * 2;
  const lastColumnLetter = columnLetter(lastColumn);
  sheet.mergeCells(`A1:${lastColumnLetter}1`);
  sheet.getCell("A1").value = "QB INSUMOS · HOJA DE PROVISIÓN";
  sheet.getCell("A1").font = {
    bold: true,
    color: { argb: "FFFFFFFF" },
    size: 16,
  };
  sheet.getCell("A1").alignment = { horizontal: "center", vertical: "middle" };
  sheet.getCell("A1").fill = {
    type: "pattern",
    pattern: "solid",
    fgColor: { argb: "FF123B35" },
  };
  sheet.getRow(1).height = 28;

  sheet.mergeCells(`A2:${lastColumnLetter}2`);
  sheet.getCell("A2").value = `Fecha operativa: ${model.operationalDate} · Cantidades físicas en la unidad base del producto`;
  sheet.getCell("A2").font = { italic: true, color: { argb: "FF475569" } };
  sheet.getCell("A2").alignment = { horizontal: "center" };

  sheet.mergeCells(`A3:${lastColumnLetter}3`);
  sheet.getCell("A3").value =
    "Cada cliente muestra únicamente la cantidad solicitada. El resumen físico compara entregas, pendientes y stock en la unidad base.";
  sheet.getCell("A3").font = { size: 9, color: { argb: "FF64748B" } };
  sheet.getCell("A3").alignment = { horizontal: "center" };

  const headers = [
    "CÓDIGO",
    "DESCRIPCIÓN",
    "UD",
    ...model.customers.flatMap(() => ["SOLICITADO", "NOTAS"]),
    "SOLICITADO",
    "ENTREGADO",
    "PENDIENTE",
    "STOCK DISPONIBLE",
    "POR PROVISIONAR",
  ];
  const customerFirstColumns = model.customers.map((customer, index) => {
    const firstColumn = 4 + index * 2;
    return { customer, firstColumn };
  });
  customerFirstColumns.forEach(({ customer, firstColumn }) => {
    sheet.mergeCells(4, firstColumn, 4, firstColumn + 1);
    sheet.getCell(4, firstColumn).value = customer.name.toUpperCase();
  });
  const customerHeaderRow = sheet.getRow(4);
  customerHeaderRow.height = 22;
  customerHeaderRow.eachCell({ includeEmpty: true }, (cell) => {
    cell.font = { bold: true, color: { argb: "FF0F172A" }, size: 9 };
    cell.alignment = { horizontal: "center", vertical: "middle", wrapText: true };
    cell.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FFCBD5E1" } };
    cell.border = {
      top: { style: "medium", color: { argb: "FF334155" } },
      bottom: { style: "thin", color: { argb: "FF64748B" } },
      left: { style: "thin", color: { argb: "FF94A3B8" } },
      right: { style: "thin", color: { argb: "FF94A3B8" } },
    };
  });
  const headerRow = sheet.getRow(5);
  headerRow.values = headers;
  const summaryStartColumn = 4 + model.customers.length * 2;
  for (const column of [1, 2, 3]) {
    sheet.mergeCells(4, column, 5, column);
    sheet.getCell(4, column).value = headers[column - 1];
  }
  for (let column = summaryStartColumn; column <= lastColumn; column += 1) {
    sheet.mergeCells(4, column, 5, column);
    sheet.getCell(4, column).value = headers[column - 1];
  }
  headerRow.height = 34;
  headerRow.eachCell((cell) => {
    cell.font = { bold: true, color: { argb: "FF0F172A" }, size: 9 };
    cell.alignment = {
      horizontal: "center",
      vertical: "middle",
      wrapText: true,
    };
    cell.fill = {
      type: "pattern",
      pattern: "solid",
      fgColor: { argb: "FFE2E8F0" },
    };
    cell.border = {
      top: { style: "medium", color: { argb: "FF334155" } },
      bottom: { style: "medium", color: { argb: "FF334155" } },
      left: { style: "thin", color: { argb: "FF94A3B8" } },
      right: { style: "thin", color: { argb: "FF94A3B8" } },
    };
  });

  model.rows.forEach((item, index) => {
    const rowNumber = index + 6;
    const row = sheet.getRow(rowNumber);
    const pendingRequestedText = item.provisionStatus === "pending_weight"
      ? (item.pendingWeightCommercialSummary ? `Peso pendiente (${item.pendingWeightCommercialSummary})` : "Peso pendiente")
      : "Revisar conversión";
    const pendingText = item.provisionStatus === "pending_weight" ? "Peso pendiente" : "Revisar conversión";
    const provisionText = item.provisionStatus === "pending_weight" ? "Peso pendiente" : "Revisar unidad";
    row.values = [
      index + 1,
      item.productName,
      formatUnitSummaryForExcel(item),
      ...item.customerLines.flatMap((customerLines) => [
        customerLines.map((line) => {
          return `${quantityText(line.requestedQuantity)} ${line.requestedUnitLabel}`;
        }).join("\n"),
        null,
      ]),
      item.requestedTotal ?? pendingRequestedText,
      item.deliveredTotal ?? pendingText,
      item.pendingTotal ?? pendingText,
      item.stockAvailable ?? "Revisar unidad",
      item.toProvision ?? provisionText,
    ];
    const longestCustomerBreakdown = Math.max(1, ...item.customerLines.map((customerLines) => customerLines.length));
    row.height = Math.max(24, longestCustomerBreakdown * 42);
    row.eachCell({ includeEmpty: true }, (cell, column) => {
      cell.fill = {
        type: "pattern",
        pattern: "solid",
        fgColor: { argb: safeArgb(item.productColor) },
      };
      cell.font = { size: 9, bold: column === 2 };
      cell.alignment = {
        horizontal: column === 2 ? "left" : "center",
        vertical: "middle",
        wrapText: column === 2 || column === 3 || column >= summaryStartColumn,
      };
      if (column >= summaryStartColumn && typeof cell.value === "number") {
        cell.numFmt = quantityUnitNumFmt(item.inventoryUnitSymbol);
      } else if (column >= summaryStartColumn) {
        cell.numFmt = "0.###";
      }
      if (column >= 4 && column < 4 + model.customers.length * 2) {
        cell.alignment = { horizontal: "left", vertical: "top", wrapText: true };
      }
      cell.border = {
        bottom: { style: "thin", color: { argb: "FFCBD5E1" } },
        right: { style: "thin", color: { argb: "FFE2E8F0" } },
      };
    });
    for (let customerIndex = 0; customerIndex < model.customers.length; customerIndex += 1) {
      const left = row.getCell(4 + customerIndex * 2);
      left.border = { ...left.border, right: { style: "medium", color: { argb: "FF64748B" } } };
      const writing = row.getCell(5 + customerIndex * 2);
      writing.border = { ...writing.border, left: { style: "medium", color: { argb: "FF64748B" } } };
    }
  });

  const totalRowNumber = model.rows.length + 6;
  const totalRow = sheet.getRow(totalRowNumber);
  totalRow.getCell(1).value = "";
  totalRow.getCell(2).value = `CONTEO DE PRODUCTOS SOLICITADOS POR CLIENTE · ${model.totalLineCount} CLIENTE-PRODUCTO (NO ES CANTIDAD FÍSICA)`;
  totalRow.getCell(3).value = "";
  model.customerLineCounts.forEach((count, index) => {
    const firstColumn = 4 + index * 2;
    sheet.mergeCells(totalRowNumber, firstColumn, totalRowNumber, firstColumn + 1);
    totalRow.getCell(firstColumn).value = count;
  });
  totalRow.getCell(lastColumn).value = null;
  totalRow.eachCell({ includeEmpty: true }, (cell) => {
    cell.font = { bold: true, color: { argb: "FF064E3B" } };
    cell.fill = {
      type: "pattern",
      pattern: "solid",
      fgColor: { argb: "FFD1FAE5" },
    };
    cell.alignment = { horizontal: "center", vertical: "middle" };
    cell.border = {
      top: { style: "medium", color: { argb: "FF047857" } },
      bottom: { style: "medium", color: { argb: "FF047857" } },
    };
  });
  for (let customerIndex = 0; customerIndex < model.customers.length; customerIndex += 1) {
    const firstCustomerColumn = 4 + customerIndex * 2;
    const customerCount = totalRow.getCell(firstCustomerColumn);
    customerCount.font = { ...customerCount.font, size: 13 };
    const customerBoundary = totalRow.getCell(firstCustomerColumn + 1);
    customerBoundary.border = {
      ...customerBoundary.border,
      right: { style: "medium", color: { argb: "FF047857" } },
    };
  }
  totalRow.height = 27;

  sheet.getColumn(1).width = 6;
  sheet.getColumn(2).width = 28;
  sheet.getColumn(3).width = 16;
  for (let index = 0; index < model.customers.length; index += 1) {
    sheet.getColumn(4 + index * 2).width = 36;
    sheet.getColumn(5 + index * 2).width = 12;
  }
  for (let column = summaryStartColumn; column <= lastColumn; column += 1) {
    sheet.getColumn(column).width = column === lastColumn ? 20 : column === lastColumn - 1 ? 16 : 13;
  }
  sheet.autoFilter = {
    from: { row: 5, column: 1 },
    to: { row: totalRowNumber - 1, column: lastColumn },
  };
  sheet.pageSetup.printArea = `A1:${lastColumnLetter}${totalRowNumber}`;
  sheet.headerFooter.oddFooter =
    "&LQB Insumos&CHoja de Provisión&R Página &P de &N";

  return workbook.xlsx.writeBuffer();
}
