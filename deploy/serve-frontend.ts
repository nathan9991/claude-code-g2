import { stat } from "node:fs/promises";
import { extname, isAbsolute, relative, resolve } from "node:path";

const dist = resolve(process.env.DIST_DIR || resolve(import.meta.dir, "../frontend/dist"));
const types: Record<string, string> = {
  ".js": "text/javascript", ".css": "text/css", ".html": "text/html",
  ".svg": "image/svg+xml", ".png": "image/png", ".json": "application/json",
  ".wasm": "application/wasm", ".ico": "image/x-icon",
};
const index = () => new Response(Bun.file(resolve(dist, "index.html")), {
  headers: { "Content-Type": "text/html", "Cache-Control": "no-cache" },
});

const server = Bun.serve({
  port: Number(process.env.PORT || 5173),
  hostname: "0.0.0.0",
  async fetch(request) {
    let pathname: string;
    try {
      // Inspect the raw path before URL parsing can normalize away '..'.
      const raw = request.url.match(/^https?:\/\/[^/]+(\/[^?#]*)/)?.[1] || "/";
      pathname = decodeURIComponent(raw);
    } catch {
      return index();
    }
    const requested = pathname.slice(1);
    if (isAbsolute(requested) || /[\\\0]/.test(pathname) || pathname.split("/").includes("..")) {
      return index();
    }
    let path = resolve(dist, requested);
    const within = relative(dist, path);
    if (within === ".." || within.startsWith("../") || isAbsolute(within)) return index();
    const info = await stat(path).catch(() => null);
    if (info?.isDirectory()) path = resolve(path, "index.html");
    const file = Bun.file(path);
    if (!(await file.exists())) return index();
    const headers: Record<string, string> = {
      "Content-Type": types[extname(path)] || file.type || "application/octet-stream",
    };
    if (path.endsWith("/index.html")) headers["Cache-Control"] = "no-cache";
    return new Response(file, { headers });
  },
});
console.log(`Frontend listening on port ${server.port}`);
