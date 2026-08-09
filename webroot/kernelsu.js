let callbackCounter = 0;

function callbackName(prefix) {
  callbackCounter += 1;
  return `${prefix}_${Date.now()}_${callbackCounter}`;
}

export function hasKernelSu() {
  return typeof window.ksu !== "undefined" && typeof window.ksu.exec === "function";
}

export function exec(command, options = {}) {
  return new Promise((resolve, reject) => {
    if (!hasKernelSu()) {
      reject(new Error("KSU API tidak tersedia"));
      return;
    }

    const name = callbackName("acc_exec");
    window[name] = (errno, stdout, stderr) => {
      delete window[name];
      resolve({ errno, stdout, stderr });
    };

    try {
      window.ksu.exec(command, JSON.stringify(options), name);
    } catch (error) {
      delete window[name];
      reject(error);
    }
  });
}

export function toast(message) {
  try {
    if (window.ksu && typeof window.ksu.toast === "function") {
      window.ksu.toast(message);
    }
  } catch (error) {
    console.warn(error);
  }
}

export function enableEdgeToEdge(enabled) {
  try {
    if (window.ksu && typeof window.ksu.enableEdgeToEdge === "function") {
      window.ksu.enableEdgeToEdge(enabled);
    }
  } catch (error) {
    console.warn(error);
  }
}

export function listPackages(type) {
  try {
    if (!window.ksu || typeof window.ksu.listPackages !== "function") return [];
    return JSON.parse(window.ksu.listPackages(type));
  } catch (error) {
    console.warn(error);
    return [];
  }
}

export function getPackagesInfo(packages) {
  try {
    if (!window.ksu || typeof window.ksu.getPackagesInfo !== "function") return [];
    return JSON.parse(window.ksu.getPackagesInfo(JSON.stringify(packages)));
  } catch (error) {
    console.warn(error);
    return [];
  }
}
