// The docs pages: the version menu, and the menu that is folded away on a phone.
// A file, not inline, so the CSP needs no 'unsafe-inline' for scripts.
const version = document.getElementById("version");
if (version) version.addEventListener("change", () => (location.href = version.value));

// The menu is open on wide screens and folded on a phone (the width matches site.css).
const menu = document.querySelector(".docs-menu");
if (menu) {
  const wide = matchMedia("(min-width: 761px)");
  const fit = () => (menu.open = wide.matches);
  fit();
  wide.addEventListener("change", fit);
}
