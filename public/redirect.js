// Redirect pages (Redirect.astro): go to the canonical page, keeping the #fragment, which the
// meta refresh drops. A file, not inline, so the CSP needs no 'unsafe-inline' for scripts.
const to = document.querySelector('link[rel="canonical"]');
if (to) location.replace(new URL(to.href).pathname + location.hash);
