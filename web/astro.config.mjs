import { defineConfig } from "astro/config";

const isGitHubPages = process.env.GITHUB_PAGES === "true";

export default defineConfig({
  site: process.env.SITE_URL || "https://aethar01.github.io",
  base: isGitHubPages ? "/osskil" : "/",
  output: "static",
});
