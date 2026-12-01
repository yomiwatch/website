import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://yomi.watch",
  trailingSlash: "never",
  build: { format: "file" },
});
