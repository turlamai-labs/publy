// Only default previews belong to this cache. Never sweep the shared temp
// directory: earlier versions and other tools may use similar names.
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const KEEP_PREVIEWS = 5;

function privateRoot(): string {
  const user = process.getuid?.() ?? crypto.createHash("sha256").update(os.homedir()).digest("hex").slice(0, 16);
  const root = path.join(os.tmpdir(), `publy-previews-v1-${user}`);
  try {
    fs.mkdirSync(root, { mode: 0o700 });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
  }
  const stat = fs.lstatSync(root);
  if (!stat.isDirectory() || (process.getuid && (stat.uid !== process.getuid() || (stat.mode & 0o077) !== 0))) {
    throw new Error("Unsafe temporary preview directory");
  }
  return root;
}

function fingerprint(id: string, html: string | Buffer): string {
  return crypto.createHash("sha256").update(id).update(html).digest("hex").slice(0, 32);
}

function prune(root: string, current: string): void {
  const previous = [];
  for (const name of fs.readdirSync(root)) {
    const match = /^publy-preview-([a-f0-9]{16})-([a-f0-9]{32})$/.exec(name);
    const dir = path.join(root, name);
    if (!match || dir === current) continue;
    try {
      if (!fs.lstatSync(dir).isDirectory()) continue;
      const file = path.join(dir, "index.html");
      const stat = fs.lstatSync(file, { throwIfNoEntry: false });
      if (!stat) {
        // The reviewer may have deleted just the HTML. Only remove empty directories.
        fs.rmdirSync(dir);
        continue;
      }
      if (stat.isFile()) previous.push({ dir, file, time: stat.mtimeMs, id: match[1], hash: match[2] });
    } catch { /* A reviewer or another CLI may already have removed it. */ }
  }
  previous.sort((a, b) => b.time - a.time || a.id.localeCompare(b.id));
  for (const { dir, file, id, hash } of previous.slice(KEEP_PREVIEWS - 1)) {
    try {
      // Leave edits, extra files, links and locked browser output alone.
      if (fs.readdirSync(dir).length !== 1 || fingerprint(id, fs.readFileSync(file)) !== hash) continue;
      fs.unlinkSync(file);
      fs.rmdirSync(dir);
    } catch { /* Retry on the next preview. */ }
  }
}

export function writeTemporaryPreview(html: string): string {
  const root = privateRoot();
  const id = crypto.randomBytes(8).toString("hex");
  const dir = path.join(root, `publy-preview-${id}-${fingerprint(id, html)}`);
  // Concurrent preview commands must only see completed output.
  const pending = fs.mkdtempSync(path.join(root, ".pending-"));
  try {
    fs.writeFileSync(path.join(pending, "index.html"), html, { flag: "wx", mode: 0o600 });
    fs.renameSync(pending, dir);
  } catch (error) {
    fs.rmSync(pending, { recursive: true, force: true });
    throw error;
  }
  try { prune(root, dir); } catch { /* A cleanup failure must not invalidate a written preview. */ }
  return path.join(dir, "index.html");
}
