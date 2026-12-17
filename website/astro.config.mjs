import { defineConfig } from "astro/config";

export default defineConfig({
  output: "static",
  outDir: "../artifacts/site",
  devToolbar: { enabled: false },
});
