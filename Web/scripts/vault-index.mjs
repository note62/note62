// Reference link resolver used by tests and scripts (Node). It mirrors what the Swift side
// does in the prototype app: JS never resolves links itself, it gets env.links.
// Rules from docs/02: exact path, then unique file name, then alias; ties are broken by the
// longest common folder prefix with the linking note; equal distance = ambiguous.

import fs from "node:fs";
import path from "node:path";

export function walk(root, dir = "") {
  const out = [];
  for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    if (e.name.startsWith(".")) continue;
    const rel = dir ? `${dir}/${e.name}` : e.name;
    if (e.isDirectory()) out.push(...walk(root, rel));
    else out.push(rel.normalize("NFC"));
  }
  return out.sort();
}

function aliasesOf(text) {
  const m = /^---\n([\s\S]*?)\n---/.exec(text.replace(/\r\n/g, "\n"));
  if (!m) return [];
  const a = /^aliases:\s*\[(.*)\]/m.exec(m[1]);
  return a ? a[1].split(",").map((s) => s.trim().replace(/^["']|["']$/g, "")).filter(Boolean) : [];
}

const stripMd = (n) => n.replace(/\.md$/i, "");

export function buildIndex(root) {
  const files = walk(root);
  const notes = files.filter((f) => f.toLowerCase().endsWith(".md"));
  const aliases = new Map();
  for (const n of notes) {
    for (const a of aliasesOf(fs.readFileSync(path.join(root, n), "utf8"))) {
      const k = a.normalize("NFC").toLowerCase();
      aliases.set(k, [...(aliases.get(k) || []), n]);
    }
  }
  return { root, files, notes, aliases };
}

/** Folder distance in the tree: steps up from the source folder plus steps down to the target's. */
function distance(a, b) {
  const x = a.split("/").slice(0, -1);
  const y = b.split("/").slice(0, -1);
  let i = 0;
  while (i < x.length && i < y.length && x[i] === y[i]) i++;
  return x.length - i + (y.length - i);
}

export function resolveTarget(index, from, target) {
  const t = stripMd(target.normalize("NFC").trim());
  if (!t) return null;
  const lower = t.toLowerCase();
  const exact = index.files.filter((f) => stripMd(f) === t || f === t);
  if (exact.length === 1) return { path: exact[0] };
  let c = index.files.filter((f) => {
    const base = f.split("/").pop();
    return stripMd(base).toLowerCase() === lower || base.toLowerCase() === lower || (t.includes("/") && stripMd(f).toLowerCase() === lower);
  });
  if (c.length === 0) c = index.aliases.get(lower) || [];
  if (c.length === 0) return null;
  if (c.length === 1) return { path: c[0] };
  const scored = c.map((f) => [distance(from, f), f]).sort((a, b) => a[0] - b[0]);
  const ambiguous = scored[0][0] === scored[1][0];
  return { path: scored[0][1], ambiguous };
}

/** Builds env.links for one note: every `[[target]]` / `![[target]]` that occurs in its text. */
export function linksFor(index, from, text) {
  const links = {};
  for (const m of text.matchAll(/!?\[\[([^\]\n]*)\]\]/g)) {
    const head = m[1].split(/\\?\|/)[0].split("#")[0].trim();
    if (!head || head in links) continue;
    const r = resolveTarget(index, from, head);
    if (r) links[head.normalize("NFC")] = r.ambiguous ? { path: r.path, ambiguous: true } : r.path;
  }
  return links;
}

/**
 * Everything the renderer needs for a note of the sample vault: `links` for the note itself,
 * `noteLinks[path]` for every transcluded note (links resolve relative to their source note) and
 * `notes` with the text of the transcluded notes.
 */
export function envFor(index, notePath, text) {
  const links = linksFor(index, notePath, text);
  const notes = {};
  const noteLinks = {};
  const processed = {}; // shallowest depth a note was processed at; a shorter path revisits it
  const collect = (from, body, depth) => {
    if (depth > 3) return;
    for (const m of body.matchAll(/!\[\[([^\]\n]*)\]\]/g)) {
      const head = m[1].split(/\\?\|/)[0].split("#")[0].trim();
      const r = head && resolveTarget(index, from, head);
      if (!r || !r.path.toLowerCase().endsWith(".md") || (processed[r.path] ?? Infinity) <= depth + 1) continue;
      processed[r.path] = depth + 1;
      notes[r.path] = fs.readFileSync(path.join(index.root, r.path), "utf8");
      noteLinks[r.path] = linksFor(index, r.path, notes[r.path]);
      collect(r.path, notes[r.path], depth + 1);
    }
  };
  collect(notePath, text, 0);
  return { notePath, links, noteLinks, notes };
}
