// Golden outputs of App.jsx's cell formatters, for the C# CellFormat parity tests.
//   node windows/tools/make_js_fixtures.mjs
// Pulls the formatter sources straight out of frontend/src/App.jsx (no build
// step), evaluates them, and writes Fixtures/js_format.json.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..", "..");
const src = fs.readFileSync(path.join(root, "frontend/src/App.jsx"), "utf8");

const grab = (re) => {
  const m = src.match(re);
  if (!m) throw new Error("not found: " + re);
  return m[0];
};
const code = [
  grab(/const AMOUNT_COLS[\s\S]*?const MONTH_MAP[^\n]*\n/),
  grab(/function formatAmount[\s\S]*?\n}\n/),
  grab(/function formatPolicyNo[\s\S]*?\n}\n/),
  grab(/function toTitleCase[\s\S]*?\n}\n/),
  grab(/function formatDate[\s\S]*?\n}\n/),
  grab(/function displayValue[\s\S]*?\n}\n/),
  grab(/const tsvField[\s\S]*?\n};\n/),
  grab(/const rowsToTsv[\s\S]*?;\n/),
  "return { displayValue, rowsToTsv };",
].join("\n");
const { displayValue, rowsToTsv } = new Function(code)();

const values = {
  Premium: ["12345", "₹1,23,456.00", "1234567.5", "  999 ", "2.5", "-2.5", "0", "abc", "12abc", "", "1e3", "100000000", "45,000.49"],
  "Date Start": ["5/3/24", "05/03/1999", "31/02/2024", "12-Jan-2025", "3 Feb, 2026", "Mar 7, 2027", "9 Apr '25", "2024-01-05", "13/13/2020", "1-Foo-2024", " 01/01/49 ", "01/01/50"],
  "End Date": ["29/02/2023"],
  "Party Name": ["MR RAMESH KUMAR", "o'brien-smith jr.", "ÉCOLE test", "a_b c"],
  "Type of Insurance": ["COMPREHENSIVE (PACKAGE)"],
  "Policy No.": ["P 12 34\t56", "ABC"],
  "Reg Number": ["GJ 03 AB 1234"],
};
const display = [];
for (const [col, vals] of Object.entries(values))
  for (const v of vals) display.push({ col, raw: v, expected: displayValue(col, v) });

const rows = [
  { "Party Name": "a\tb", Premium: "1000", "Date Start": "1/2/24", "Policy No.": 'P "1"' },
  { "Party Name": "line1\nline2", Premium: "", "Date Start": "" },
];
const cols = ["Party Name", "Premium", "Date Start", "Policy No."];
const out = { display, tsv: { rows, cols, expected: rowsToTsv(rows, cols) } };
fs.writeFileSync(path.join(root, "windows/tests/PdfXl.Core.Tests/Fixtures/js_format.json"), JSON.stringify(out, null, 1));
console.log(`wrote ${display.length} display cases`);
