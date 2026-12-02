// The docs pages: the version menu. A file, not inline, so the CSP needs no 'unsafe-inline'
// for scripts.
const version = document.getElementById("version");
if (version) version.addEventListener("change", () => (location.href = version.value));
