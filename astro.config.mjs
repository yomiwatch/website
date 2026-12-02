import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://yomi.watch",
  trailingSlash: "never",
  build: {
    format: "file",
    // The CSS is small (about 20 KB): in the page it costs no extra request before the first paint.
    inlineStylesheets: "always",
  },
  // Links load on hover (or touch), so the next docs page is there when it is clicked.
  prefetch: { prefetchAll: true, defaultStrategy: "hover" },
});
