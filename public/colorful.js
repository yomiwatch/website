// Easter egg: type "colorful" anywhere on the site (also "colourful" or
// "colorfull") and a panel opens to try the site in other brand colours. The
// choice sets the accent and logo variables and the favicon, and is kept in
// localStorage, so it stays across pages and visits until "Back to amber".
// While the panel is open, [ and ] step through the colours and Esc closes it.
// The colours are the alternatives weighed for the logo; amber is the brand.
// A file, not inline, so the CSP needs no 'unsafe-inline' for scripts. Loaded
// without defer in <head>, so a saved colour applies before the first paint.
(() => {
  const colors = [
    { name: "Amber", base: "#F2B544", mid: "#D49530", dark: "#7A5016" },
    { name: "Coral", base: "#FF7A59", mid: "#E2603F", dark: "#93361F" },
    { name: "Raspberry", base: "#F0446A", mid: "#D33C5D", dark: "#84253A" },
    { name: "Magenta", base: "#FF5C9A", mid: "#E03F7F", dark: "#8F2050" },
    { name: "Orchid", base: "#D96BEA", mid: "#BF5ECE", dark: "#773B81" },
    { name: "Violet", base: "#9B7BFF", mid: "#886CE0", dark: "#55448C" },
    { name: "Indigo", base: "#7C8CFF", mid: "#5F6EE6", dark: "#333C99" },
    { name: "Sky", base: "#5BB8FF", mid: "#50A2E0", dark: "#32658C" },
    { name: "Teal", base: "#2FD3BC", mid: "#1EB39F", dark: "#0E6B5E" },
    { name: "Mint", base: "#6FE3A2", mid: "#62C88F", dark: "#3D7D59" },
    { name: "Lime", base: "#C5E84A", mid: "#ADCC41", dark: "#6C8029" },
    { name: "Ivory", base: "#F2EDE4", mid: "#CFC8BB", dark: "#7D766A" },
  ];
  const KEY = "yomi-colorful";
  const WORDS = ["colorful", "colourful", "colorfull"];
  const PROPS = ["--accent", "--accent-hover", "--accent-tint", "--logo", "--logo-mid", "--logo-dark"];
  const root = document.documentElement;

  function favicon(c) {
    const s = 'fill="none" stroke="' + c.base + '" stroke-width="21" stroke-linecap="round" stroke-linejoin="round"';
    const svg =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" rx="7.04" fill="#0B0D10"/>' +
      '<g transform="translate(-0.43 1.38) scale(0.32865)"><path d="M74 18 L50 50" ' + s + "/>" +
      '<path d="M26 18 L48 47.33 A10 10 0 0 1 50 53.33 V71" ' + s + "/></g></svg>";
    return "data:image/svg+xml," + encodeURIComponent(svg);
  }
  function setFavicons(c) {
    document.querySelectorAll('link[rel="icon"]').forEach((l) => {
      if (!l.dataset.href) l.dataset.href = l.getAttribute("href");
      l.href = c ? favicon(c) : l.dataset.href;
    });
  }

  // Index 0 (amber) removes the overrides, so the site's own CSS and favicons apply.
  let current = 0;
  function apply(i) {
    current = i;
    const c = colors[i];
    if (i === 0) {
      PROPS.forEach((p) => root.style.removeProperty(p));
      localStorage.removeItem(KEY);
    } else {
      const [r, g, b] = [1, 3, 5].map((k) => parseInt(c.base.slice(k, k + 2), 16));
      const hover = "rgb(" + [r, g, b].map((v) => Math.round(v + (255 - v) * 0.35)).join(", ") + ")";
      const values = [c.base, hover, "rgba(" + r + ", " + g + ", " + b + ", 0.14)", c.base, c.mid, c.dark];
      PROPS.forEach((p, k) => root.style.setProperty(p, values[k]));
      localStorage.setItem(KEY, c.name);
    }
    // The favicon links come after this script in <head>: on page load, wait for them.
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", () => setFavicons(i && c));
    else setFavicons(i && c);
    const panel = document.getElementById("colorful");
    if (panel) {
      panel.querySelector("strong").textContent = c.name;
      panel.querySelectorAll("button[data-i]").forEach((b) => b.setAttribute("aria-pressed", String(Number(b.dataset.i) === i)));
    }
  }

  const saved = colors.findIndex((c) => c.name === localStorage.getItem(KEY));
  if (saved > 0) apply(saved); // before the first paint: this runs in <head>

  function close() {
    const panel = document.getElementById("colorful");
    if (panel) panel.remove();
  }
  function open() {
    if (document.getElementById("colorful")) return;
    const panel = document.createElement("div");
    panel.id = "colorful";
    panel.setAttribute("role", "dialog");
    panel.setAttribute("aria-label", "Colors");
    panel.innerHTML =
      '<div class="cf-head"><span>You found the colors</span><button type="button" class="cf-close" aria-label="Close">×</button></div>' +
      '<div class="cf-name"><strong></strong> <small>[ and ] to switch</small></div><div class="cf-grid"></div>' +
      '<button type="button" class="cf-reset">Back to amber</button>';
    const grid = panel.querySelector(".cf-grid");
    colors.forEach((c, i) => {
      const b = document.createElement("button");
      b.type = "button";
      b.dataset.i = String(i);
      b.title = c.name;
      b.setAttribute("aria-label", c.name);
      b.style.background = c.base;
      b.addEventListener("click", () => apply(i));
      grid.appendChild(b);
    });
    panel.querySelector(".cf-close").addEventListener("click", close);
    panel.querySelector(".cf-reset").addEventListener("click", () => apply(0));
    document.body.appendChild(panel);
    apply(current);
    panel.querySelector('button[aria-pressed="true"]').focus();
  }

  let typed = "";
  document.addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const t = e.target;
    if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    if (document.getElementById("colorful")) {
      if (e.key === "Escape") return close();
      if (e.key === "]") return apply((current + 1) % colors.length);
      if (e.key === "[") return apply((current - 1 + colors.length) % colors.length);
    }
    if (e.key.length !== 1) return;
    typed = (typed + e.key.toLowerCase()).slice(-12);
    if (WORDS.some((w) => typed.endsWith(w))) {
      typed = "";
      open();
    }
  });
})();
