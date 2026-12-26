/* FloatDict website. Author: Manuel B. */
(() => {
  const STORAGE_KEY = "starlight-theme";
  const MIRROR_KEY = "floatdict-theme";

  const theme = () => (document.documentElement.dataset.theme === "dark" ? "dark" : "light");

  const toggles = () => Array.from(document.querySelectorAll("[data-docs-theme-toggle]"));

  const sync = () => {
    const label = theme() === "dark" ? "Switch to light theme" : "Switch to dark theme";
    for (const toggle of toggles()) {
      toggle.setAttribute("aria-label", label);
      toggle.setAttribute("title", label);
    }
  };

  const setTheme = (next) => {
    document.documentElement.dataset.theme = next;
    try {
      localStorage.setItem(STORAGE_KEY, next);
      localStorage.setItem(MIRROR_KEY, next);
    } catch {}
    sync();
  };

  for (const toggle of toggles()) {
    toggle.addEventListener("click", () => {
      setTheme(theme() === "dark" ? "light" : "dark");
    });
  }

  sync();

  window.addEventListener("storage", (event) => {
    if (event.key === STORAGE_KEY || event.key === MIRROR_KEY) {
      document.documentElement.dataset.theme = event.newValue === "dark" ? "dark" : "light";
      sync();
    }
  });
})();
