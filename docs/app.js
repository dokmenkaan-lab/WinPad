(() => {
  const OWNER = "dokmenkaan-lab";
  const REPO = "WinPad";
  const STORAGE_KEY = "winpad_setup_checklist_v1";

  const downloadBtn = document.getElementById("primary-download-btn");
  const downloadLabel = document.getElementById("primary-download-label");
  const statusBar = document.getElementById("release-status-bar");

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "";
    const mb = bytes / (1024 * 1024);
    return `${mb.toFixed(1)} MB`;
  }

  function formatDate(iso) {
    if (!iso) return "";
    try {
      return new Date(iso).toLocaleDateString(undefined, {
        year: "numeric",
        month: "short",
        day: "numeric",
      });
    } catch {
      return "";
    }
  }

  async function loadLatestRelease() {
    try {
      const res = await fetch(`https://api.github.com/repos/${OWNER}/${REPO}/releases?per_page=5`, {
        headers: { Accept: "application/vnd.github+json" },
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const releases = await res.json();

      for (const rel of releases) {
        const ipa = (rel.assets || []).find((a) => a.name.toLowerCase().endsWith(".ipa"));
        if (ipa) {
          downloadBtn.href = ipa.browser_download_url;
          downloadLabel.textContent = `Download ${ipa.name}`;
          const size = formatBytes(ipa.size);
          const date = formatDate(rel.published_at || rel.created_at);
          statusBar.innerHTML =
            `<span class="status-pill status-ready">Latest Release</span>` +
            `<strong>${rel.tag_name}</strong>` +
            (size ? ` · ${size}` : "") +
            (date ? ` · ${date}` : "") +
            ` · <a href="${rel.html_url}" target="_blank" rel="noopener">Release notes ↗</a>`;
          return;
        }
      }

      // No IPA release published yet; check if an Actions build is currently running
      const runsRes = await fetch(
        `https://api.github.com/repos/${OWNER}/${REPO}/actions/runs?per_page=3`,
        { headers: { Accept: "application/vnd.github+json" } }
      );
      if (runsRes.ok) {
        const runsData = await runsRes.json();
        const active = (runsData.workflow_runs || []).find(
          (r) => r.name === "Build WinPad (iOS)" && (r.status === "in_progress" || r.status === "queued")
        );
        if (active) {
          downloadBtn.href = active.html_url;
          downloadLabel.textContent = "Build in Progress (View Run)";
          statusBar.innerHTML =
            `<span class="status-pill status-building">Building</span>` +
            `GitHub Actions is compiling <code>WinPad.ipa</code> right now. Once it finishes, it appears automatically on Releases.`;
          return;
        }
      }

      statusBar.innerHTML =
        `No IPA release published yet — trigger <strong>Build WinPad (iOS)</strong> in <a href="https://github.com/${OWNER}/${REPO}/actions" target="_blank" rel="noopener">Actions</a>.`;
    } catch {
      statusBar.innerHTML =
        `View builds and downloads on <a href="https://github.com/${OWNER}/${REPO}/releases" target="_blank" rel="noopener">GitHub Releases ↗</a>.`;
    }
  }

  function initChecklist() {
    const boxes = Array.from(document.querySelectorAll("#setup-checklist input[type='checkbox']"));
    const resetBtn = document.getElementById("reset-checklist");
    let saved = {};
    try {
      saved = JSON.parse(localStorage.getItem(STORAGE_KEY) || "{}");
    } catch {
      saved = {};
    }

    for (const box of boxes) {
      const id = box.dataset.step;
      if (id && saved[id]) {
        box.checked = true;
      }
      box.addEventListener("change", () => {
        if (!id) return;
        saved[id] = box.checked;
        try {
          localStorage.setItem(STORAGE_KEY, JSON.stringify(saved));
        } catch {
          // ignore storage quota errors
        }
      });
    }

    if (resetBtn) {
      resetBtn.addEventListener("click", () => {
        for (const box of boxes) box.checked = false;
        saved = {};
        try {
          localStorage.removeItem(STORAGE_KEY);
        } catch {
          // ignore
        }
      });
    }
  }

  function initCopyButtons() {
    document.querySelectorAll(".copy-btn").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const text = btn.getAttribute("data-copy") || "";
        const original = btn.textContent;
        try {
          await navigator.clipboard.writeText(text);
          btn.textContent = "Copied!";
          setTimeout(() => {
            btn.textContent = original;
          }, 1500);
        } catch {
          btn.textContent = "Select & Copy";
          setTimeout(() => {
            btn.textContent = original;
          }, 1500);
        }
      });
    });
  }

  const DEVICE_PROFILES = {
    "ipad-a16": {
      label: "iPad (A16)",
      ram: "2048 MB",
      safeMax: "2560 MB (4096 MB w/ paid dev)",
      cores: "4 cores",
      disk: "64 GB",
      note: "6 GB total RAM. Free Apple ID AltStore strips high-memory entitlements, so 2048 MB (2560 MB max) prevents iPadOS Jetsam crashes."
    },
    "ipad-m-8": {
      label: "iPad Air / Pro (M1–M5, 8 GB)",
      ram: "3072 MB",
      safeMax: "3584 MB (5120 MB w/ paid dev)",
      cores: "4 cores",
      disk: "64 GB",
      note: "8 GB unified memory. Use 3072 MB on Free AltStore (4096 MB if signed with increased-memory-limit)."
    },
    "ipad-m-16": {
      label: "iPad Pro (M1–M5, 16 GB)",
      ram: "6144 MB",
      safeMax: "8192 MB (10240 MB w/ paid dev)",
      cores: "6 cores",
      disk: "128 GB",
      note: "16 GB model gives plenty of headroom: 6144 MB on Free AltStore, or 8192 MB with increased-memory-limit."
    },
    "iphone-17": {
      label: "iPhone 17 / 17 Air",
      ram: "3072 MB",
      safeMax: "3584 MB (5120 MB w/ paid dev)",
      cores: "4 cores",
      disk: "64 GB",
      note: "Use landscape orientation + Trackpad mode in the console bar for smaller phone screens."
    },
    "iphone-17-pro": {
      label: "iPhone 17 Pro / Pro Max",
      ram: "4096 MB",
      safeMax: "5120 MB (7168 MB w/ paid dev)",
      cores: "6 cores",
      disk: "64 GB",
      note: "12 GB RAM lets you allocate 4096 MB on Free AltStore (6144 MB with paid entitlement). Keep plugged in during setup."
    }
  };

  function initDeviceSelector() {
    const select = document.getElementById("device-select");
    const recBox = document.getElementById("device-recommendation");
    const devLabel = document.getElementById("checklist-device-label");
    const step5 = document.getElementById("checklist-step-5");
    if (!select || !recBox) return;

    const savedDevice = localStorage.getItem("winpad_selected_device");
    if (savedDevice && DEVICE_PROFILES[savedDevice]) {
      select.value = savedDevice;
    }

    function render() {
      const profile = DEVICE_PROFILES[select.value] || DEVICE_PROFILES["ipad-a16"];
      recBox.innerHTML =
        `<strong>Recommended for ${profile.label}:</strong> ` +
        `<code>${profile.ram}</code> RAM (safe max <code>${profile.safeMax}</code>) · ` +
        `<code>${profile.cores}</code> · <code>${profile.disk}</code> disk. ` +
        `<span class="muted">${profile.note}</span>`;
      if (devLabel) devLabel.textContent = profile.label;
      if (step5) {
        step5.innerHTML =
          `<strong>5. Create &amp; boot Windows 11:</strong> Tap <strong>New PC</strong> — WinPad auto-recommends ` +
          `<code>${profile.ram}</code> RAM and <code>${profile.cores}</code> for ${profile.label}. Pick your ARM64 ISO and tap <strong>Boot Windows 11</strong>.`;
      }
      try {
        localStorage.setItem("winpad_selected_device", select.value);
      } catch {}
    }

    select.addEventListener("change", render);
    render();
  }

  loadLatestRelease();
  initChecklist();
  initCopyButtons();
  initDeviceSelector();
})();
