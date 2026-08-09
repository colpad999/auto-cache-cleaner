import {
  enableEdgeToEdge,
  exec,
  getPackagesInfo,
  hasKernelSu,
  listPackages,
  toast as nativeToast,
} from "./kernelsu.js";

const BACKEND = "/data/adb/modules/auto_cache_cleaner/scripts/webui.sh";

const els = {
  statusLine: document.querySelector("#statusLine"),
  daemonState: document.querySelector("#daemonState"),
  targetCount: document.querySelector("#targetCount"),
  whitelistCount: document.querySelector("#whitelistCount"),
  blacklistCount: document.querySelector("#blacklistCount"),
  cleanCount: document.querySelector("#cleanCount"),
  totalFreed: document.querySelector("#totalFreed"),
  lastCleanup: document.querySelector("#lastCleanup"),
  enabledToggle: document.querySelector("#enabledToggle"),
  modeSummary: document.querySelector("#modeSummary"),
  cleanDelayInput: document.querySelector("#cleanDelayInput"),
  scanIntervalInput: document.querySelector("#scanIntervalInput"),
  targetRefreshInput: document.querySelector("#targetRefreshInput"),
  codeCacheToggle: document.querySelector("#codeCacheToggle"),
  externalCacheToggle: document.querySelector("#externalCacheToggle"),
  saveSettingsBtn: document.querySelector("#saveSettingsBtn"),
  refreshBtn: document.querySelector("#refreshBtn"),
  restartBtn: document.querySelector("#restartBtn"),
  bulkOnBtn: document.querySelector("#bulkOnBtn"),
  bulkOffBtn: document.querySelector("#bulkOffBtn"),
  packageSummary: document.querySelector("#packageSummary"),
  packageList: document.querySelector("#packageList"),
  searchInput: document.querySelector("#searchInput"),
  refreshLogBtn: document.querySelector("#refreshLogBtn"),
  clearLogBtn: document.querySelector("#clearLogBtn"),
  logBox: document.querySelector("#logBox"),
  toastBox: document.querySelector("#toastBox"),
};

const app = {
  state: null,
  packages: [],
  scope: "user",
  busy: false,
};

enableEdgeToEdge(true);

function shellQuote(value) {
  return `'${String(value).replace(/'/g, `'\"'\"'`)}'`;
}

function command(args) {
  return ["sh", BACKEND, ...args].map(shellQuote).join(" ");
}

async function backend(args) {
  const result = await exec(command(args), { cwd: "/data/adb/modules/auto_cache_cleaner" });
  if (result.errno !== 0) {
    throw new Error(result.stderr || result.stdout || `Command gagal: ${result.errno}`);
  }

  let data;
  try {
    data = JSON.parse((result.stdout || "").trim() || "{}");
  } catch (error) {
    throw new Error(`Output backend tidak valid: ${(result.stdout || "").slice(0, 160)}`);
  }

  if (data.ok === false) {
    throw new Error(data.message || "Backend menolak aksi");
  }

  return data;
}

function escapeHtml(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function showToast(message) {
  els.toastBox.textContent = message;
  els.toastBox.classList.add("show");
  nativeToast(message);
  window.clearTimeout(showToast.timer);
  showToast.timer = window.setTimeout(() => {
    els.toastBox.classList.remove("show");
  }, 2400);
}

function showError(error) {
  const message = error && error.message ? error.message : String(error);
  els.statusLine.textContent = message;
  els.statusLine.classList.add("danger-text");
  showToast(message);
}

function setBusy(busy) {
  app.busy = busy;
  document.querySelectorAll("button, input").forEach((node) => {
    if (node === els.searchInput) return;
    if (node.dataset.locked === "1") {
      node.disabled = true;
      return;
    }
    node.disabled = busy;
  });
}

function activePreset(settings) {
  if (!settings || settings.mode === "whitelist") return "manual";
  if (settings.target_scope === "system") return "system";
  if (settings.target_scope === "all") return "all";
  return "user";
}

function modeLabel(settings) {
  const preset = activePreset(settings);
  if (preset === "manual") return "Manual whitelist";
  if (preset === "system") return "Otomatis sistem";
  if (preset === "all") return "Otomatis semua paket";
  return "Otomatis aplikasi user";
}

function validPackageName(packageName) {
  return /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/.test(packageName);
}

function currentSets() {
  const state = app.state || {};
  return {
    whitelist: new Set(state.whitelist || []),
    blacklist: new Set(state.blacklist || []),
    core: new Set(state.core_blacklist || []),
  };
}

function renderState() {
  const state = app.state;
  if (!state) return;

  const settings = state.settings;
  const daemon = state.daemon || {};
  const counts = state.counts || {};

  els.statusLine.classList.remove("danger-text");
  els.statusLine.textContent = `${settings.enabled ? "Aktif" : "Pause"} - ${modeLabel(settings)}`;
  els.daemonState.textContent = daemon.running ? "Running" : "Stop";
  els.targetCount.textContent = daemon.target_count ?? 0;
  els.whitelistCount.textContent = counts.whitelist ?? 0;
  els.blacklistCount.textContent = counts.blacklist ?? 0;
  els.enabledToggle.checked = settings.enabled === 1;
  els.modeSummary.textContent = modeLabel(settings);
  els.cleanDelayInput.value = settings.clean_delay_seconds;
  els.scanIntervalInput.value = settings.scan_interval_seconds;
  els.targetRefreshInput.value = settings.target_refresh_seconds;
  els.codeCacheToggle.checked = settings.include_code_cache === 1;
  els.externalCacheToggle.checked = settings.include_external_cache === 1;
  els.cleanCount.textContent = state.stats?.cleanup_count ?? 0;
  els.totalFreed.textContent = `${((state.stats?.total_freed_kb || 0) / 1024).toFixed(1)} MB`;
  els.lastCleanup.textContent = state.stats?.last_cleanup || "-";
  els.logBox.textContent = state.log || "Belum ada log.";

  document.querySelectorAll(".mode-button").forEach((button) => {
    button.classList.toggle("active", button.dataset.preset === activePreset(settings));
  });

  document.querySelectorAll(".tab-button").forEach((button) => {
    button.classList.toggle("active", button.dataset.scope === app.scope);
  });

  const manual = activePreset(settings) === "manual";
  els.bulkOnBtn.textContent = manual ? "Pilih scope" : "Kecualikan scope";
  els.bulkOffBtn.textContent = manual ? "Kosongkan scope" : "Izinkan scope";
}

async function loadState() {
  if (!hasKernelSu()) {
    throw new Error("Buka WebUI ini dari KernelSU Manager atau KsuWebUI");
  }

  app.state = await backend(["state"]);
  const preset = activePreset(app.state.settings);
  if (preset === "system" || preset === "all" || preset === "user") {
    app.scope = preset;
  }
  renderState();
}

function normalizeInfoMap(names) {
  const infoMap = new Map();
  const chunkSize = 80;

  for (let index = 0; index < names.length; index += chunkSize) {
    const chunk = names.slice(index, index + chunkSize);
    const infos = getPackagesInfo(chunk);
    infos.forEach((info) => {
      if (info && info.packageName) {
        infoMap.set(info.packageName, info);
      }
    });
  }

  return infoMap;
}

function packageFromInfo(packageName, info, scope) {
  const sets = currentSets();
  const isSystem = typeof info.isSystem === "boolean" ? info.isSystem : scope === "system";
  return {
    packageName,
    appLabel: info.appLabel || packageName,
    versionName: info.versionName || "",
    isSystem,
    selected: sets.whitelist.has(packageName),
    blocked: sets.blacklist.has(packageName),
    protected: sets.core.has(packageName),
  };
}

async function loadPackages(scope = app.scope) {
  app.scope = scope;
  app.packages = [];
  renderPackages(true);

  let packages = [];
  const names = listPackages(scope).filter(validPackageName);

  if (names.length > 0) {
    const infoMap = normalizeInfoMap(names);
    packages = names.map((packageName) => packageFromInfo(packageName, infoMap.get(packageName) || {}, scope));
  } else {
    const data = await backend(["packages", scope]);
    packages = (data.packages || []).filter((item) => validPackageName(item.packageName));
  }

  app.packages = packages.sort((a, b) => {
    const left = (a.appLabel || a.packageName).toLowerCase();
    const right = (b.appLabel || b.packageName).toLowerCase();
    return left.localeCompare(right);
  });

  renderState();
  renderPackages(false);
}

function filteredPackages() {
  const query = els.searchInput.value.trim().toLowerCase();
  if (!query) return app.packages;
  return app.packages.filter((item) => {
    return (
      item.packageName.toLowerCase().includes(query) ||
      (item.appLabel || "").toLowerCase().includes(query)
    );
  });
}

function renderPackages(loading) {
  document.querySelectorAll(".tab-button").forEach((button) => {
    button.classList.toggle("active", button.dataset.scope === app.scope);
  });

  if (loading) {
    els.packageList.innerHTML = '<div class="loading-state">Memuat daftar paket...</div>';
    els.packageSummary.textContent = "Memuat...";
    return;
  }

  const settings = app.state ? app.state.settings : {};
  const manual = activePreset(settings) === "manual";
  const visible = filteredPackages();
  els.packageSummary.textContent = `${visible.length}/${app.packages.length} paket - ${manual ? "pilihan manual" : "mode otomatis"}`;

  if (visible.length === 0) {
    els.packageList.innerHTML = '<div class="empty-state">Tidak ada paket yang cocok.</div>';
    return;
  }

  const rows = visible.map((item) => {
    const packageName = escapeHtml(item.packageName);
    const label = escapeHtml(item.appLabel || item.packageName);
    const version = item.versionName ? ` v${escapeHtml(item.versionName)}` : "";
    const typeLabel = item.isSystem ? "Sistem" : "User";
    const badgeClass = item.isSystem ? "badge system" : "badge";
    const action = manual ? "select" : "block";
    const checked = manual ? item.selected : item.blocked;
    const toggleLabel = item.protected && !manual ? "Proteksi" : manual ? "Pantau" : "Kecualikan";
    const disabled = item.protected && !manual ? 'disabled data-locked="1"' : "";
    const letter = escapeHtml((item.appLabel || item.packageName).slice(0, 1).toUpperCase());

    return `
      <article class="package-row">
        <img class="app-icon" src="ksu://icon/${packageName}" alt="" data-letter="${letter}">
        <div class="package-title">
          <strong>${label}</strong>
          <span class="package-meta">${packageName}${version}</span>
        </div>
        <span class="${badgeClass}">${typeLabel}</span>
        <label class="switch-row row-toggle">
          <input type="checkbox" data-action="${action}" data-package="${packageName}" ${checked ? "checked" : ""} ${disabled}>
          <span>${toggleLabel}</span>
        </label>
        <button class="tool-button quiet" type="button" data-action="clean-now" data-package="${packageName}">Clean</button>
      </article>
    `;
  });

  els.packageList.innerHTML = rows.join("");
  els.packageList.querySelectorAll(".app-icon").forEach((img) => {
    img.addEventListener("error", () => {
      const fallback = document.createElement("div");
      fallback.className = "letter-icon";
      fallback.textContent = img.dataset.letter || "?";
      img.replaceWith(fallback);
    }, { once: true });
  });
}

async function refreshAll(scope = app.scope) {
  setBusy(true);
  try {
    await loadState();
    await loadPackages(scope);
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function saveSettings() {
  setBusy(true);
  try {
    const args = [
      "set",
      `enabled=${els.enabledToggle.checked ? 1 : 0}`,
      `mode=${app.state.settings.mode}`,
      `target_scope=${app.state.settings.target_scope}`,
      `clean_delay_seconds=${els.cleanDelayInput.value}`,
      `scan_interval_seconds=${els.scanIntervalInput.value}`,
      `target_refresh_seconds=${els.targetRefreshInput.value}`,
      `include_code_cache=${els.codeCacheToggle.checked ? 1 : 0}`,
      `include_external_cache=${els.externalCacheToggle.checked ? 1 : 0}`,
    ];
    await backend(args);
    showToast("Settings tersimpan");
    await refreshAll(app.scope);
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function applyPreset(preset) {
  setBusy(true);
  try {
    await backend(["preset", preset]);
    showToast("Mode diterapkan");
    const nextScope = preset === "manual" ? app.scope : preset;
    await refreshAll(nextScope === "manual" ? "user" : nextScope);
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function updatePackage(action, packageName, checked) {
  setBusy(true);
  try {
    await backend([action, packageName, checked ? "1" : "0"]);
    const sets = currentSets();
    if (action === "select") {
      checked ? sets.whitelist.add(packageName) : sets.whitelist.delete(packageName);
      app.state.whitelist = [...sets.whitelist];
    } else {
      checked ? sets.blacklist.add(packageName) : sets.blacklist.delete(packageName);
      app.state.blacklist = [...sets.blacklist];
    }
    app.packages = app.packages.map((item) => {
      if (item.packageName !== packageName) return item;
      return action === "select" ? { ...item, selected: checked } : { ...item, blocked: checked };
    });
    renderState();
    renderPackages(false);
    showToast("Daftar paket tersimpan");
  } catch (error) {
    showError(error);
    await refreshAll(app.scope);
  } finally {
    setBusy(false);
  }
}

async function updateScope(enabled) {
  const manual = activePreset(app.state.settings) === "manual";
  const action = manual ? "select-scope" : "block-scope";
  setBusy(true);
  try {
    await backend([action, app.scope, enabled ? "1" : "0"]);
    showToast(manual ? "Pilihan scope tersimpan" : "Proteksi scope tersimpan");
    await refreshAll(app.scope);
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function cleanPackage(packageName) {
  setBusy(true);
  try {
    const data = await backend(["clean-now", packageName]);
    const freedMb = Math.round((data.freed_kb || 0) / 1024);
    showToast(`Clean selesai: ${freedMb} MB`);
    await refreshLog();
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function restartDaemon() {
  setBusy(true);
  try {
    await backend(["restart"]);
    showToast("Daemon direstart");
    await refreshAll(app.scope);
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

async function refreshLog() {
  try {
    const data = await backend(["log", "120"]);
    els.logBox.textContent = data.log || "Belum ada log.";
  } catch (error) {
    showError(error);
  }
}

async function clearLog() {
  setBusy(true);
  try {
    await backend(["clear-log"]);
    els.logBox.textContent = "Belum ada log.";
    showToast("Log dibersihkan");
  } catch (error) {
    showError(error);
  } finally {
    setBusy(false);
  }
}

document.querySelectorAll(".mode-button").forEach((button) => {
  button.addEventListener("click", () => applyPreset(button.dataset.preset));
});

document.querySelectorAll(".tab-button").forEach((button) => {
  button.addEventListener("click", () => {
    setBusy(true);
    loadPackages(button.dataset.scope)
      .catch(showError)
      .finally(() => setBusy(false));
  });
});

els.packageList.addEventListener("change", (event) => {
  const input = event.target.closest("input[data-action]");
  if (!input) return;
  updatePackage(input.dataset.action, input.dataset.package, input.checked);
});

els.packageList.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-action='clean-now']");
  if (!button) return;
  cleanPackage(button.dataset.package);
});

els.searchInput.addEventListener("input", () => renderPackages(false));
els.enabledToggle.addEventListener("change", saveSettings);
els.saveSettingsBtn.addEventListener("click", saveSettings);
els.refreshBtn.addEventListener("click", () => refreshAll(app.scope));
els.restartBtn.addEventListener("click", restartDaemon);
els.bulkOnBtn.addEventListener("click", () => updateScope(true));
els.bulkOffBtn.addEventListener("click", () => updateScope(false));
els.refreshLogBtn.addEventListener("click", refreshLog);
els.clearLogBtn.addEventListener("click", clearLog);

refreshAll("user");
