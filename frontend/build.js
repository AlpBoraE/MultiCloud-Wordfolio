import { copyFile } from "node:fs/promises";
import { build } from "esbuild";

await build({
  entryPoints: ["app.js", "redirect.js"],
  outdir: "dist",
  bundle: true,
  minify: true,
  format: "esm",
  legalComments: "inline"
});
for (const file of ["index.html", "redirect.html", "style.css"]) {
  await copyFile(file, `dist/${file}`);
}
