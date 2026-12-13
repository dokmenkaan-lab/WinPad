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

  loadLatestRelease();
  initChecklist();
  initCopyButtons();
})();
