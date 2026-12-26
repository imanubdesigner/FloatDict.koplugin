/* FloatDict website. Author: Manuel B. */
(() => {
  const toc = document.querySelector("starlight-toc");
  if (!toc) return;

  const links = [...toc.querySelectorAll('nav a[href^="#"]')];
  if (links.length < 2) return;
  const last = links[links.length - 1];
  let timer;

  const setActive = (link) => {
    if (!link || link.getAttribute("aria-current") === "true") return;
    toc.querySelectorAll('a[aria-current="true"]').forEach((a) => a.removeAttribute("aria-current"));
    link.setAttribute("aria-current", "true");
  };

  const sync = () => {
    const root = document.documentElement;
    const atBottom = window.scrollY > 0 && window.innerHeight + window.scrollY >= root.scrollHeight - 2;
    if (atBottom) setActive(last);
  };

  const schedule = () => {
    clearTimeout(timer);
    timer = setTimeout(sync, 80);
  };

  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", schedule);
  sync();
})();
