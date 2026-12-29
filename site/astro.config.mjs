/* FloatDict website. Author: Manuel B. */
import { defineConfig } from "astro/config";
import starlight from "@astrojs/starlight";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repoUrl = "https://github.com/imanubdesigner/FloatDict.koplugin";
const base = (process.env.BASE_PATH || "/FloatDict.koplugin").replace(/\/?$/, "/");

function cleanOutput() {
  return {
    name: "floatdict-clean-output",
    hooks: {
      "astro:build:done": async ({ dir }) => {
        const root = fileURLToPath(dir);
        const files = [];

        const walk = async (current) => {
          for (const entry of await fs.readdir(current, { withFileTypes: true })) {
            const full = path.join(current, entry.name);
            if (entry.isDirectory()) await walk(full);
            else files.push(full);
          }
        };
        await walk(root);

        const renames = new Map();
        for (const file of files) {
          const baseName = path.basename(file);
          if (!baseName.includes(".astro_")) continue;
          const cleanName = baseName.replace(/\.astro_[^.]+/g, "");
          const target = path.join(path.dirname(file), cleanName);
          await fs.rename(file, target);
          renames.set(baseName, cleanName);
        }

        const outputFiles = files.map((file) => {
          const baseName = path.basename(file);
          return renames.has(baseName)
            ? path.join(path.dirname(file), renames.get(baseName))
            : file;
        });

        for (const file of outputFiles) {
          const ext = path.extname(file);
          if (![".html", ".css", ".js", ".json"].includes(ext)) continue;
          let text = await fs.readFile(file, "utf8");
          const before = text;

          if (ext === ".html") {
            text = text.replace(/<!--(?!\[)[\s\S]*?-->/g, "");
            text = text.replace(/<meta\s+name="generator"[^>]*>\s*/gi, "");
            text = text.replace(/data-astro-cid-([a-z0-9]+)/gi, "data-scope-$1");
          } else if (ext === ".css") {
            text = text.replace(/\[data-astro-cid-([a-z0-9]+)\]/gi, "[data-scope-$1]");
            text = text.replace(/astro-island/g, "scope-island").replace(/astro-slot/g, "scope-slot");
          } else if (ext === ".js") {
            text = text.replaceAll("astro:page-load", "page:load");
            text = text.replaceAll("astroPrefetch", "appPrefetch");
          }

          for (const [from, to] of renames) {
            if (text.includes(from)) text = text.split(from).join(to);
          }

          if (text !== before) await fs.writeFile(file, text);
        }
      },
    },
  };
}

export default defineConfig({
  site: process.env.SITE_URL || "https://imanubdesigner.github.io",
  base: process.env.BASE_PATH || "/FloatDict.koplugin",
  devToolbar: { enabled: false },
  build: {
    format: "directory",
    assets: "assets/build",
  },
  integrations: [
    starlight({
      title: "FloatDict Docs",
      description: "Documentation for FloatDict, a floating dictionary plugin for KOReader.",
      favicon: "/favicon.svg",
      customCss: ["./src/styles/starlight.css"],
      components: {
        SiteTitle: "./src/components/StarlightSiteTitle.astro",
        ThemeSelect: "./src/components/StarlightThemeToggle.astro",
      },
      head: [
        {
          tag: "link",
          attrs: { rel: "preconnect", href: "https://api.fontshare.com", crossorigin: true },
        },
        {
          tag: "link",
          attrs: { rel: "preconnect", href: "https://cdn.fontshare.com", crossorigin: true },
        },
        {
          tag: "link",
          attrs: {
            rel: "stylesheet",
            href: "https://api.fontshare.com/v2/css?f[]=switzer@400,400i,500,600,600i&display=swap",
          },
        },
        {
          tag: "meta",
          attrs: {
            property: "og:image",
            content: `https://imanubdesigner.github.io${base}og.png`,
          },
        },
        {
          tag: "meta",
          attrs: { name: "twitter:card", content: "summary_large_image" },
        },
        {
          tag: "script",
          content:
            "try{var t=localStorage.getItem('starlight-theme')||localStorage.getItem('floatdict-theme')||'light';if(t!=='dark'&&t!=='light')t='light';localStorage.setItem('starlight-theme',t);localStorage.setItem('floatdict-theme',t);}catch{}",
        },
        {
          tag: "script",
          attrs: { src: `${base}scripts/docs-theme.js`, defer: true },
        },
        {
          tag: "script",
          attrs: { src: `${base}scripts/docs-toc.js`, defer: true },
        },
      ],
      social: [{ icon: "github", label: "GitHub", href: repoUrl }],
      sidebar: [
        { label: "Home", link: "/" },
        { label: "About", link: "/about/" },
        {
          label: "Documentation",
          items: [
            { label: "Overview", slug: "docs" },
            { label: "Installation", slug: "docs/installation" },
            { label: "Features", slug: "docs/features" },
            { label: "Word Review", slug: "docs/word-review" },
            { label: "FastDict", slug: "docs/fastdict" },
            { label: "Settings", slug: "docs/settings" },
            { label: "Updating and licence", slug: "docs/updating-and-licence" },
            { label: "Troubleshooting", slug: "docs/troubleshooting" },
            { label: "Changelog", slug: "docs/changelog" },
            { label: "Development", slug: "docs/development" },
          ],
        },
      ],
    }),
    cleanOutput(),
  ],
});
