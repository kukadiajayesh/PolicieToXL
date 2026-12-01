import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { Icon, GRIP_SVG } from "./Icons.jsx";

// "12/20" when the daily request limit is known, "12 today" otherwise.
function usageBadge(u) {
  if (!u) return null;
  if (u.retry_in > 0) return { text: `wait ${u.retry_in}s`, cls: "out" };
  const used = u.used.rpd, lim = u.limits.rpd;
  if (lim) {
    const left = lim - used;
    return { text: `${used}/${lim}`, cls: left <= 0 ? "out" : left / lim < 0.2 ? "low" : "" };
  }
  return used ? { text: `${used} today`, cls: "" } : null;
}

function ModelDropdown({ models, value, onChange, disabled, usage, onOpen }) {
  const [open, setOpen] = useState(false);
  const ref = useRef(null);
  const selected = models.find((m) => m.name === value) || null;

  useEffect(() => {
    const handler = (e) => { if (ref.current && !ref.current.contains(e.target)) setOpen(false); };
    document.addEventListener("mousedown", handler);
    return () => document.removeEventListener("mousedown", handler);
  }, []);

  return (
    <div className="model-select-wrap" ref={ref}>
      <button
        className="model-select-btn"
        onClick={() => { if (disabled) return; if (!open) onOpen?.(); setOpen((v) => !v); }}
        type="button"
        disabled={disabled}
      >
        {selected ? (
          <>

            <span className="model-real-name">{selected.name}</span>
            {selected.recommended && <span className="model-rec" title="Recommended"><Icon name="star" size={11} /></span>}
          </>
        ) : (
          <span className="model-kind">Select model</span>
        )}
        <span className="model-chevron"><Icon name={open ? "chevron-up" : "chevron-down"} size={14} /></span>
      </button>
      {open && (
        <ul className="model-dropdown">
          {models.map((m) => (
            <li
              key={m.name}
              className={"model-opt" + (m.name === value ? " selected" : "")}
              onClick={() => { onChange(m.name); setOpen(false); }}
            >

              <span className="model-real-name">{m.name}</span>
              {m.recommended && <span className="model-rec" title="Recommended"><Icon name="star" size={11} /></span>}
              {(() => {
                const b = usageBadge(usage?.[m.name]);
                return b && (
                  <span className={"model-usage " + b.cls} title="Requests sent by this app today (/ daily limit, once Google has reported it)">
                    {b.text}
                  </span>
                );
              })()}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

const AMOUNT_COLS = new Set(["Premium"]);
const DATE_COLS = new Set(["Date Start", "End Date"]);
const CAMEL_COLS = new Set(["Party Name", "Type of Insurance"]);

const MONTH_MAP = { jan:0, feb:1, mar:2, apr:3, may:4, jun:5, jul:6, aug:7, sep:8, oct:9, nov:10, dec:11 };

function formatAmount(val) {
  if (val == null || val === "") return "";
  const clean = String(val).replace(/[₹,\s]/g, "").replace(/\.0+$/, "");
  const num = parseFloat(clean);
  if (isNaN(num)) return String(val);
  return "₹" + Math.round(num).toLocaleString("en-IN");
}

function formatPolicyNo(val) {
  if (val == null || val === "") return "";
  return String(val).replace(/\s+/g, "");
}

function toTitleCase(val) {
  if (!val) return val;
  return String(val).toLowerCase().replace(/\b\w/g, (c) => c.toUpperCase());
}

function formatDate(val) {
  if (val == null || val === "") return "";
  const s = String(val).trim();
  let d = null;
  let m;

  m = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{2})$/);
  if (m) { const yr = +m[3] < 50 ? 2000 + +m[3] : 1900 + +m[3]; d = new Date(yr, +m[2]-1, +m[1]); }

  if (!d) { m = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/); if (m) d = new Date(+m[3], +m[2]-1, +m[1]); }

  if (!d) { m = s.match(/^(\d{1,2})-([A-Za-z]{3})-(\d{4})$/i); if (m) d = new Date(+m[3], MONTH_MAP[m[2].toLowerCase()], +m[1]); }

  if (!d) { m = s.match(/^(\d{1,2})\s+([A-Za-z]{3}),?\s+(\d{4})$/i); if (m) d = new Date(+m[3], MONTH_MAP[m[2].toLowerCase()], +m[1]); }

  if (!d) { m = s.match(/^([A-Za-z]{3})\s+(\d{1,2}),?\s+(\d{4})$/i); if (m) d = new Date(+m[3], MONTH_MAP[m[1].toLowerCase()], +m[2]); }

  if (!d) { m = s.match(/^(\d{1,2})\s+([A-Za-z]{3})\s+'(\d{2})$/i); if (m) d = new Date(2000 + +m[3], MONTH_MAP[m[2].toLowerCase()], +m[1]); }

  if (!d || isNaN(d.getTime())) return s;
  const dd = String(d.getDate()).padStart(2, "0");
  const mm = String(d.getMonth()+1).padStart(2, "0");
  const yy = String(d.getFullYear()).slice(-2);
  return `${dd}/${mm}/${yy}`;
}

// The value a cell shows — used by the table and by Copy, so what's copied
// matches what's on screen.
function displayValue(col, raw) {
  if (raw == null) return "";
  if (AMOUNT_COLS.has(col)) return formatAmount(raw);
  if (DATE_COLS.has(col)) return formatDate(raw);
  if (CAMEL_COLS.has(col)) return toTitleCase(raw);
  if (col === "Policy No.") return formatPolicyNo(raw);
  return raw;
}

// Row as stored in task history: internal "_" fields dropped, except the
// stable row id that lets later edits find it again.
const historyRow = (row) =>
  Object.fromEntries(Object.entries(row).filter(([k]) => !k.startsWith("_") || k === "_rid"));

const INSURANCE_COLUMNS = [
  "Party Name",
  "Insurance Company",
  "Policy No.",
  "Reg Number",
  "Type of Insurance",
  "Premium",
  "Date Start",
  "End Date",
  "NCB (applied this yr)",
  "Source File",
];

const FITNESS_COLUMNS = [
  "Vehicle No",
  "Date",
  "Start Date",
  "Expiry Date",
  "Source File",
];

// The backend always asks the model to classify the document itself (see
// _EXTRACT_PROMPT / _VISION_PROMPT in extract_policies.py) — every row already
// carries its own "Document Type", independent of whatever the user has the
// Type dropdown set to. Anything not explicitly "Vehicle Fitness" is treated
// as Insurance, so a blank/unrecognized value degrades gracefully.
const rowDocType = (row) => (row?.["Document Type"] === "Vehicle Fitness" ? "Vehicle Fitness" : "Insurance");

const COLUMN_HELP = {
  "NCB (applied this yr)":
    "Read directly off the policy document (not calculated) — the model looks for the no-claim bonus % printed on the page and copies it as-is. Hover the magnifier icon on a cell to see where in the PDF it was found.",
};

const STATUS = {
  pending: { label: "Pending", cls: "badge pending" },
  reading: { label: "Reading…", cls: "badge reading" },
  done: { label: "Done", cls: "badge done" },
  error: { label: "Error", cls: "badge error" },
};

// Seeded from the clock so ids never repeat across page loads: task ids are
// persisted in localStorage history, and a counter restarting at 1 would make
// a new task share its id with an old one (results folded into both entries).
let _id = Date.now();
const uid = () => ++_id;

// localStorage writes can throw (quota exceeded, storage disabled). An
// uncaught throw inside an effect would unmount the whole app.
const saveLocal = (key, value) => {
  try {
    localStorage.setItem(key, value);
    return true;
  } catch {
    return false;
  }
};

// fetch + JSON parse with useful failures: a network error keeps the classic
// "could not reach" message, while a non-JSON body says to restart the app
// (an outdated backend) instead of pretending the server is down.
const fetchJson = async (url, opts) => {
  let res;
  try {
    res = await fetch(url, opts);
  } catch {
    throw new Error("Could not reach the server — is the app still running?");
  }
  try {
    return { res, data: await res.json() };
  } catch {
    throw new Error(
      `Unexpected server response (HTTP ${res.status}) — the backend looks ` +
      "outdated; restart the app to load the latest code."
    );
  }
};

const postJson = (url, body) =>
  fetchJson(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });

// Clipboard rows as tab-separated values: that's what Excel and Google Sheets
// split into columns on paste (comma-separated text lands in one column).
const tsvField = (value) => {
  const s = String(value ?? "");
  return /[\t"\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
};
const rowsToTsv = (rows, cols) =>
  rows.map((row) => cols.map((c) => tsvField(displayValue(c, row[c]))).join("\t")).join("\n") + "\n";

const HISTORY_LIMIT = 300;

// Default model pick when none is selected yet: recommended one, else first.
const pickDefaultModel = (models) =>
  models?.find((m) => m.recommended)?.name || models?.[0]?.name || "";

const HOST_ONLY_TIP = "Only available on the computer running the app";

const THEME_ORDER = ["system", "light", "dark"];
const THEME_META = {
  system: { icon: "monitor", label: "System" },
  light: { icon: "sun", label: "Light" },
  dark: { icon: "moon", label: "Dark" },
};

const autoGrowCell = (el) => {
  if (!el) return;
  el.style.height = "auto";
  el.style.height = el.scrollHeight + "px";
};

export default function App() {
  const [queue, setQueue] = useState([]);
  const [rows, setRows] = useState([]);
  const tableWrapRef = useRef(null);
  const [busy, setBusy] = useState(false);
  const [toast, setToast] = useState(null);
  const [dragging, setDragging] = useState(false);

  // Every extracted row is independently classified by the model (see
  // rowDocType), so a batch can contain both document types. Group rows by
  // their detected type; a Results tab per type only appears once a batch
  // actually turns out mixed — a single-type batch keeps the plain table.
  const typeGroups = useMemo(() => {
    const groups = { Insurance: [], "Vehicle Fitness": [] };
    rows.forEach((row, i) => groups[rowDocType(row)].push(i));
    return groups;
  }, [rows]);
  const hasMixedTypes = typeGroups.Insurance.length > 0 && typeGroups["Vehicle Fitness"].length > 0;
  const [resultTab, setResultTab] = useState(null);
  const activeType = hasMixedTypes
    ? (resultTab && typeGroups[resultTab]?.length ? resultTab : "Insurance")
    : typeGroups.Insurance.length
    ? "Insurance"
    : typeGroups["Vehicle Fitness"].length
    ? "Vehicle Fitness"
    : "Insurance"; // no rows yet — Insurance is the more common default
  // User-chosen column order per document type (drag headers to reorder),
  // saved in localStorage. Saved names that no longer exist are dropped and
  // newly added columns are appended, so field changes never break the table.
  const [colOrder, setColOrder] = useState(() => {
    try { return JSON.parse(localStorage.getItem("pdfxl_col_order") || "{}"); } catch { return {}; }
  });
  useEffect(() => { saveLocal("pdfxl_col_order", JSON.stringify(colOrder)); }, [colOrder]);
  const baseColumns = activeType === "Vehicle Fitness" ? FITNESS_COLUMNS : INSURANCE_COLUMNS;
  const savedOrder = (colOrder[activeType] || []).filter((c) => baseColumns.includes(c));
  const currentColumns = [...savedOrder, ...baseColumns.filter((c) => !savedOrder.includes(c))];
  // Drag-to-reorder: while dragging, `previewOrder` is rendered live so the
  // other columns slide out of the way (FLIP-animated below); it's committed
  // on drop and discarded (sliding back) if the drag is cancelled.
  const [dragCol, setDragCol] = useState(null);
  const [previewOrder, setPreviewOrder] = useState(null);
  const shownColumns = previewOrder || currentColumns;
  const tableRef = useRef(null);
  const colPosRef = useRef({});
  const colOrderKeyRef = useRef("");

  const onColDragStart = (e, c) => {
    e.dataTransfer.effectAllowed = "move";
    e.dataTransfer.setData("text/plain", c);
    const ghost = document.createElement("div");
    ghost.className = "col-drag-ghost";
    ghost.innerHTML = GRIP_SVG;
    ghost.append(" " + c);
    document.body.appendChild(ghost);
    e.dataTransfer.setDragImage(ghost, 14, 14);
    setTimeout(() => ghost.remove(), 0);
    setDragCol(c);
    setPreviewOrder(currentColumns);
  };

  const onTableDragOver = (e) => {
    if (!dragCol || !tableRef.current) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "move";
    const c = e.target.closest?.("[data-col]")?.dataset.col;
    if (!c || c === dragCol) return;
    const th = tableRef.current.querySelector(`th[data-col="${CSS.escape(c)}"]`);
    if (!th) return;
    // Swap only once the cursor crosses the target's midpoint (layout
    // position, ignoring running transforms) — no flicker between columns
    // of different widths.
    const x = e.clientX - tableRef.current.getBoundingClientRect().left;
    const mid = th.offsetLeft + th.offsetWidth / 2;
    const iD = shownColumns.indexOf(dragCol);
    const iC = shownColumns.indexOf(c);
    if ((iC > iD && x < mid) || (iC < iD && x > mid)) return;
    const next = shownColumns.filter((col) => col !== dragCol);
    next.splice(next.indexOf(c) + (iC > iD ? 1 : 0), 0, dragCol);
    setPreviewOrder(next);
  };

  const onTableDrop = (e) => {
    if (!dragCol) return;
    e.preventDefault(); // also stops the header text landing in a cell
    if (previewOrder) setColOrder((o) => ({ ...o, [activeType]: previewOrder }));
  };

  const onColDragEnd = () => {
    setDragCol(null);
    setPreviewOrder(null);
  };

  // FLIP: when the column order changes, start each moved column's cells at
  // their old x and transition them to the new spot.
  useLayoutEffect(() => {
    const t = tableRef.current;
    if (!t) return;
    const pos = {};
    t.querySelectorAll("th[data-col]").forEach((th) => { pos[th.dataset.col] = th.offsetLeft; });
    const key = shownColumns.join("|");
    if (colOrderKeyRef.current && colOrderKeyRef.current !== key) {
      const prev = colPosRef.current;
      const moved = Object.keys(pos).filter((c) => prev[c] != null && prev[c] !== pos[c]);
      const cells = (c) => t.querySelectorAll(`[data-col="${CSS.escape(c)}"]`);
      moved.forEach((c) => cells(c).forEach((el) => {
        el.style.transition = "none";
        el.style.transform = `translateX(${prev[c] - pos[c]}px)`;
      }));
      void t.offsetWidth; // commit the start position before animating
      moved.forEach((c) => cells(c).forEach((el) => {
        el.style.transition = "transform 220ms cubic-bezier(0.2, 0.8, 0.2, 1)";
        el.style.transform = "";
      }));
    }
    colOrderKeyRef.current = key;
    colPosRef.current = pos;
    t.querySelectorAll("[data-col]").forEach((el) =>
      el.classList.toggle("col-dragging", el.dataset.col === dragCol)
    );
  });

  const resetColumns = () => setColOrder((o) => { const n = { ...o }; delete n[activeType]; return n; });
  const visibleRowIdxs = typeGroups[activeType] || [];

  const [theme, setTheme] = useState(
    () => localStorage.getItem("theme") || "system"
  );
  const [concurrency, setConcurrency] = useState(() => {
    const n = parseInt(localStorage.getItem("concurrency"), 10);
    return Number.isFinite(n) && n >= 1 && n <= 100 ? n : 5;
  });
  const [engine, setEngine] = useState("gemini");
  const [geminiModels, setGeminiModels] = useState([]);
  const [geminiModel, setGeminiModel] = useState("");
  const [geminiStatus, setGeminiStatus] = useState(null); // null | "checking" | "ok" | "no-key" | "error"
  const [geminiError, setGeminiError] = useState("");
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [geminiKeyInfo, setGeminiKeyInfo] = useState(null); // {key_set, masked, source}
  const [geminiKeyInput, setGeminiKeyInput] = useState("");
  const [geminiSavingKey, setGeminiSavingKey] = useState(false);
  const [geminiKeyError, setGeminiKeyError] = useState("");
  const [logs, setLogs] = useState([]);
  const [devMode, setDevMode] = useState(false);
  // Opened through a tunnel (ngrok) rather than on the computer running the app:
  // desktop actions (Browse, Open) and remote-access settings are host-only.
  const [remoteMode, setRemoteMode] = useState(false);
  const [remotePwSet, setRemotePwSet] = useState(null);
  const [remotePwShow, setRemotePwShow] = useState(false);
  // Developer mode: reveals the advanced Settings sections. Toggled by
  // tapping the Settings title 5 times in quick succession.
  const [devOptions, setDevOptions] = useState(() => localStorage.getItem("pdfxl_dev_options") === "1");
  const settingsTaps = useRef({ n: 0, t: 0 });
  const [remotePwInput, setRemotePwInput] = useState("");
  const [remotePwError, setRemotePwError] = useState("");
  const [taskHistory, setTaskHistory] = useState(() => {
    try {
      const saved = JSON.parse(localStorage.getItem("pdfxl_task_history") || "[]");
      return Array.isArray(saved) ? saved : [];
    } catch {
      return [];
    }
  });
  const [historyOpen, setHistoryOpen] = useState(false);
  const [usageOpen, setUsageOpen] = useState(false);
  const [usage, setUsage] = useState(null); // model → {used, limits, retry_in}
  // Set once a saved task's results have been loaded into the table — locks
  // the uploader until "Start New Task" explicitly clears it.
  const [loadedTaskId, setLoadedTaskId] = useState(null);
  // The task (batch of uploads) currently being built by live extraction.
  // A ref, not state: extractOne reads/writes it from async callbacks where a
  // stale state closure would silently drop results into the wrong task.
  const currentTaskRef = useRef(null);
  const [preview, setPreview] = useState(null); // {url, x, y, col, loading}
  const [errorHover, setErrorHover] = useState(null); // { text, x, y }
  const [docModal, setDocModal] = useState(null); // {rowIdx, page, pages, edits}
  const fileInput = useRef(null);
  const folderInput = useRef(null);
  const hoverTimer = useRef(null);
  const toastTimer = useRef(null);
  const logBodyRef = useRef(null);
  // Latest queue, for async workers that must see removals made mid-run.
  const queueRef = useRef(queue);
  queueRef.current = queue;

  useEffect(() => {
    saveLocal("concurrency", String(concurrency));
  }, [concurrency]);

  // History can outgrow the ~5 MB localStorage quota; drop the oldest tasks
  // from what's persisted until it fits rather than failing every save.
  // Debounced: cell edits change history on every keystroke.
  useEffect(() => {
    const t = setTimeout(() => {
      for (let h = taskHistory; h.length; h = h.slice(Math.ceil(h.length / 4))) {
        if (saveLocal("pdfxl_task_history", JSON.stringify(h))) return;
      }
      saveLocal("pdfxl_task_history", "[]");
    }, 400);
    return () => clearTimeout(t);
  }, [taskHistory]);

  // Write a table edit back to the row's saved task: merge `patch` into it,
  // or remove the row when patch is null. Rows are matched by their _rid.
  const patchHistoryRow = (row, patch) => {
    if (!row?._taskId || row._rid == null) return;
    setTaskHistory((h) =>
      h.map((t) => {
        if (t.id !== row._taskId || !Array.isArray(t.rows)) return t;
        const rows = patch
          ? t.rows.map((r) => (r._rid === row._rid ? { ...r, ...historyRow(patch) } : r))
          : t.rows.filter((r) => r._rid !== row._rid);
        return { ...t, rows };
      })
    );
  };

  useEffect(() => {
    saveLocal("theme", theme);
    const mql = window.matchMedia("(prefers-color-scheme: dark)");
    const apply = () => {
      const resolved =
        theme === "system" ? (mql.matches ? "dark" : "light") : theme;
      document.documentElement.setAttribute("data-theme", resolved);
    };
    apply();
    if (theme === "system") {
      mql.addEventListener("change", apply);
      return () => mql.removeEventListener("change", apply);
    }
  }, [theme]);

  const cycleTheme = () =>
    setTheme((t) => THEME_ORDER[(THEME_ORDER.indexOf(t) + 1) % THEME_ORDER.length]);

  // On mount: probe Gemini, so its engine button only appears
  // once we know a valid key is configured.
  useEffect(() => { checkGemini(); }, []);

  // On mount: ask the backend whether this is a dev (source) run or a packaged
  // production build. The debug logs panel only makes sense for the former.
  useEffect(() => {
    fetch("/api/app-info")
      .then((res) => res.json())
      .then((data) => { setDevMode(!!data.dev); setRemoteMode(!!data.remote); })
      .catch(() => {}); // stay hidden (production-safe default) on any failure
  }, []);

  // ── Auto-extract from a watched folder (runs on the server) ─────────────
  const [watch, setWatch] = useState(null);
  const [watchFolderText, setWatchFolderText] = useState("");
  const [watchExcelText, setWatchExcelText] = useState("");
  const [watchBusy, setWatchBusy] = useState(false);

  const fullColumnOrder = () =>
    Object.fromEntries(
      [["Insurance", INSURANCE_COLUMNS], ["Vehicle Fitness", FITNESS_COLUMNS]].map(([t, base]) => {
        const saved = (colOrder[t] || []).filter((c) => base.includes(c));
        return [t, [...saved, ...base.filter((c) => !saved.includes(c))]];
      })
    );

  const applyWatch = (data, syncText) => {
    setWatch(data);
    if (syncText) {
      setWatchFolderText(data.folder || "");
      setWatchExcelText(data.excel || "");
    }
  };

  const loadWatch = async (syncText = false) => {
    try {
      const { data } = await fetchJson("/api/watch");
      applyWatch(data, syncText);
    } catch {
      // server unreachable — the next poll tries again
    }
  };

  const updateWatch = async (changes) => {
    setWatchBusy(true);
    try {
      const { res, data } = await postJson("/api/watch", changes);
      if (!res.ok) throw new Error(data.error || "Could not update folder watch");
      // Only re-sync the path fields when this call changed a path — a model or
      // column-order sync must not overwrite text the user is typing.
      applyWatch(data, "folder" in changes || "excel" in changes);
      return true;
    } catch (err) {
      flash(err.message, "error");
      setWatchFolderText(watch?.folder || "");
      setWatchExcelText(watch?.excel || "");
      return false;
    } finally {
      setWatchBusy(false);
    }
  };

  const [pickingKind, setPickingKind] = useState(null);
  const pickWatchPath = async (kind) => {
    if (pickingKind) return;
    setPickingKind(kind);
    try {
      const { res, data } = await postJson("/api/watch/pick", { kind });
      if (!res.ok) throw new Error(data.error || "Picker failed");
      if (data.path) await updateWatch(kind === "folder" ? { folder: data.path } : { excel: data.path });
    } catch (err) {
      flash(err.message, "error");
    } finally {
      setPickingKind(null);
    }
  };

  const toggleWatch = () =>
    updateWatch(
      watch?.enabled
        ? { enabled: false }
        : { enabled: true, model: geminiModel, column_order: fullColumnOrder() }
    );

  const openWatchTarget = async (what) => {
    try {
      const { res, data } = await postJson("/api/watch/open", { what });
      if (!res.ok) throw new Error(data.error || "Could not open it");
    } catch (err) {
      flash(err.message, "error");
    }
  };

  const retryWatchFailed = async () => {
    try {
      const { data } = await fetchJson("/api/watch/retry", { method: "POST" });
      applyWatch(data, false);
    } catch (err) {
      flash(err.message, "error");
    }
  };

  useEffect(() => { loadWatch(true); }, []);
  // Poll while watching (fast) or idle (slow, to pick up changes from elsewhere).
  useEffect(() => {
    const t = setInterval(() => loadWatch(false), watch?.enabled ? 2500 : 15000);
    return () => clearInterval(t);
  }, [watch?.enabled]);
  // Keep the watcher on the model / column order chosen in the UI.
  useEffect(() => {
    if (watch?.enabled && geminiModel && watch.model !== geminiModel) updateWatch({ model: geminiModel });
  }, [geminiModel, watch?.enabled]);
  useEffect(() => {
    if (watch?.enabled) updateWatch({ column_order: fullColumnOrder() });
  }, [JSON.stringify(colOrder)]);

  const applyGeminiStatus = (data) => {
    if (data.ok) {
      setGeminiModels(data.models || []);
      fetchUsage((data.models || []).map((m) => m.name));
      setGeminiModel((m) => m || pickDefaultModel(data.models));
      setGeminiStatus("ok");
      return;
    }
    setGeminiError(data.error || "Gemini not reachable");
    setGeminiStatus(data.key_set ? "error" : "no-key");
  };

  const fetchUsage = async (names) => {
    const list = names || geminiModels.map((m) => m.name);
    if (!list.length) return;
    try {
      const { data } = await fetchJson(`/api/gemini/usage?models=${encodeURIComponent(list.join(","))}`);
      setUsage(data.models || null);
    } catch {
      // usage display is best-effort
    }
  };

  // Live-refresh the usage panel while it's open (per-minute counts decay).
  useEffect(() => {
    if (!usageOpen) return;
    fetchUsage();
    const t = setInterval(fetchUsage, 5000);
    return () => clearInterval(t);
  }, [usageOpen, geminiModels]);

  // refresh=true bypasses the server's cached model list (each fresh probe
  // spends one request per model against the daily quota).
  const checkGemini = async (refresh = false) => {
    setGeminiStatus("checking");
    setGeminiError("");
    try {
      const { data } = await fetchJson("/api/gemini/status" + (refresh ? "?refresh=1" : ""));
      applyGeminiStatus(data);
    } catch (err) {
      setGeminiError(err.message);
      setGeminiStatus("error");
    }
  };

  const openSettings = async () => {
    setSettingsOpen(true);
    setGeminiKeyError("");
    setGeminiKeyInput("");
    setRemotePwInput("");
    setRemotePwShow(false);
    setRemotePwError("");
    try {
      const { data } = await fetchJson("/api/gemini/key");
      setGeminiKeyInfo(data);
    } catch (err) {
      setGeminiKeyInfo(null);
      setGeminiKeyError(err.message);
    }
    if (!remoteMode) {
      try {
        const { res, data } = await fetchJson("/api/remote-password");
        // The generated password (if still in use) is pre-filled, ready to Save.
        if (res.ok) { setRemotePwSet(!!data.set); setRemotePwInput(data.generated || ""); }
      } catch {
        setRemotePwSet(null);
      }
    }
  };

  const tapSettingsTitle = () => {
    const now = Date.now();
    const taps = settingsTaps.current;
    taps.n = now - taps.t < 1500 ? taps.n + 1 : 1;
    taps.t = now;
    if (taps.n < 5) return;
    taps.n = 0;
    const on = !devOptions;
    setDevOptions(on);
    saveLocal("pdfxl_dev_options", on ? "1" : "0");
    flash(on ? "Developer mode on." : "Developer mode off.", "info");
  };

  const updateRemotePassword = async (password) => {
    setRemotePwError("");
    try {
      const { res, data } = password == null
        ? await fetchJson("/api/remote-password", { method: "DELETE" })
        : await postJson("/api/remote-password", { password });
      if (!res.ok) throw new Error(data.error || "Could not update the password");
      setRemotePwSet(!!data.set);
      if (!data.set) setRemotePwInput("");
      flash(data.set ? "Remote-access password saved." : "Remote access turned off.", "info");
    } catch (err) {
      setRemotePwError(err.message);
    }
  };

  const saveGeminiKey = async () => {
    const key = geminiKeyInput.trim();
    if (!key) return;
    setGeminiSavingKey(true);
    setGeminiKeyError("");
    try {
      const { data } = await fetchJson("/api/gemini/key", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ api_key: key }),
      });
      if (data.ok) {
        setGeminiKeyInput("");
        setGeminiKeyInfo({ key_set: data.key_set, masked: data.masked, source: data.source });
        applyGeminiStatus(data);
        flash("Gemini API key saved.", "info");
      } else {
        setGeminiKeyError(data.error || "Key was rejected");
      }
    } catch (err) {
      setGeminiKeyError(err.message);
    } finally {
      setGeminiSavingKey(false);
    }
  };

  const removeGeminiKey = async () => {
    setGeminiKeyError("");
    try {
      const { data } = await fetchJson("/api/gemini/key", { method: "DELETE" });
      if (!data.ok) {
        setGeminiKeyError(data.error || "Could not remove key");
        return;
      }
      setGeminiKeyInfo({ key_set: data.key_set, masked: data.masked, source: data.source });
      // Env-var keys survive removal of the saved one, so re-probe instead of
      // assuming Gemini is now unconfigured.
      setGeminiModel("");
      setGeminiModels([]);
      checkGemini();
      flash("Saved Gemini API key removed.", "info");
    } catch (err) {
      setGeminiKeyError(err.message);
    }
  };


  // SSE log stream — dev builds only. Every line re-renders the whole app, so
  // don't subscribe when the panel isn't shown.
  useEffect(() => {
    if (!devMode) return;
    const es = new EventSource("/api/logs");
    es.onmessage = (e) => {
      setLogs((l) => [...l.slice(-99), e.data]);
    };
    return () => es.close();
  }, [devMode]);

  // Keep the newest line in view by scrolling the panel itself —
  // scrollIntoView would also scroll the page down to the panel on every line.
  useEffect(() => {
    const el = logBodyRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [logs]);

  // Re-probe Gemini after an error ("no-key" waits for the user), backing off
  // 10 s → 5 min. Retrying immediately looped forever on a bad key or while
  // offline: each failure set "error", which fired this effect again.
  const geminiRetries = useRef(0);
  useEffect(() => {
    if (geminiStatus === "ok") geminiRetries.current = 0;
    if (geminiStatus !== "error") return;
    const delay = Math.min(300000, 10000 * 2 ** geminiRetries.current++);
    const t = setTimeout(() => checkGemini(), delay);
    return () => clearTimeout(t);
  }, [geminiStatus]);

  // If user changes the model, retry any failed items
  useEffect(() => {
    if (geminiModel) {
      setQueue((q) => {
        let changed = false;
        const nextQ = q.map((it) => {
          if (it.status === "error") {
            changed = true;
            return { ...it, status: "pending", error: null };
          }
          return it;
        });
        return changed ? nextQ : q;
      });
    }
  }, [geminiModel]);

  useEffect(() => {
    if (folderInput.current) {
      folderInput.current.setAttribute("webkitdirectory", "");
      folderInput.current.setAttribute("directory", "");
      folderInput.current.setAttribute("mozdirectory", "");
    }
  }, []);

  const flash = (msg, kind = "info") => {
    setToast({ msg, kind });
    // Restart the timer so an older toast's timeout can't hide a newer toast early.
    clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(null), 4000);
  };

  const addFiles = useCallback((fileList) => {
    if (geminiStatus !== "ok") {
      flash("Waiting for Gemini models to load — try again in a moment.", "error");
      return;
    }
    if (loadedTaskId) {
      flash("You're viewing a saved task — start a new task to upload more files.", "error");
      return;
    }
    const pdfs = Array.from(fileList).filter((f) =>
      f.name.toLowerCase().endsWith(".pdf")
    );
    if (!pdfs.length) {
      flash("No PDF files in that drop.", "error");
      return;
    }
    // All files dropped before "Start New Task" belong to one task entry,
    // logged as a single history record keyed by when the task began.
    if (!currentTaskRef.current) {
      const task = {
        id: uid(),
        timestamp: Date.now(),
        rows: [],
        doneCount: 0,
        errorCount: 0,
        errors: [],
      };
      currentTaskRef.current = task;
      setTaskHistory((h) => [...h, task].slice(-HISTORY_LIMIT));
    }
    const taskId = currentTaskRef.current.id;
    setQueue((q) => [
      ...q,
      ...pdfs.map((f) => ({
        id: uid(),
        name: f.name,
        file: f,
        status: "pending",
        taskId,
      })),
    ]);
  }, [geminiStatus, loadedTaskId]);

  const onDrop = (e) => {
    e.preventDefault();
    setDragging(false);
    if (e.dataTransfer.files?.length) addFiles(e.dataTransfer.files);
  };

  const setItemStatus = (id, status, error, usedModel) =>
    setQueue((q) =>
      q.map((it) => (it.id === id ? { ...it, status, error, usedModel: usedModel !== undefined ? usedModel : it.usedModel } : it))
    );

  const extractOne = async (item, orderIdx) => {
    setItemStatus(item.id, "reading");

    // Chosen model first, then the rest as fallbacks for retryable failures
    // (rate limit, overloaded, unknown model — the server flags these).
    const modelsToTry = [geminiModel, ...geminiModels.map((m) => m.name).filter((n) => n !== geminiModel)];

    let lastErr = null;
    let workedModel = null;
    let resultRow = null;

    for (const model of modelsToTry) {
      setItemStatus(item.id, "reading", null, model); // show the model in use live
      const fd = new FormData();
      fd.append("file", item.file, item.name);
      if (model) fd.append("model", model);
      let res, data;
      try {
        ({ res, data } = await fetchJson("/api/extract", { method: "POST", body: fd }));
      } catch (err) {
        lastErr = err; // server unreachable — another model won't help
        break;
      }
      if (!res.ok) {
        lastErr = new Error(data.error || "Extraction failed");
        if (data.retryable) continue;
        break;
      }
      resultRow = { ...data.row, _qidx: orderIdx, _qid: item.id, _rid: item.id, _taskId: item.taskId };
      const row = resultRow;
      setRows((r) =>
        [...r.filter((x) => x._qid !== item.id), row].sort(
          (a, b) => (a._qidx ?? 0) - (b._qidx ?? 0)
        )
      );
      workedModel = model;
      break;
    }

    if (workedModel) {
      setItemStatus(item.id, "done", null, workedModel);
    } else {
      setItemStatus(item.id, "error", lastErr?.message || "Failed");
    }

    // Fold this file's outcome into its task's single history entry — kept
    // in localStorage so the whole batch survives a reload, findable by the
    // date/time the task began. Matched by the taskId captured when the file
    // was queued, not by "the current task", so a result that lands after
    // "Start New Task" was clicked still updates the task it actually
    // belongs to instead of a wrong/nonexistent one.
    setTaskHistory((h) =>
      h.map((t) => {
        if (t.id !== item.taskId) return t;
        const cleanRow = resultRow ? historyRow(resultRow) : null;
        return {
          ...t,
          rows: cleanRow ? [...t.rows, cleanRow] : t.rows,
          doneCount: t.doneCount + (workedModel ? 1 : 0),
          errorCount: t.errorCount + (workedModel ? 0 : 1),
          errors: workedModel
            ? t.errors
            : [...t.errors, { name: item.name, message: lastErr?.message || "Failed" }],
        };
      })
    );
  };

  const runAll = async () => {
    // Only process files still pending. Failed files stay in "error" until the
    // user hits Retry on their card, which flips them back to pending.
    const targets = queue.filter((it) => it.status === "pending");
    if (!targets.length) return;
    setBusy(true);
    // Row order follows each file's position in the queue.
    const order = new Map(queue.map((it, i) => [it.id, i]));
    // Gemini is cloud API — concurrency is user-configurable (Settings), capped at 100.
    const limit = Math.min(100, Math.max(1, concurrency || 1));
    let next = 0;
    const worker = async () => {
      while (next < targets.length) {
        const item = targets[next++];
        // Skip files the user removed (or cleared) after this run started.
        const live = queueRef.current.find((it) => it.id === item.id);
        if (!live || live.status !== "pending") continue;
        await extractOne(item, order.get(item.id) ?? 0);
      }
    };
    await Promise.all(
      Array.from({ length: Math.min(limit, targets.length) }, worker)
    );
    setBusy(false);
    fetchUsage();
    flash("Done processing.", "info");
  };

  // Extraction starts automatically as soon as files land in the queue —
  // no Extract button. The busy guard keeps a second run from starting while
  // one is in flight; when it finishes, this re-fires and drains any files
  // added in the meantime.
  useEffect(() => {
    if (!busy && queue.some((it) => it.status === "pending")) runAll();
  }, [queue, busy]);

  useEffect(() => {
    if (!tableWrapRef.current) return;
    tableWrapRef.current.querySelectorAll("textarea.cell").forEach(autoGrowCell);
  }, [rows]);

  const removeItem = (id) => {
    setQueue((q) => q.filter((it) => it.id !== id));
  };

  // Clears the working queue/table, drops any loaded saved task, and resets
  // the current task so the next upload starts a fresh history entry.
  const startNewTask = () => {
    setQueue([]);
    setRows([]);
    setLoadedTaskId(null);
    currentTaskRef.current = null;
  };

  const restoreTaskToTable = (task) => {
    // Older history rows have no _rid; give them one (and save it) so edits
    // made now can be written back to this task.
    const rows = (task.rows || []).map((r) => (r._rid == null ? { ...r, _rid: uid() } : r));
    if (rows.some((r, i) => r !== task.rows?.[i])) {
      setTaskHistory((h) => h.map((t) => (t.id === task.id ? { ...t, rows } : t)));
    }
    setQueue([]);
    setRows(rows.map((r, i) => ({ ...r, _qidx: i, _taskId: task.id })));
    setLoadedTaskId(task.id);
    currentTaskRef.current = null;
    setHistoryOpen(false);
    const errorCount = task.errorCount ?? 0;
    flash(
      `Loaded ${rows.length} result${rows.length === 1 ? "" : "s"}` +
        (errorCount ? ` (${errorCount} failed).` : "."),
      "info"
    );
  };

  const editCell = (rowIdx, col, value) => {
    // Policy numbers are stored space-free so the export matches what's shown.
    const next = col === "Policy No." ? formatPolicyNo(value) : value;
    setRows((r) =>
      r.map((row, i) => (i === rowIdx ? { ...row, [col]: next } : row))
    );
    patchHistoryRow(rows[rowIdx], { [col]: next });
  };

  const deleteRow = (rowIdx) => {
    // Drop the file's card too — leaving it "pending" would make the
    // auto-extract effect immediately redo it and resurrect the row.
    const qid = rows[rowIdx]?._qid;
    if (qid) setQueue((q) => q.filter((it) => it.id !== qid));
    patchHistoryRow(rows[rowIdx], null);
    setRows((r) => r.filter((_, i) => i !== rowIdx));
  };

  const copyAllData = async () => {
    if (!rows.length) return flash("No results to copy.", "error");
    // When the batch is mixed, only the active tab's rows share currentColumns
    // — copying the other type's rows against these columns would misalign.
    const visibleRows = visibleRowIdxs.map((i) => rows[i]);
    const copyCols = currentColumns.filter((c) => c !== "Source File");
    try {
      await navigator.clipboard.writeText(rowsToTsv(visibleRows, copyCols));
      flash(`Copied ${visibleRows.length} rows to clipboard.`, "info");
    } catch {
      flash("Could not copy to clipboard.", "error");
    }
  };

  const clearHistory = () => {
    if (!window.confirm("Clear all task history? This cannot be undone.")) return;
    setTaskHistory([]);
    startNewTask();
  };

  const formatHistoryTime = (ts) => new Date(ts).toLocaleString();

  const copyError = async (text) => {
    try {
      await navigator.clipboard.writeText(text);
      flash("Error copied to clipboard.", "info");
    } catch {
      flash("Could not copy to clipboard.", "error");
    }
  };

  // ── PDF hover preview ──────────────────────────────────────────────────
  // A located field carries {page, bbox}. On hover we show a zoomed, highlighted
  // crop of the source PDF so the user can verify the extracted value at a glance.
  const previewUrl = (row, loc) => {
    const [x0, top, x1, bottom] = loc.bbox;
    const q = new URLSearchParams({ doc_id: row._doc_id, page: loc.page, x0, top, x1, bottom });
    return `/api/preview?${q.toString()}`;
  };

  const clampPoint = (x, y) => ({
    // popover is ~380×260; nudge it back inside the viewport near the edges
    x: Math.min(x + 18, window.innerWidth - 396),
    y: Math.min(y + 18, window.innerHeight - 272),
  });

  const showPreview = (e, row, col) => {
    const loc = row._locations?.[col];
    if (!row._doc_id || !loc) return;
    const url = previewUrl(row, loc);
    const { x, y } = clampPoint(e.clientX, e.clientY);
    clearTimeout(hoverTimer.current);
    hoverTimer.current = setTimeout(
      () => setPreview({ url, x, y, col, loading: true }),
      220
    );
  };

  const movePreview = (e) => {
    setPreview((p) => (p ? { ...p, ...clampPoint(e.clientX, e.clientY) } : p));
  };

  const hidePreview = () => {
    clearTimeout(hoverTimer.current);
    setPreview(null);
  };

  const showErrorHover = (e, text) => {
    setErrorHover({ text, x: e.clientX, y: e.clientY });
  };
  const moveErrorHover = (e) => {
    setErrorHover((p) => (p ? { ...p, x: e.clientX, y: e.clientY } : p));
  };
  const hideErrorHover = () => {
    setErrorHover(null);
  };

  // ── Full-screen PDF verify modal ────────────────────────────────────────
  const docModalPageRefs = useRef({});
  const docModalDrag = useRef(null);
  const docModalWrapRef = useRef(null);

  // Rows that can be opened in the verify modal, in table order — the set the
  // prev/next arrows step through. Scoped to the active tab so stepping
  // through a mixed batch doesn't jump between document types mid-review.
  const docRowIdxs = useMemo(
    () => visibleRowIdxs.filter((i) => rows[i]._doc_id),
    [visibleRowIdxs, rows]
  );

  const openDocModal = (rowIdx, zoom = 1) => {
    const row = rows[rowIdx];
    if (!row?._doc_id) return;
    const pages = [...new Set(Object.values(row._locations || {}).map((l) => l.page))].sort((a, b) => a - b);
    const edits = {};
    currentColumns.forEach((c) => { edits[c] = c === "Policy No." ? formatPolicyNo(row[c]) : row[c] ?? ""; });
    docModalPageRefs.current = {};
    setDocModal({ rowIdx, pages, edits, zoom, selectedField: null });
  };

  const closeDocModal = () => setDocModal(null);

  const applyDocEdits = (m) => {
    setRows((r) => r.map((row, i) => (i === m.rowIdx ? { ...row, ...m.edits } : row)));
    patchHistoryRow(rows[m.rowIdx], m.edits);
  };

  // Step to the previous/next document, keeping any edits made on this one.
  const docModalPos = docModal ? docRowIdxs.indexOf(docModal.rowIdx) : -1;
  const stepDocModal = (dir) => {
    if (!docModal) return;
    const next = docRowIdxs[docModalPos + dir];
    if (next === undefined) return;
    applyDocEdits(docModal);
    openDocModal(next, docModal.zoom);
  };

  // Fresh document → start at the top of the page stack.
  useEffect(() => {
    const wrap = docModalWrapRef.current;
    if (wrap) { wrap.scrollTop = 0; wrap.scrollLeft = 0; }
  }, [docModal?.rowIdx]);

  // Arrow keys navigate; Esc closes. Ignored while typing in a field.
  useEffect(() => {
    if (!docModal) return;
    const onKey = (e) => {
      if (e.key === "Escape") { closeDocModal(); return; }
      const tag = e.target?.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA" || e.target?.isContentEditable) return;
      if (e.key === "ArrowLeft") { e.preventDefault(); stepDocModal(-1); }
      else if (e.key === "ArrowRight") { e.preventDefault(); stepDocModal(1); }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  const renderPageUrl = (row, page, selectedField) => {
    const q = new URLSearchParams({
      doc_id: row._doc_id,
      page,
      locations: JSON.stringify(row._locations || {}),
    });
    if (selectedField) q.set("selected", selectedField);
    return `/api/render-page?${q.toString()}`;
  };

  // Selecting a field scrolls its page into view and highlights it.
  const selectDocModalField = (col) => {
    setDocModal((m) => (m ? { ...m, selectedField: col } : m));
    const row = rows[docModal?.rowIdx];
    const loc = row?._locations?.[col];
    const el = loc ? docModalPageRefs.current[loc.page] : null;
    if (el) el.scrollIntoView({ behavior: "smooth", block: "start" });
  };

  const ZOOM_MIN = 1;
  const ZOOM_MAX = 3;
  const ZOOM_STEP = 0.25;
  const zoomDocModal = (delta) => {
    setDocModal((m) =>
      m ? { ...m, zoom: Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, +(m.zoom + delta).toFixed(2))) } : m
    );
  };
  const resetZoomDocModal = () => setDocModal((m) => (m ? { ...m, zoom: 1 } : m));

  // Drag-to-pan the PDF view (useful once zoomed in, or to scroll sideways).
  const onDocModalMouseDown = (e) => {
    if (e.button !== 0) return;
    const wrap = e.currentTarget;
    docModalDrag.current = {
      startX: e.clientX,
      startY: e.clientY,
      scrollLeft: wrap.scrollLeft,
      scrollTop: wrap.scrollTop,
    };
  };
  const onDocModalMouseMove = (e) => {
    if (!docModalDrag.current) return;
    e.preventDefault();
    const wrap = e.currentTarget;
    const d = docModalDrag.current;
    wrap.scrollLeft = d.scrollLeft - (e.clientX - d.startX);
    wrap.scrollTop = d.scrollTop - (e.clientY - d.startY);
  };
  const endDocModalDrag = () => {
    docModalDrag.current = null;
  };

  const submitDocModal = () => {
    if (!docModal) return;
    applyDocEdits(docModal);
    flash("Row updated.", "info");
    setDocModal(null);
  };

  const cellHoverProps = (row, col) =>
    row._doc_id && row._locations?.[col]
      ? {
          onMouseEnter: (e) => showPreview(e, row, col),
          onMouseMove: movePreview,
          onMouseLeave: hidePreview,
        }
      : {};

  const counts = useMemo(() => {
    const c = { pending: 0, reading: 0, done: 0, error: 0 };
    queue.forEach((it) => (c[it.status] = (c[it.status] || 0) + 1));
    return c;
  }, [queue]);

  return (
    <div className="app">
      <header className="topbar">
        <div className="brand">
          <div>
            <div className="title-row">
              <h1>Insurance Policy Extractor</h1>
              <span className="offline-pill"><Icon name="dot" size={8} /> Local only</span>
            </div>
            <p className="sub">Offline PDF → Excel. Nothing leaves your machine.</p>
          </div>
        </div>
        <div className="topbar-right">
          <button
            className="theme-toggle"
            onClick={cycleTheme}
            title={`Theme: ${THEME_META[theme].label} (click to change)`}
          >
            <Icon name={THEME_META[theme].icon} className="t-icon" />
            {THEME_META[theme].label}
          </button>
          <button className="theme-toggle" onClick={() => setHistoryOpen(true)} title="Task history">
            <Icon name="history" className="t-icon" />
            History
          </button>
          <button className="theme-toggle" onClick={openSettings} title="Settings">
            <Icon name="settings" className="t-icon" />
            Settings
          </button>
        </div>
      </header>

      {/* Add PDFs section — full width */}
      <section className="card add-section">
        <div className="section-head">
          <h2>1 · Add policy PDFs</h2>
          <div className="engine-bar">
            <span className="engine-label">Engine: Gemini (Google AI)</span>
            <div className="ollama-config" style={{ marginLeft: "12px" }}>
              {geminiStatus === "checking" && <span className="muted">Checking…</span>}
              {geminiStatus === "no-key" && (
                <span className="gemini-key-row">
                  <span className="ollama-err"><Icon name="alert-circle" /> No API key</span>
                  <button className="key-save-btn" onClick={openSettings}>
                    <Icon name="settings" size={13} /> Add key in Settings
                  </button>
                </span>
              )}
              {geminiStatus === "error" && (
                <span className="ollama-err" title={geminiError}>
                  <Icon name="alert-circle" /> {geminiError || "Not reachable"}
                  <button className="retry-btn" onClick={() => checkGemini(true)}>Retry</button>
                </span>
              )}
              {geminiStatus === "ok" && (
                <>
                  <ModelDropdown
                    models={geminiModels}
                    value={geminiModel}
                    onChange={setGeminiModel}
                    disabled={!!loadedTaskId}
                    usage={usage}
                    onOpen={() => fetchUsage()}
                  />
                  <button className="key-save-btn usage-btn" onClick={() => setUsageOpen(true)} title="Gemini usage and limits per model">
                    <Icon name="gauge" size={13} /> Usage
                  </button>
                  <span className="muted engine-cloud-note" title="The Gemini engine sends document contents to Google's API.">
                    <Icon name="cloud" size={13} /> sends PDFs to Google
                  </span>
                </>
              )}
            </div>
          </div>
        </div>

        <div
          className={"dropzone" + (dragging ? " active" : "") + (geminiStatus !== "ok" || loadedTaskId ? " locked" : "")}
          onDragOver={(e) => { e.preventDefault(); if (geminiStatus === "ok" && !loadedTaskId) setDragging(true); }}
          onDragLeave={() => setDragging(false)}
          onDrop={onDrop}
          onClick={(e) => { if (!e.defaultPrevented && geminiStatus === "ok" && !loadedTaskId) fileInput.current?.click(); }}
        >
          <div className="dz-icon"><Icon name="upload" size={26} strokeWidth={1.75} /></div>
          <div className="dz-text">
            {loadedTaskId ? (
              <>
                <strong>Viewing a saved task</strong>
                <div className="muted">Start a new task to upload more files.</div>
                <button
                  className="dz-folder-btn"
                  onClick={(e) => { e.preventDefault(); e.stopPropagation(); startNewTask(); }}
                >
                  <Icon name="square-plus" /> Start New Task
                </button>
              </>
            ) : geminiStatus === "ok" ? (
              <>
                <strong>Drag &amp; drop PDFs here</strong>
                <div className="muted">or click to pick files</div>
                <button
                  className="dz-folder-btn"
                  onClick={(e) => { e.preventDefault(); e.stopPropagation(); folderInput.current?.click(); }}
                >
                  <Icon name="folder" /> Pick a folder
                </button>
              </>
            ) : (
              <div className="muted">Waiting for Gemini models to load…</div>
            )}
          </div>
        </div>

        {/* hidden native pickers */}
        <input
          ref={fileInput}
          type="file"
          accept="application/pdf"
          multiple
          hidden
          disabled={geminiStatus !== "ok" || !!loadedTaskId}
          onChange={(e) => { if (e.target.files) addFiles(e.target.files); e.target.value = ""; }}
        />
        <input
          ref={folderInput}
          type="file"
          hidden
          disabled={geminiStatus !== "ok" || !!loadedTaskId}
          onChange={(e) => { if (e.target.files) addFiles(e.target.files); e.target.value = ""; }}
        />

        {/* File grid */}
        {queue.length > 0 && (
          <div className="queue-row">
            <div className="file-grid">
              {queue.map((it) => (
                <div key={it.id} className={`file-box status-${it.status}`}>
                  <button className="file-box-x" onClick={() => removeItem(it.id)} title="Remove"><Icon name="x" /></button>
                  <div className="file-box-icon"><Icon name="file" size={18} strokeWidth={1.75} /></div>
                  <div className="file-box-body">
                    <div className="file-box-name" title={it.name}>{it.name}</div>
                    {it.usedModel && it.status !== "pending" && (
                      <div className={`file-box-model model-${it.status}`}>
                        {it.status === "reading" ? "Running: " : it.status === "error" ? "Failed on: " : "Model: "}
                        {it.usedModel}
                      </div>
                    )}
                    {it.error && (
                      <div className="file-box-error-wrap">
                        <div
                          className="file-box-error"
                          onMouseEnter={(e) => showErrorHover(e, it.error)}
                          onMouseMove={moveErrorHover}
                          onMouseLeave={hideErrorHover}
                        >
                          {it.error}
                        </div>
                      </div>
                    )}
                    {it.status === "error" && (
                      <div className="error-actions">
                        <button className="retry-btn" onClick={() => setItemStatus(it.id, "pending")}>
                          Retry
                        </button>
                        <button
                          className="copy-error-btn"
                          title="Copy error"
                          onClick={() => copyError(it.error)}
                        >
                          <Icon name="copy" size={12} />
                        </button>
                      </div>
                    )}
                  </div>
                </div>
              ))}
            </div>
            <button className="btn ghost queue-clear" onClick={startNewTask} disabled={busy || !queue.length}>
              Clear
            </button>
          </div>
        )}
      </section>

      {/* Auto-extract from folder */}
      <section className="card watch-card">
        <div className="card-head">
          <h2>
            <Icon name="folder" size={15} /> Auto-extract from a folder
            {watch?.enabled && (
              <span className={"watch-pill " + (watch.paused_for || watch.last_error ? "warn" : "on")}>
                <Icon name="dot" size={8} /> {watch.paused_for ? "Paused" : watch.current ? "Extracting" : "Watching"}
              </span>
            )}
          </h2>
          <button
            className={"btn " + (watch?.enabled ? "" : "primary")}
            onClick={toggleWatch}
            disabled={watchBusy || (!watch?.enabled && (!watch?.folder || geminiStatus !== "ok"))}
            title={!watch?.folder ? "Choose a folder first" : geminiStatus !== "ok" ? "Gemini isn't ready" : ""}
          >
            <Icon name={watch?.enabled ? "eye-off" : "eye"} /> {watch?.enabled ? "Stop watching" : "Start watching"}
          </button>
        </div>
        <p className="muted watch-hint">
          New PDFs dropped into this folder are extracted automatically and added to the Excel file — Insurance and
          Vehicle Fitness go to separate sheets. PDFs already listed in the file are skipped. Runs while this app is open.
        </p>
        <div className="watch-grid">
          <label className="watch-label">PDF folder</label>
          <div className="row">
            <input
              className="text-input"
              placeholder="Choose or paste a folder path"
              value={watchFolderText}
              onChange={(e) => setWatchFolderText(e.target.value)}
              onBlur={() => watchFolderText !== (watch?.folder || "") && updateWatch({ folder: watchFolderText })}
              onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
            />
            <button className="btn" onClick={() => pickWatchPath("folder")} disabled={!!pickingKind || remoteMode} title={remoteMode ? HOST_ONLY_TIP : ""}><Icon name="folder" /> {pickingKind === "folder" ? "Opening…" : "Browse"}</button>
            <button className="btn ghost" onClick={() => openWatchTarget("folder")} disabled={!watch?.folder || remoteMode} title={remoteMode ? HOST_ONLY_TIP : "Open folder"}>
              <Icon name="external" />
            </button>
          </div>
          <label className="watch-label">Excel file</label>
          <div className="row">
            <input
              className="text-input"
              placeholder="Defaults to “Extracted Policies.xlsx” in the folder"
              value={watchExcelText}
              onChange={(e) => setWatchExcelText(e.target.value)}
              onBlur={() => watchExcelText !== (watch?.excel || "") && updateWatch({ excel: watchExcelText })}
              onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
            />
            <button className="btn" onClick={() => pickWatchPath("excel")} disabled={!!pickingKind || remoteMode} title={remoteMode ? HOST_ONLY_TIP : ""}><Icon name="file" /> {pickingKind === "excel" ? "Opening…" : "Browse"}</button>
            <button className="btn ghost" onClick={() => openWatchTarget("excel")} disabled={!watch?.excel || remoteMode} title={remoteMode ? HOST_ONLY_TIP : "Open Excel file"}>
              <Icon name="external" />
            </button>
          </div>
        </div>

        {watch?.enabled && (
          <div className="watch-status">
            <div className="watch-line">
              {watch.current ? (
                <>Extracting <strong>{watch.current}</strong> with <code>{watch.current_model}</code></>
              ) : watch.paused_for ? (
                <>Rate-limited on every model — resuming in {watch.paused_for}s</>
              ) : (
                <>Waiting for new PDFs…</>
              )}
              <span className="muted">
                {" "}· {watch.queued} queued · {watch.processed_session} added this session
                {watch.unsaved_rows ? ` · ${watch.unsaved_rows} waiting to be saved` : ""}
              </span>
            </div>
            {watch.last_error && (
              <div className="ollama-err"><Icon name="alert-circle" /> {watch.last_error}</div>
            )}
            {watch.failed?.length > 0 && (
              <div className="watch-failed">
                <span className="ollama-err">
                  <Icon name="alert-circle" /> {watch.failed.length} PDF{watch.failed.length > 1 ? "s" : ""} failed
                </span>
                <button className="retry-btn" onClick={retryWatchFailed}>Retry failed</button>
              </div>
            )}
            {watch.events?.length > 0 && (
              <ul className="watch-events">
                {watch.events.slice(0, 8).map((ev, i) => (
                  <li key={i} className={"ev-" + ev.kind} title={ev.detail}>
                    <Icon name={ev.kind === "done" ? "check" : ev.kind === "paused" ? "pause" : "alert-circle"} size={12} />
                    <span className="ev-time">{new Date(ev.t * 1000).toLocaleTimeString()}</span>
                    <span className="ev-name">{ev.name}</span>
                    <span className="muted ev-detail">
                      {ev.kind === "done" ? `${ev.detail || "Insurance"} · ${ev.model}` : ev.detail}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </div>
        )}
      </section>

      {/* Results */}
      <section className="card results">
        <div className="card-head">
          <h2>2 · Results {rows.length > 0 && <span className="count">({rows.length})</span>}</h2>
          <div className="row output-row">
            <button className="btn ghost" onClick={startNewTask} disabled={busy || (!rows.length && !queue.length)}>
              <Icon name="square-plus" /> Start New Task
            </button>
            {colOrder[activeType] && (
              <button className="btn" onClick={resetColumns} title="Restore the default column order">
                <Icon name="reset" /> Reset columns
              </button>
            )}
            <button className="btn primary" onClick={copyAllData} disabled={busy || !rows.length}>
              <Icon name="copy" /> Copy
            </button>
          </div>
        </div>

        {hasMixedTypes && (
          <div className="result-tabs">
            <button
              className={"result-tab" + (activeType === "Insurance" ? " active" : "")}
              onClick={() => setResultTab("Insurance")}
            >
              Insurance <span className="count">({typeGroups.Insurance.length})</span>
            </button>
            <button
              className={"result-tab" + (activeType === "Vehicle Fitness" ? " active" : "")}
              onClick={() => setResultTab("Vehicle Fitness")}
            >
              Vehicle Fitness <span className="count">({typeGroups["Vehicle Fitness"].length})</span>
            </button>
          </div>
        )}

        {rows.length === 0 ? (
          <div className="empty">Extracted rows will appear here — fully editable before export.</div>
        ) : (
          <div className="table-wrap" ref={tableWrapRef}>
            <table ref={tableRef} onDragOver={onTableDragOver} onDrop={onTableDrop}>
              <thead>
                <tr>
                  <th className="rownum">#</th>
                  {shownColumns.map((c) => (
                    <th
                      key={c}
                      data-col={c}
                      title={(COLUMN_HELP[c] ? COLUMN_HELP[c] + "\n\n" : "") + "Drag to reorder columns"}
                      draggable
                      className="th-drag"
                      onDragStart={(e) => onColDragStart(e, c)}
                      onDragEnd={onColDragEnd}
                    >
                      <span className="th-grip"><Icon name="grip" size={12} /></span>{c}
                    </th>
                  ))}
                  <th></th>
                </tr>
              </thead>
              <tbody>
                {rows.map((row, i) => (
                  rowDocType(row) !== activeType ? null :
                  <tr key={row._qid ?? `r${i}`}>
                    <td className="rownum">{visibleRowIdxs.indexOf(i) + 1}</td>
                    {shownColumns.map((c) => {
                      const raw = row[c] ?? "";
                      const hasLoc = !!(row._doc_id && row._locations?.[c]);
                      const verifyBadge = hasLoc ? (
                        <span className="verify-badge" title="Hover to preview from PDF"><Icon name="search" size={11} /></span>
                      ) : null;
                      const tdClass = (base) =>
                        (base ? base + " " : "") + (hasLoc ? "has-loc" : "");
                      if (AMOUNT_COLS.has(c)) {
                        return (
                          <td key={c} data-col={c} className={tdClass("col-amount")} {...cellHoverProps(row, c)}>
                            <input className="cell cell-amount" value={displayValue(c, raw)} onChange={(e) => editCell(i, c, e.target.value)} />
                            {verifyBadge}
                          </td>
                        );
                      }
                      if (DATE_COLS.has(c)) {
                        return (
                          <td key={c} data-col={c} className={tdClass("col-date")} {...cellHoverProps(row, c)}>
                            <input className="cell cell-date" value={displayValue(c, raw)} onChange={(e) => editCell(i, c, e.target.value)} />
                            {verifyBadge}
                          </td>
                        );
                      }
                      return (
                        <td key={c} data-col={c} className={tdClass("")} {...cellHoverProps(row, c)}>
                          <textarea
                            className="cell"
                            ref={autoGrowCell}
                            value={displayValue(c, raw)}
                            onChange={(e) => editCell(i, c, e.target.value)}
                            onInput={(e) => autoGrowCell(e.target)}
                            rows={1}
                          />
                          {verifyBadge}
                        </td>
                      );
                    })}
                    <td className="row-actions">
                      <div className="row-actions-stack">
                        <button className="x" onClick={() => deleteRow(i)} title="Delete row"><Icon name="x" /></button>
                        {row._doc_id && (
                          <button
                            className="row-preview-btn"
                            onClick={() => openDocModal(i)}
                            title="Preview PDF with all extracted fields"
                          >
                            <Icon name="search" size={13} />
                          </button>
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {/* Log panel — dev builds only; shows the 10 most recent lines */}
      {devMode && (
        <section className="card log-panel">
          <div className="log-body" ref={logBodyRef}>
            {logs.length === 0
              ? <span className="muted">No logs yet.</span>
              : logs.slice(-10).map((line, i) => <div key={i} className="log-line">{line}</div>)
            }
          </div>
        </section>
      )}

      {preview && (
        <div className="pdf-preview-pop" style={{ left: preview.x, top: preview.y }}>
          <div className="pdf-preview-cap">
            <span className="pdf-preview-zoom"><Icon name="search" size={12} /></span>
            <span>{preview.col} — from PDF</span>
          </div>
          <div className="pdf-preview-frame">
            {preview.loading && <div className="pdf-preview-spinner">Loading…</div>}
            <img
              src={preview.url}
              alt={`PDF source for ${preview.col}`}
              className="pdf-preview-img"
              onLoad={() => setPreview((p) => (p ? { ...p, loading: false } : p))}
              onError={() => setPreview((p) => (p ? { ...p, loading: false, failed: true } : p))}
            />
            {preview.failed && <div className="pdf-preview-spinner">Preview unavailable</div>}
          </div>
        </div>
      )}

      {docModal && rows[docModal.rowIdx] && (
        <div className="modal-overlay doc-modal-overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) closeDocModal(); }}>
          <div className="doc-modal-card">
            <div className="modal-head">
              <h2>Verify — {rows[docModal.rowIdx]["Source File"]}</h2>
              <div className="doc-modal-nav">
                <button
                  className="btn ghost nav-btn"
                  onClick={() => stepDocModal(-1)}
                  disabled={docModalPos <= 0}
                  title="Previous record (←)"
                >
                  <Icon name="chevron-left" size={16} />
                </button>
                <span className="doc-modal-count">
                  {docModalPos + 1} / {docRowIdxs.length}
                </span>
                <button
                  className="btn ghost nav-btn"
                  onClick={() => stepDocModal(1)}
                  disabled={docModalPos < 0 || docModalPos >= docRowIdxs.length - 1}
                  title="Next record (→)"
                >
                  <Icon name="chevron-right" size={16} />
                </button>
                <button className="x" onClick={closeDocModal} title="Close"><Icon name="x" /></button>
              </div>
            </div>
            <div className="doc-modal-body">
              <div className="doc-modal-pdf">
                <div className="doc-modal-viewer">
                  <div
                    className="doc-modal-img-wrap"
                    ref={docModalWrapRef}
                    onMouseDown={onDocModalMouseDown}
                    onMouseMove={onDocModalMouseMove}
                    onMouseUp={endDocModalDrag}
                    onMouseLeave={endDocModalDrag}
                  >
                    {docModal.pages.map((p) => (
                      <div
                        key={p}
                        ref={(el) => { if (el) docModalPageRefs.current[p] = el; }}
                        className="doc-modal-page"
                      >
                        <img
                          src={renderPageUrl(rows[docModal.rowIdx], p, docModal.selectedField)}
                          alt={`PDF page ${p + 1} with extracted fields highlighted`}
                          className="doc-modal-img"
                          draggable={false}
                          style={{ width: `${docModal.zoom * 100}%`, maxWidth: docModal.zoom > 1 ? "none" : "100%" }}
                        />
                      </div>
                    ))}
                  </div>
                  <div className="doc-modal-zoom">
                    <button
                      className="btn ghost zoom-btn"
                      onClick={() => zoomDocModal(-ZOOM_STEP)}
                      disabled={docModal.zoom <= ZOOM_MIN}
                      title="Zoom out"
                    >
                      <Icon name="minus" />
                    </button>
                    <span className="zoom-level" onClick={resetZoomDocModal} title="Reset zoom">
                      {Math.round(docModal.zoom * 100)}%
                    </span>
                    <button
                      className="btn ghost zoom-btn"
                      onClick={() => zoomDocModal(ZOOM_STEP)}
                      disabled={docModal.zoom >= ZOOM_MAX}
                      title="Zoom in"
                    >
                      <Icon name="plus" />
                    </button>
                  </div>
                </div>
                <div className="muted doc-modal-hint">
                  Drag to pan · click a field to jump to it on the page · ← → for previous/next record
                </div>
              </div>
              <div className="doc-modal-fields">
                {currentColumns.filter((c) => c !== "Source File").map((c) => (
                  <label
                    key={c}
                    className={"doc-modal-field" + (docModal.selectedField === c ? " selected" : "")}
                  >
                    <span className="doc-modal-field-label">{c}</span>
                    <input
                      className="doc-modal-field-input"
                      value={c === "Policy No." ? formatPolicyNo(docModal.edits[c]) : docModal.edits[c] ?? ""}
                      onFocus={() => selectDocModalField(c)}
                      onClick={() => selectDocModalField(c)}
                      onChange={(e) => {
                        const v = c === "Policy No." ? formatPolicyNo(e.target.value) : e.target.value;
                        setDocModal((m) => ({ ...m, edits: { ...m.edits, [c]: v } }));
                      }}
                    />
                  </label>
                ))}
                <div className="doc-modal-submit-row">
                  <button className="btn primary" onClick={submitDocModal}>Submit</button>
                  <button className="btn ghost" onClick={closeDocModal}>Cancel</button>
                </div>
              </div>
            </div>
          </div>
        </div>
      )}

      {errorHover && (
        <div
          className="file-box-error-tooltip"
          style={{
            display: "block",
            position: "fixed",
            left: Math.min(errorHover.x + 15, window.innerWidth - 300),
            top: Math.min(errorHover.y + 15, window.innerHeight - 80),
            bottom: "auto",
            zIndex: 9999,
          }}
        >
          {errorHover.text}
        </div>
      )}

      {usageOpen && (
        <div className="modal-overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) setUsageOpen(false); }}>
          <div className="modal-card usage-card">
            <div className="modal-head">
              <h2>Gemini usage &amp; limits</h2>
              <button className="x" onClick={() => setUsageOpen(false)} title="Close"><Icon name="x" /></button>
            </div>
            <p className="muted settings-hint">
              Counts are requests this app sent with your key. Google doesn't publish your
              quota through the API, so a limit appears here the first time Google reports it in
              a rate-limit error. Daily counts reset at midnight Pacific time. Usage of the same
              key from other apps isn't included. See your real quota on{" "}
              <a href="https://aistudio.google.com/usage" target="_blank" rel="noreferrer">Google AI Studio</a>.
            </p>
            <div className="usage-table-wrap">
              <table className="usage-table">
                <thead>
                  <tr>
                    <th>Model</th>
                    <th>Requests / min</th>
                    <th>Tokens / min</th>
                    <th>Requests today</th>
                    <th>Tokens today</th>
                    <th>Left today</th>
                  </tr>
                </thead>
                <tbody>
                  {[...geminiModels]
                    .sort((a, b) => (b.name === geminiModel) - (a.name === geminiModel))
                    .map(({ name }) => {
                      const u = usage?.[name] || { used: { rpm: 0, tpm: 0, rpd: 0, tpd: 0 }, limits: {}, retry_in: 0 };
                      const cell = (k) => {
                        const used = u.used[k], lim = u.limits[k];
                        const pct = lim ? Math.min(100, (used / lim) * 100) : 0;
                        return (
                          <td key={k}>
                            <span className="usage-num">
                              {used.toLocaleString()}
                              {lim ? <span className="muted"> / {lim.toLocaleString()}</span> : null}
                            </span>
                            {lim ? (
                              <span className="usage-bar">
                                <span className={pct >= 100 ? "out" : pct >= 80 ? "low" : ""} style={{ width: pct + "%" }} />
                              </span>
                            ) : null}
                          </td>
                        );
                      };
                      const left = u.limits.rpd != null ? Math.max(0, u.limits.rpd - u.used.rpd) : null;
                      return (
                        <tr key={name} className={name === geminiModel ? "current" : ""}>
                          <td className="usage-model">
                            {name}
                            {name === geminiModel && <span className="usage-current">in use</span>}
                          </td>
                          {["rpm", "tpm", "rpd", "tpd"].map(cell)}
                          <td>
                            {u.retry_in > 0 ? (
                              <span className="usage-left out">Blocked · retry in {u.retry_in}s</span>
                            ) : left == null ? (
                              <span className="muted" title="Not known until Google reports this model's daily limit">Unknown</span>
                            ) : (
                              <span className={"usage-left " + (left === 0 ? "out" : left / u.limits.rpd < 0.2 ? "low" : "")}>
                                {left.toLocaleString()} requests
                              </span>
                            )}
                          </td>
                        </tr>
                      );
                    })}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      )}

      {settingsOpen && (
        <div className="modal-overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) setSettingsOpen(false); }}>
          <div className="modal-card">
            <div className="modal-head">
              <h2 onClick={tapSettingsTitle} style={{ userSelect: "none" }}>Settings</h2>
              <button className="x" onClick={() => setSettingsOpen(false)} title="Close"><Icon name="x" /></button>
            </div>

            <div className="settings-section">
              <div className="settings-section-head">
                <h3>Gemini API key</h3>
              </div>
              <p className="muted settings-hint">
                Used by the <strong>Gemini</strong> engine. Stored locally in{" "}
                <code>~/.pdfxl_config.json</code> — it never leaves this machine
                except to call Google's API. Get a key from{" "}
                <a href="https://aistudio.google.com/apikey" target="_blank" rel="noreferrer">
                  Google AI Studio
                </a>.
              </p>

              {geminiKeyInfo?.key_set ? (
                <div className="settings-key-current">
                  <span className="settings-key-masked">{geminiKeyInfo.masked}</span>
                  {geminiKeyInfo.source === "env" ? (
                    <span className="muted">from environment variable (remove it from your shell to change)</span>
                  ) : (
                    <button className="retry-btn" onClick={removeGeminiKey}>Remove</button>
                  )}
                </div>
              ) : (
                <div className="muted settings-key-current">No key configured.</div>
              )}

              {geminiKeyInfo?.source !== "env" && (
                <div className="gemini-key-row">
                  <input
                    className="gemini-key-input settings-key-input"
                    type="password"
                    placeholder={geminiKeyInfo?.key_set ? "Paste a new key to replace it" : "Paste Gemini API key"}
                    value={geminiKeyInput}
                    onChange={(e) => setGeminiKeyInput(e.target.value)}
                    onKeyDown={(e) => { if (e.key === "Enter") saveGeminiKey(); }}
                    disabled={geminiSavingKey}
                  />
                  <button
                    className="key-save-btn"
                    onClick={saveGeminiKey}
                    disabled={geminiSavingKey || !geminiKeyInput.trim()}
                  >
                    {geminiSavingKey ? "Validating…" : "Save"}
                  </button>
                </div>
              )}
              {geminiKeyError && <div className="ollama-err"><Icon name="alert-circle" /> {geminiKeyError}</div>}
            </div>

            {/* Hidden unless developer mode is on (tap the Settings title 5 times). */}
            {devOptions && (<>
            <div className="settings-section">
              <div className="settings-section-head">
                <h3>Remote access (ngrok)</h3>
              </div>
              {remoteMode ? (
                <p className="muted settings-hint">
                  You're connected remotely. The remote-access password can only be changed on the
                  computer running the app.
                </p>
              ) : (
                <>
                  <p className="muted settings-hint">
                    Opening the app through a tunnel such as ngrok asks for this password (any user
                    name works). Without one, remote access is blocked. Using the app on this
                    computer never needs it.
                  </p>
                  <div className="muted settings-key-current">
                    {remotePwSet == null ? "Checking…" : remotePwSet ? "Password set — remote access is on." : "No password — remote access is off."}
                    {remotePwSet && (
                      <button className="retry-btn" onClick={() => updateRemotePassword(null)}>Turn off</button>
                    )}
                  </div>
                  <div className="gemini-key-row">
                    <input
                      className="gemini-key-input settings-key-input"
                      type={remotePwShow ? "text" : "password"}
                      autoComplete="new-password"
                      placeholder={remotePwSet ? "New password to replace it" : "Password (8+ characters)"}
                      value={remotePwInput}
                      onChange={(e) => setRemotePwInput(e.target.value)}
                      onKeyDown={(e) => { if (e.key === "Enter" && remotePwInput.length >= 8) updateRemotePassword(remotePwInput); }}
                    />
                    <button
                      className="retry-btn"
                      onClick={() => setRemotePwShow((v) => !v)}
                      title={remotePwShow ? "Hide password" : "Show password"}
                    >
                      <Icon name={remotePwShow ? "eye-off" : "eye"} size={13} />
                    </button>
                    <button
                      className="key-save-btn"
                      onClick={() => updateRemotePassword(remotePwInput)}
                      disabled={remotePwInput.length < 8}
                    >
                      Save
                    </button>
                  </div>
                  {remotePwError && <div className="ollama-err"><Icon name="alert-circle" /> {remotePwError}</div>}
                </>
              )}
            </div>

            <div className="settings-section">
              <div className="settings-section-head">
                <h3>Parallel requests</h3>
              </div>
              <p className="muted settings-hint">
                How many PDFs to send to Gemini at the same time. Higher values
                finish faster but are more likely to hit Gemini's rate limits.
              </p>
              <div className="gemini-key-row">
                <input
                  className="gemini-key-input settings-key-input"
                  type="number"
                  min={1}
                  max={100}
                  value={concurrency}
                  onChange={(e) => {
                    const n = parseInt(e.target.value, 10);
                    if (Number.isFinite(n)) {
                      setConcurrency(Math.min(100, Math.max(1, n)));
                    } else if (e.target.value === "") {
                      setConcurrency(1);
                    }
                  }}
                />
              </div>
            </div>
            </>)}

          </div>
        </div>
      )}

      {historyOpen && (
        <div className="modal-overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) setHistoryOpen(false); }}>
          <div className="modal-card">
            <div className="modal-head">
              <h2>Task History {taskHistory.length > 0 && <span className="count">({taskHistory.length})</span>}</h2>
              <button className="x" onClick={() => setHistoryOpen(false)} title="Close"><Icon name="x" /></button>
            </div>

            {taskHistory.length === 0 ? (
              <div className="empty">No tasks yet — each batch of uploads will be logged here.</div>
            ) : (
              <>
                <div className="history-list">
                  {[...taskHistory].reverse().map((task) => {
                    // Old (pre-batch) history entries stored one row per file under
                    // `row`/`status` — read them the same way so a saved list from
                    // before this change still renders instead of crashing.
                    const rows = task.rows ?? (task.row ? [task.row] : []);
                    const doneCount = task.doneCount ?? (task.status === "done" ? 1 : 0);
                    const errorCount = task.errorCount ?? (task.status === "error" ? 1 : 0);
                    // Detected from the rows themselves, same as the Results tabs —
                    // there's no more manual type selection to fall back on.
                    const types = new Set(rows.map(rowDocType));
                    const typeLabel =
                      types.size > 1 ? "Mixed" : types.size === 1 ? [...types][0] : task.docType || "—";
                    return (
                      <div
                        key={task.id}
                        className={"history-item" + (task.id === loadedTaskId ? " active" : "")}
                        onClick={() => restoreTaskToTable({ ...task, rows, doneCount, errorCount })}
                      >
                        <span className="history-item-time">{formatHistoryTime(task.timestamp)}</span>
                        <span className="history-item-type muted">{typeLabel}</span>
                        <span className="history-item-counts">
                          {doneCount > 0 && <span className="badge done">{doneCount} done</span>}
                          {errorCount > 0 && <span className="badge error">{errorCount} failed</span>}
                          {doneCount === 0 && errorCount === 0 && <span className="badge pending">Empty</span>}
                        </span>
                      </div>
                    );
                  })}
                </div>
                <div className="settings-section-head" style={{ marginTop: 14 }}>
                  <button className="btn ghost" onClick={clearHistory}>Clear history</button>
                </div>
              </>
            )}
          </div>
        </div>
      )}

      {toast && <div className={"toast " + toast.kind}>{toast.msg}</div>}
    </div>
  );
}
