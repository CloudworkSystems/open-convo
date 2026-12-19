#!/usr/bin/env node
import { constants } from "node:fs";
import { lstat, open, readdir, realpath } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

import { contrastRatio, normalizeHex, resolveBrand } from "./contrast.mjs";
import { readDesignFile, resolveDesign, validateDesign } from "./design.mjs";
import { SiteEngineError } from "./errors.mjs";
import { checkCleanImageBytes } from "./images.mjs";
import { readFactsFile } from "./read-facts.mjs";
import { validateFacts } from "./schema.mjs";

const USAGE =
  "Usage: node packages/site-engine/src/qa.mjs --facts <facts.json> --out <folder> [--design <design.md>] [--json]";

const MARKER_FILE = "site-engine.txt";
const MARKER_TEXT = "Built by Open Convo Site Engine.\n";
const MAX_TEXT_BYTES = 2 * 1024 * 1024;
const MAX_IMAGE_BYTES = 32 * 1024 * 1024;
const TEXT_CONTRAST = 4.5;
const FIXED_ALLOWED_URLS = [
  "http://www.sitemaps.org/schemas/sitemap/0.9",
  "https://schema.org",
];
const DIMENSIONS = [
  "privacyExport",
  "accessibility",
  "themingTokens",
  "responsiveMotion",
  "craftFloor",
];
const SEVERITY_PENALTY = { P0: 4, P1: 2, P2: 1, P3: 0 };

const ALLOWED_HTML_TAGS = new Set([
  "html", "head", "meta", "title", "link", "script", "body",
  "header", "main", "footer", "section", "article", "nav", "aside",
  "div", "span", "p", "br", "hr",
  "h1", "h2", "h3", "h4", "h5", "h6",
  "a", "figure", "figcaption", "img",
  "ul", "ol", "li", "dl", "dt", "dd",
  "strong", "em", "b", "i", "small", "blockquote", "time", "address", "code", "pre",
  "table", "thead", "tbody", "tr", "th", "td",
]);

const ALLOWED_URL_ENTITIES = new Set(["&amp;", "&lt;", "&gt;", "&quot;", "&#39;"]);

const URL_ATTRS = new Set([
  "href",
  "src",
  "srcset",
  "imagesrcset",
  "action",
  "formaction",
  "poster",
  "data",
  "cite",
  "background",
  "ping",
  "longdesc",
  "usemap",
  "manifest",
  "xlink:href",
  "codebase",
  "archive",
  "profile",
]);

// Non-neutral CSS Color 4 named colors (excludes white, black, grays, silver, gainsboro, whitesmoke).
const CHROMATIC_NAMED_COLORS = new Set([
  "aliceblue", "antiquewhite", "aqua", "aquamarine", "azure", "beige", "bisque",
  "blanchedalmond", "blue", "blueviolet", "brown", "burlywood", "cadetblue",
  "chartreuse", "chocolate", "coral", "cornflowerblue", "cornsilk", "crimson",
  "cyan", "darkblue", "darkcyan", "darkgoldenrod", "darkgreen", "darkkhaki",
  "darkmagenta", "darkolivegreen", "darkorange", "darkorchid", "darkred",
  "darksalmon", "darkseagreen", "darkslateblue", "darkturquoise", "darkviolet",
  "deeppink", "deepskyblue", "dodgerblue", "firebrick", "floralwhite",
  "forestgreen", "fuchsia", "gold", "goldenrod", "green", "greenyellow",
  "honeydew", "hotpink", "indianred", "indigo", "ivory", "khaki", "lavender",
  "lavenderblush", "lawngreen", "lemonchiffon", "lightblue", "lightcoral",
  "lightcyan", "lightgoldenrodyellow", "lightgreen", "lightpink", "lightsalmon",
  "lightseagreen", "lightskyblue", "lightsteelblue", "lightyellow", "lime",
  "limegreen", "linen", "magenta", "maroon", "mediumaquamarine", "mediumblue",
  "mediumorchid", "mediumpurple", "mediumseagreen", "mediumslateblue",
  "mediumspringgreen", "mediumturquoise", "mediumvioletred", "midnightblue",
  "mintcream", "mistyrose", "moccasin", "navajowhite", "navy", "oldlace",
  "olive", "olivedrab", "orange", "orangered", "orchid", "palegoldenrod",
  "palegreen", "paleturquoise", "palevioletred", "papayawhip", "peachpuff",
  "peru", "pink", "plum", "powderblue", "purple", "rebeccapurple", "red",
  "rosybrown", "royalblue", "saddlebrown", "salmon", "sandybrown", "seagreen",
  "seashell", "sienna", "skyblue", "slateblue", "springgreen", "steelblue",
  "tan", "teal", "thistle", "tomato", "turquoise", "violet", "wheat", "yellow",
  "yellowgreen",
]);

const NAMED_HTML_ENTITIES = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  sol: "/",
  bsol: "\\",
  colon: ":",
  tab: "\t",
  newline: "\n",
  lpar: "(",
  rpar: ")",
  nbsp: "\u00a0",
};

function isInside(root, candidate) {
  const rel = path.relative(root, candidate);
  return rel === "" || (rel !== ".." && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel));
}

function decodeHtmlEntities(str) {
  return String(str).replace(/&(?:#(\d+);?|#x([0-9a-fA-F]+);?|([a-zA-Z]+);)/g, (full, dec, hex, named) => {
    if (dec !== undefined) {
      const cp = Number.parseInt(dec, 10);
      return Number.isFinite(cp) && cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : full;
    }
    if (hex !== undefined) {
      const cp = Number.parseInt(hex, 16);
      return Number.isFinite(cp) && cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : full;
    }
    const lower = named.toLowerCase();
    return Object.hasOwn(NAMED_HTML_ENTITIES, lower) ? NAMED_HTML_ENTITIES[lower] : full;
  });
}

function hasDisallowedHtmlEntity(raw) {
  const re = /&(?:#\d+;?|#x[0-9a-fA-F]+;?|[a-zA-Z][a-zA-Z0-9]*;)/g;
  let match;
  while ((match = re.exec(raw)) !== null) {
    if (!ALLOWED_URL_ENTITIES.has(match[0])) return true;
  }
  return false;
}

function normalizeBrowserUrl(raw) {
  const stripped = String(raw)
    .replace(/[\t\r\n]+/g, "")
    .replace(/^[\u0000-\u0020]+|[\u0000-\u0020]+$/g, "");
  if (/^https?:[\\/]/i.test(stripped)) {
    return stripped.replace(/^(https?:)([\\/]{1,2})/i, (_, scheme) => `${scheme}//`).replaceAll("\\", "/");
  }
  return stripped;
}

function decodeJsonEscapes(str) {
  return String(str)
    .replace(/\\u([0-9a-fA-F]{4})/g, (_, hex) => String.fromCharCode(Number.parseInt(hex, 16)))
    .replaceAll("\\/", "/");
}

async function readRegularFileNoFollow(filePath, displayName, maxBytes) {
  let info;
  try {
    info = await lstat(filePath);
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw new SiteEngineError(`Could not inspect output file: ${displayName}`);
  }
  if (info.isSymbolicLink()) {
    throw new SiteEngineError(`Output folder contains a symbolic link: ${displayName}`);
  }
  if (!info.isFile()) {
    throw new SiteEngineError(`Output entry is not a regular file: ${displayName}`);
  }
  let handle;
  try {
    handle = await open(
      filePath,
      constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK,
    );
  } catch (error) {
    if (error.code === "ELOOP") {
      throw new SiteEngineError(`Output folder contains a symbolic link: ${displayName}`);
    }
    throw new SiteEngineError(`Could not open output file: ${displayName}`);
  }
  try {
    let fdInfo;
    try {
      fdInfo = await handle.stat();
    } catch {
      throw new SiteEngineError(`Could not inspect output file: ${displayName}`);
    }
    if (!fdInfo.isFile()) {
      throw new SiteEngineError(`Output entry is not a regular file: ${displayName}`);
    }
    if (fdInfo.size > maxBytes) {
      const limitLabel = maxBytes === MAX_TEXT_BYTES ? "2 MB" : "32 MB";
      throw new SiteEngineError(`Output file is too large (maximum ${limitLabel}): ${displayName}`);
    }
    const buf = Buffer.alloc(fdInfo.size);
    let offset = 0;
    try {
      while (offset < fdInfo.size) {
        const { bytesRead } = await handle.read(buf, offset, fdInfo.size - offset, offset);
        if (bytesRead === 0) break;
        offset += bytesRead;
      }
    } catch {
      throw new SiteEngineError(`Could not read output file: ${displayName}`);
    }
    if (offset !== fdInfo.size) {
      throw new SiteEngineError(`Could not read output file completely: ${displayName}`);
    }
    return buf;
  } finally {
    try {
      await handle.close();
    } catch {
      // Ignore close error after read completes or fails.
    }
  }
}

async function assertNoSymlinksInTree(rootReal, currentDir, relPrefix = "") {
  let entries;
  try {
    entries = (await readdir(currentDir)).sort();
  } catch {
    throw new SiteEngineError(`Could not read output folder: ${relPrefix || "."}`);
  }
  for (const name of entries) {
    const rel = relPrefix ? `${relPrefix}/${name}` : name;
    const full = path.join(currentDir, name);
    let info;
    try {
      info = await lstat(full);
    } catch {
      throw new SiteEngineError(`Could not inspect output entry: ${rel}`);
    }
    if (info.isSymbolicLink()) {
      throw new SiteEngineError(`Output folder contains a symbolic link: ${rel}`);
    }
    if (info.isDirectory()) {
      await assertNoSymlinksInTree(rootReal, full, rel);
    } else if (!info.isFile()) {
      throw new SiteEngineError(`Output folder contains a non-regular file: ${rel}`);
    } else {
      let real;
      try {
        real = await realpath(full);
      } catch {
        throw new SiteEngineError(`Could not resolve output entry: ${rel}`);
      }
      if (!isInside(rootReal, real)) {
        throw new SiteEngineError(`Output file escapes output folder: ${rel}`);
      }
    }
  }
}

function allowedUrlSet(facts) {
  const urls = new Set(FIXED_ALLOWED_URLS);
  urls.add(facts.siteUrl);
  if (facts.contact?.bookingUrl) urls.add(facts.contact.bookingUrl);
  for (const item of facts.social ?? []) urls.add(item.url);
  return urls;
}

function findUnallowlistedUrlsInString(text, allowed, { isCss = false } = {}) {
  const sortedAllowed = [...allowed].sort((a, b) => b.length - a.length);
  const bad = new Set();
  const schemeRe = /https?:[\\/]{2}/gi;
  const boundaryRe = /^[.,;!?:'")\]”’—–…]*(?:$|[\s<>"])/;

  let match;
  while ((match = schemeRe.exec(text)) !== null) {
    const idx = match.index;
    const isStandardSlashes = text.slice(idx, idx + match[0].length).endsWith("//");
    let matchedAllowed = null;
    if (isStandardSlashes) {
      for (const candidate of sortedAllowed) {
        if (!text.startsWith(candidate, idx)) continue;
        if (boundaryRe.test(text.slice(idx + candidate.length))) {
          matchedAllowed = candidate;
          break;
        }
      }
    }
    if (matchedAllowed !== null) {
      schemeRe.lastIndex = idx + matchedAllowed.length;
      continue;
    }
    const tail = text.slice(idx);
    const tokenRe = isCss ? /^https?:[\\/]{2}[^\s"'<>)]+/i : /^https?:[\\/]{2}[^\s"<>]+/i;
    const tokMatch = tail.match(tokenRe);
    const raw = tokMatch ? tokMatch[0] : match[0];
    bad.add(raw);
    schemeRe.lastIndex = idx + raw.length;
  }
  return [...bad];
}

function isHtmlSpace(ch) {
  return ch === " " || ch === "\t" || ch === "\n" || ch === "\f" || ch === "\r";
}

function scanHtml(html) {
  const tokens = [];
  const len = html.length;
  let i = 0;

  while (i < len) {
    if (html.startsWith("<!--", i)) {
      // HTML5 comment termination: <!-->, <!--->, -->, or --!>
      if (html[i + 4] === ">") {
        tokens.push({ type: "comment", raw: html.slice(i, i + 5) });
        i += 5;
        continue;
      }
      if (html.startsWith("<!--->", i)) {
        tokens.push({ type: "comment", raw: html.slice(i, i + 6) });
        i += 6;
        continue;
      }
      const closeRe = /--!?>/g;
      closeRe.lastIndex = i + 4;
      const closeMatch = closeRe.exec(html);
      if (!closeMatch) {
        tokens.push({ type: "comment", raw: html.slice(i) });
        break;
      }
      const end = closeMatch.index + closeMatch[0].length;
      tokens.push({ type: "comment", raw: html.slice(i, end) });
      i = end;
      continue;
    }

    if (html[i] === "<") {
      // Closing tag: only </tagName> with optional ASCII whitespace is well-formed.
      if (html[i + 1] === "/") {
        const gt = html.indexOf(">", i + 2);
        const end = gt === -1 ? len : gt + 1;
        const raw = html.slice(i, end);
        const strictClose = raw.match(/^<\/([A-Za-z][A-Za-z0-9:-]*)[ \t\n\f\r]*>$/);
        if (strictClose) {
          tokens.push({ type: "close", name: strictClose[1].toLowerCase(), raw, malformed: false });
        } else {
          tokens.push({ type: "close", name: "", raw, malformed: true });
        }
        i = end;
        continue;
      }

      // Declaration or processing instruction (<!DOCTYPE html>, <?...>, <!x...>)
      if (html[i + 1] === "!" || html[i + 1] === "?") {
        const gt = html.indexOf(">", i + 2);
        const end = gt === -1 ? len : gt + 1;
        tokens.push({ type: "other", raw: html.slice(i, end) });
        i = end;
        continue;
      }

      // Opening tag (HTML5: starts with ASCII letter, name ends at ASCII space, '/', or '>')
      if (/[A-Za-z]/.test(html[i + 1] ?? "")) {
        let j = i + 1;
        while (j < len && !isHtmlSpace(html[j]) && html[j] !== "/" && html[j] !== ">") j += 1;
        const name = html.slice(i + 1, j).toLowerCase();
        const attrs = new Map();
        const allAttrs = [];
        let selfClosing = false;
        let closedTag = false;

        while (j < len) {
          while (j < len && (isHtmlSpace(html[j]) || html[j] === "/")) {
            if (html[j] === "/" && html[j + 1] === ">") selfClosing = true;
            j += 1;
          }
          if (j >= len) break;
          if (html[j] === ">") {
            closedTag = true;
            j += 1;
            break;
          }
          const attrStart = j;
          while (j < len && !isHtmlSpace(html[j]) && html[j] !== "=" && html[j] !== "/" && html[j] !== ">") {
            j += 1;
          }
          if (j === attrStart) {
            j += 1;
            continue;
          }
          const attrName = html.slice(attrStart, j).toLowerCase();
          while (j < len && isHtmlSpace(html[j])) j += 1;
          let rawValue = "";
          if (html[j] === "=") {
            j += 1;
            while (j < len && isHtmlSpace(html[j])) j += 1;
            if (html[j] === '"' || html[j] === "'") {
              const quote = html[j];
              j += 1;
              const valStart = j;
              while (j < len && html[j] !== quote) j += 1;
              rawValue = html.slice(valStart, j);
              if (html[j] === quote) j += 1;
            } else {
              const valStart = j;
              while (j < len && !isHtmlSpace(html[j]) && html[j] !== ">") j += 1;
              rawValue = html.slice(valStart, j);
            }
          }
          const value = decodeHtmlEntities(rawValue);
          allAttrs.push({ name: attrName, value, rawValue });
          // HTML5 spec: duplicate attributes keep the first value.
          if (!attrs.has(attrName)) attrs.set(attrName, value);
        }

        // HTML5: <script> is NEVER self-closing (<script /> still opens script data state)
        if (name === "script") {
          const closeRe = /<\/script[ \t\n\f\r/>]/gi;
          closeRe.lastIndex = j;
          const closeMatch = closeRe.exec(html);
          if (closeMatch) {
            const body = html.slice(j, closeMatch.index);
            const gt = html.indexOf(">", closeMatch.index);
            const end = gt === -1 ? len : gt + 1;
            const closeRaw = html.slice(closeMatch.index, end);
            const strictEnd = /^<\/script[ \t\n\f\r]*>$/i.test(closeRaw);
            tokens.push({
              type: "script",
              name,
              attrs,
              allAttrs,
              body,
              closed: gt !== -1 && strictEnd,
              malformed: !closedTag || !strictEnd,
            });
            i = end;
          } else {
            tokens.push({
              type: "script",
              name,
              attrs,
              allAttrs,
              body: html.slice(j),
              closed: false,
              malformed: true,
            });
            i = len;
          }
          continue;
        }

        // HTML5 RCDATA: <title> reads raw text until </title>
        if (name === "title") {
          const closeRe = /<\/title[ \t\n\f\r/>]/gi;
          closeRe.lastIndex = j;
          const closeMatch = closeRe.exec(html);
          if (closeMatch) {
            const body = html.slice(j, closeMatch.index);
            const gt = html.indexOf(">", closeMatch.index);
            const end = gt === -1 ? len : gt + 1;
            const closeRaw = html.slice(closeMatch.index, end);
            const strictEnd = /^<\/title[ \t\n\f\r]*>$/i.test(closeRaw);
            tokens.push({
              type: "open",
              name,
              attrs,
              allAttrs,
              selfClosing: false,
              malformed: !closedTag || !strictEnd || body.includes("<"),
            });
            tokens.push({ type: "text", text: body });
            tokens.push({ type: "close", name: "title", raw: closeRaw, malformed: !strictEnd });
            i = end;
          } else {
            tokens.push({
              type: "open",
              name,
              attrs,
              allAttrs,
              selfClosing: false,
              malformed: true,
            });
            tokens.push({ type: "text", text: html.slice(j) });
            i = len;
          }
          continue;
        }

        tokens.push({ type: "open", name, attrs, allAttrs, selfClosing, malformed: !closedTag });
        i = j;
        continue;
      }

      // Stray '<' that does not start any valid HTML token
      tokens.push({ type: "malformed", raw: html.slice(i, Math.min(len, i + 20)) });
      i += 1;
      continue;
    }

    // Text until next '<'
    let nextLt = html.indexOf("<", i + 1);
    if (nextLt === -1) nextLt = len;
    tokens.push({ type: "text", text: html.slice(i, nextLt) });
    i = nextLt;
  }

  return tokens;
}

function collectJsonStrings(node, out) {
  if (typeof node === "string") {
    out.push(node);
    return;
  }
  if (Array.isArray(node)) {
    for (const item of node) collectJsonStrings(item, out);
    return;
  }
  if (node && typeof node === "object") {
    for (const [key, val] of Object.entries(node)) {
      out.push(key);
      collectJsonStrings(val, out);
    }
  }
}

function collectAllJsonStringLiterals(rawJson) {
  const out = [];
  const litRe = /"(?:\\.|[^"\\])*"/g;
  let match;
  while ((match = litRe.exec(rawJson)) !== null) {
    try {
      out.push(JSON.parse(match[0]));
    } catch {
      out.push(decodeJsonEscapes(match[0].slice(1, -1)));
    }
  }
  return out;
}

function findUnallowlistedUrlsInHtml(tokens, allowed) {
  const bad = new Set();
  const checkStr = (str) => {
    for (const url of findUnallowlistedUrlsInString(str, allowed)) {
      bad.add(url);
    }
  };

  for (const tok of tokens) {
    if (tok.type === "open" || tok.type === "script") {
      for (const { name, value } of tok.allAttrs) {
        if (name === "srcset" || name === "imagesrcset") {
          for (const part of value.split(",")) {
            const candidate = part.trim().split(/[ \t\n\f\r]+/, 1)[0] ?? "";
            checkStr(normalizeBrowserUrl(candidate));
            checkStr(part);
          }
        } else if (URL_ATTRS.has(name)) {
          checkStr(normalizeBrowserUrl(value));
          checkStr(value);
        } else {
          checkStr(value);
        }
      }
      if (tok.type === "script") {
        // Check every JSON string literal (catches duplicate keys) plus parsed values.
        const literals = collectAllJsonStringLiterals(tok.body);
        if (literals.length > 0) {
          for (const lit of literals) checkStr(lit);
        }
        try {
          const parsed = JSON.parse(tok.body);
          const strings = [];
          collectJsonStrings(parsed, strings);
          for (const s of strings) checkStr(s);
        } catch {
          checkStr(decodeJsonEscapes(tok.body));
        }
      }
    } else if (tok.type === "text") {
      checkStr(decodeHtmlEntities(tok.text));
    } else if (tok.type === "comment" || tok.type === "other" || tok.type === "close" || tok.type === "malformed") {
      checkStr(decodeHtmlEntities(tok.raw));
    }
  }
  return [...bad];
}

function findUnallowlistedUrlsInPlain(text, allowed, { isCss = false, decodeXml = false } = {}) {
  const source = decodeXml ? decodeHtmlEntities(text) : text;
  return findUnallowlistedUrlsInString(source, allowed, { isCss });
}

function stripCssComments(css) {
  // String-aware CSS comment stripping so "/*" inside a string never hides real CSS.
  let out = "";
  const len = css.length;
  let i = 0;
  let quote = null;
  while (i < len) {
    const ch = css[i];
    if (quote) {
      out += ch;
      if (ch === "\\" && i + 1 < len) {
        out += css[i + 1];
        i += 2;
        continue;
      }
      if (ch === quote) quote = null;
      i += 1;
      continue;
    }
    if (ch === '"' || ch === "'") {
      quote = ch;
      out += ch;
      i += 1;
      continue;
    }
    if (ch === "/" && css[i + 1] === "*") {
      const end = css.indexOf("*/", i + 2);
      if (end === -1) break;
      out += " ";
      i = end + 2;
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

function parseDeclarations(body) {
  const decls = [];
  let depth = 0;
  let quote = null;
  let start = 0;

  const pushPart = (raw) => {
    const trimmed = raw.trim();
    if (!trimmed) return;
    const colon = trimmed.indexOf(":");
    if (colon === -1) return;
    const prop = trimmed.slice(0, colon).trim().toLowerCase();
    const value = trimmed.slice(colon + 1).trim();
    if (prop) decls.push({ prop, value });
  };

  for (let i = 0; i < body.length; i += 1) {
    const ch = body[i];
    if (quote) {
      if (ch === "\\" && i + 1 < body.length) {
        i += 1;
      } else if (ch === quote) {
        quote = null;
      }
      continue;
    }
    if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === "(") {
      depth += 1;
    } else if (ch === ")") {
      depth = Math.max(0, depth - 1);
    } else if (ch === ";" && depth === 0) {
      pushPart(body.slice(start, i));
      start = i + 1;
    }
  }
  pushPart(body.slice(start));
  return decls;
}

function extractCssRules(css) {
  const clean = stripCssComments(css);
  const rules = [];
  const atStack = [];
  const len = clean.length;
  let i = 0;
  let preludeStart = 0;

  const isNestedAtRule = (prelude) =>
    /^@(?:media|supports|container|layer|document|scope)\b/i.test(prelude);

  while (i < len) {
    const ch = clean[i];
    if (ch === '"' || ch === "'") {
      const quote = ch;
      i += 1;
      while (i < len && clean[i] !== quote) {
        if (clean[i] === "\\") i += 1;
        i += 1;
      }
      i += 1;
      continue;
    }
    if (ch === ";") {
      preludeStart = i + 1;
      i += 1;
      continue;
    }
    if (ch === "{") {
      const prelude = clean.slice(preludeStart, i).trim();
      if (isNestedAtRule(prelude)) {
        atStack.push(prelude);
        i += 1;
        preludeStart = i;
        continue;
      }
      // Declaration block: read to matching '}'
      let depth = 1;
      const bodyStart = i + 1;
      i += 1;
      while (i < len && depth > 0) {
        if (clean[i] === '"' || clean[i] === "'") {
          const quote = clean[i];
          i += 1;
          while (i < len && clean[i] !== quote) {
            if (clean[i] === "\\") i += 1;
            i += 1;
          }
        } else if (clean[i] === "{") {
          depth += 1;
        } else if (clean[i] === "}") {
          depth -= 1;
        }
        i += 1;
      }
      const body = clean.slice(bodyStart, i - 1);
      rules.push({
        selector: prelude,
        declarations: parseDeclarations(body),
        atRules: [...atStack],
      });
      preludeStart = i;
      continue;
    }
    if (ch === "}") {
      if (atStack.length > 0) atStack.pop();
      i += 1;
      preludeStart = i;
      continue;
    }
    i += 1;
  }

  return rules;
}

function splitTopLevelCommas(str) {
  const parts = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < str.length; i += 1) {
    if (str[i] === "(") depth += 1;
    else if (str[i] === ")") depth = Math.max(0, depth - 1);
    else if (str[i] === "," && depth === 0) {
      parts.push(str.slice(start, i).trim());
      start = i + 1;
    }
  }
  parts.push(str.slice(start).trim());
  return parts.filter(Boolean);
}

function extractRootVars(rules) {
  const vars = new Map();
  let colorSchemeValue = null;
  for (const rule of rules) {
    const selectors = splitTopLevelCommas(rule.selector).map((s) => s.toLowerCase());
    if (!selectors.includes(":root")) continue;
    for (const { prop, value } of rule.declarations) {
      if (prop === "color-scheme") colorSchemeValue = value;
      else if (prop.startsWith("--")) vars.set(prop, value);
    }
  }
  return { vars, colorSchemeValue };
}

function stripCssFunctions(str) {
  let out = "";
  let i = 0;
  while (i < str.length) {
    if (/[a-zA-Z_-]/.test(str[i])) {
      let j = i;
      while (j < str.length && /[a-zA-Z0-9_-]/.test(str[j])) j += 1;
      if (str[j] === "(") {
        let depth = 1;
        j += 1;
        while (j < str.length && depth > 0) {
          if (str[j] === "(") depth += 1;
          else if (str[j] === ")") depth -= 1;
          j += 1;
        }
        out += " ";
        i = j;
        continue;
      }
    }
    out += str[i];
    i += 1;
  }
  return out;
}

function isChromaticColor(str) {
  if (/var\(\s*--accent\s*\)/i.test(str)) return true;

  // 3, 4, 6, or 8-digit hex
  const hexRe = /#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})\b/gi;
  let m;
  while ((m = hexRe.exec(str)) !== null) {
    const raw = m[1];
    let r;
    let g;
    let b;
    let alpha = 255;
    if (raw.length === 3 || raw.length === 4) {
      r = Number.parseInt(raw[0] + raw[0], 16);
      g = Number.parseInt(raw[1] + raw[1], 16);
      b = Number.parseInt(raw[2] + raw[2], 16);
      if (raw.length === 4) alpha = Number.parseInt(raw[3] + raw[3], 16);
    } else {
      r = Number.parseInt(raw.slice(0, 2), 16);
      g = Number.parseInt(raw.slice(2, 4), 16);
      b = Number.parseInt(raw.slice(4, 6), 16);
      if (raw.length === 8) alpha = Number.parseInt(raw.slice(6, 8), 16);
    }
    if (alpha > 0 && Math.max(r, g, b) - Math.min(r, g, b) >= 24) return true;
  }

  // rgb() / rgba()
  const rgbRe = /rgba?\(\s*(\d+(?:\.\d+)?|\.\d+)(%?)\s*[, ]\s*(\d+(?:\.\d+)?|\.\d+)(%?)\s*[, ]\s*(\d+(?:\.\d+)?|\.\d+)(%?)/gi;
  while ((m = rgbRe.exec(str)) !== null) {
    const r = m[2] === "%" ? Number(m[1]) * 2.55 : Number(m[1]);
    const g = m[4] === "%" ? Number(m[3]) * 2.55 : Number(m[3]);
    const b = m[6] === "%" ? Number(m[5]) * 2.55 : Number(m[5]);
    if (Math.max(r, g, b) - Math.min(r, g, b) >= 24) return true;
  }

  // hsl() / hsla()
  const hslRe = /hsla?\(\s*(?:\d+(?:\.\d+)?|\.\d+)(?:deg|rad|grad|turn)?\s*[, ]\s*(\d+(?:\.\d+)?|\.\d+)%/gi;
  while ((m = hslRe.exec(str)) !== null) {
    if (Number(m[1]) >= 15) return true;
  }

  // oklch(L C H ...) / lch(L C H ...)
  const lchRe = /(ok)?lch\(\s*[^\s,)]+\s+(\d+(?:\.\d+)?|\.\d+)(%?)/gi;
  while ((m = lchRe.exec(str)) !== null) {
    const isOk = Boolean(m[1]);
    const chroma = Number(m[2]);
    const isPct = m[3] === "%";
    if (isPct ? chroma >= 10 : chroma >= (isOk ? 0.04 : 15)) return true;
  }

  // oklab(L a b ...) / lab(L a b ...)
  const labRe = /(ok)?lab\(\s*[^\s,)]+\s+(-?(?:\d+(?:\.\d+)?|\.\d+))(%?)\s+(-?(?:\d+(?:\.\d+)?|\.\d+))(%?)/gi;
  while ((m = labRe.exec(str)) !== null) {
    const isOk = Boolean(m[1]);
    const a = Number(m[2]);
    const b = Number(m[4]);
    const dist = Math.hypot(a, b);
    const anyPct = m[3] === "%" || m[5] === "%";
    if (anyPct ? dist >= 10 : dist >= (isOk ? 0.04 : 15)) return true;
  }

  // CSS named chromatic colors (outside function bodies)
  const bareWords = stripCssFunctions(str).match(/\b[a-z]+\b/gi) ?? [];
  for (const word of bareWords) {
    if (CHROMATIC_NAMED_COLORS.has(word.toLowerCase())) return true;
  }

  return false;
}

function parseLengthPx(token) {
  const m = token.trim().match(/^(-?(?:\d+(?:\.\d+)?|\.\d+))(px|rem|em)$/i);
  if (!m) return null;
  const num = Number(m[1]);
  const unit = m[2].toLowerCase();
  return unit === "px" ? num : num * 16;
}

function hasGlowHaloShadow(value) {
  const layers = splitTopLevelCommas(value);
  let largeBlurCount = 0;
  for (const layer of layers) {
    if (!isChromaticColor(layer)) continue;
    const noFunc = stripCssFunctions(layer).replace(/#[0-9a-f]+/gi, " ");
    const lengths = noFunc
      .split(/\s+/)
      .filter((t) => /^-?(?:\d+(?:\.\d+)?|\.\d+)(?:px|rem|em)$/i.test(t) || t === "0")
      .map((t) => (t === "0" ? 0 : parseLengthPx(t)))
      .filter((n) => n !== null);
    // CSS box-shadow order: offset-x, offset-y, [blur-radius], [spread-radius]
    const blur = lengths[2] ?? 0;
    const spread = lengths[3] ?? 0;
    if (blur >= 20 && spread >= 4) return true;
    if (blur >= 16) largeBlurCount += 1;
  }
  return largeBlurCount >= 2;
}

function resolveFontSizeRem(rawValue, rootVars) {
  let raw = rawValue.replace(/\s*!important\s*$/i, "").trim();
  const varMatch = raw.match(/^var\(\s*(--[A-Za-z0-9_-]+)\s*\)$/);
  if (varMatch && rootVars.has(varMatch[1].toLowerCase())) {
    raw = rootVars.get(varMatch[1].toLowerCase()).trim();
  }
  const remMatch = raw.match(/^(\d+(?:\.\d+)?|\.\d+)rem$/i);
  if (remMatch) return Number(remMatch[1]);
  const emMatch = raw.match(/^(\d+(?:\.\d+)?|\.\d+)em$/i);
  if (emMatch) return Number(emMatch[1]);
  const pctMatch = raw.match(/^(\d+(?:\.\d+)?|\.\d+)%$/);
  if (pctMatch) return Number(pctMatch[1]) / 100;
  const pxMatch = raw.match(/^(\d+(?:\.\d+)?|\.\d+)px$/i);
  if (pxMatch) return Number(pxMatch[1]) / 16;
  return null;
}

function checkBodyFontSize(rules, rootVars) {
  let baseSize = null;
  let smallestMediaSize = null;
  for (const rule of rules) {
    const selectors = splitTopLevelCommas(rule.selector).map((s) => s.toLowerCase());
    if (!selectors.includes("body")) continue;
    for (const { prop, value } of rule.declarations) {
      if (prop !== "font-size") continue;
      const size = resolveFontSizeRem(value, rootVars);
      if (size === null) continue;
      if (rule.atRules.length === 0) {
        baseSize = size;
      } else if (smallestMediaSize === null || size < smallestMediaSize) {
        smallestMediaSize = size;
      }
    }
  }
  if (baseSize === null) return null;
  if (smallestMediaSize !== null && smallestMediaSize < baseSize) return smallestMediaSize;
  return baseSize;
}

function hasBoundedMeasure(rules, rootVars) {
  const seMeasure = rootVars.get("--se-measure")?.trim() ?? "";
  let seMeasureOk = false;
  const seCh = seMeasure.match(/^(\d+(?:\.\d+)?|\.\d+)ch$/i);
  if (seCh && Number(seCh[1]) <= 75) seMeasureOk = true;
  const seRem = seMeasure.match(/^(\d+(?:\.\d+)?|\.\d+)rem$/i);
  if (seRem && Number(seRem[1]) <= 48) seMeasureOk = true;

  for (const rule of rules) {
    // Only inspect declarations inside style rules (never @media headers),
    // and ignore mobile-only @media (max-width: ...) overrides.
    if (rule.atRules.some((at) => /\bmax-width\b/i.test(at))) continue;
    for (const { prop, value } of rule.declarations) {
      const cleanVal = value.replace(/\s*!important\s*$/i, "").trim();
      if (prop === "width") {
        const minRem = cleanVal.match(/^min\(\s*(\d+(?:\.\d+)?|\.\d+)rem\s*,/i);
        if (minRem && Number(minRem[1]) <= 48) return true;
        const minCh = cleanVal.match(/^min\(\s*(\d+(?:\.\d+)?|\.\d+)ch\s*,/i);
        if (minCh && Number(minCh[1]) <= 75) return true;
        if (seMeasureOk && /^min\(\s*var\(\s*--se-measure\s*\)\s*,/i.test(cleanVal)) return true;
      } else if (prop === "max-width") {
        const mwCh = cleanVal.match(/^(\d+(?:\.\d+)?|\.\d+)ch$/i);
        if (mwCh && Number(mwCh[1]) <= 75) return true;
        const mwRem = cleanVal.match(/^(\d+(?:\.\d+)?|\.\d+)rem$/i);
        if (mwRem && Number(mwRem[1]) <= 48) return true;
        if (seMeasureOk && /^var\(\s*--se-measure\s*\)$/i.test(cleanVal)) return true;
      }
    }
  }
  return false;
}

function isOutlineDisabled(prop, value) {
  const clean = value.replace(/\s*!important\s*$/i, "").trim();
  if (prop === "outline-style") {
    return /^none$/i.test(clean);
  }
  if (prop === "outline-width") {
    return /^0(?![.\d])(?:[a-z%]+)?$/i.test(clean);
  }
  if (prop === "outline") {
    return /(?:^|\s)(?:none|0(?![.\d])(?:[a-z%]+)?)(?:\s|$)/i.test(clean);
  }
  return false;
}

function hasValidFocusVisible(rules) {
  const states = new Map();
  for (const rule of rules) {
    const selectors = splitTopLevelCommas(rule.selector);
    for (const sel of selectors) {
      if (!/:focus-visible\b/i.test(sel)) continue;
      const key = sel.toLowerCase();
      if (!states.has(key)) states.set(key, true);
      for (const { prop, value } of rule.declarations) {
        if (prop === "outline" || prop === "outline-style" || prop === "outline-width") {
          states.set(key, !isOutlineDisabled(prop, value));
        }
      }
    }
  }
  if (states.size === 0) return false;
  for (const visible of states.values()) {
    if (!visible) return false;
  }
  return true;
}

function hasResponsiveImgRule(rules) {
  let finalMaxWidth = null;
  for (const rule of rules) {
    const selectors = splitTopLevelCommas(rule.selector).map((s) => s.toLowerCase());
    if (!selectors.includes("img")) continue;
    for (const { prop, value } of rule.declarations) {
      if (prop !== "max-width") continue;
      const clean = value.replace(/\s*!important\s*$/i, "").trim().toLowerCase();
      if (rule.atRules.length === 0) {
        finalMaxWidth = clean;
      } else if (clean === "none") {
        return false;
      }
    }
  }
  return finalMaxWidth !== null && /^100%$|^min\(\s*100%\s*,/.test(finalMaxWidth);
}

function hasBodyOverflowWrap(rules) {
  let finalVal = null;
  for (const rule of rules) {
    const selectors = splitTopLevelCommas(rule.selector).map((s) => s.toLowerCase());
    if (!selectors.includes("body")) continue;
    if (rule.atRules.length > 0) continue;
    for (const { prop, value } of rule.declarations) {
      if (prop === "overflow-wrap" || prop === "word-wrap") {
        finalVal = value.replace(/\s*!important\s*$/i, "").trim().toLowerCase();
      }
    }
  }
  return finalVal !== null && finalVal !== "normal";
}

function isValidSitemapXml(sitemap, expectedSiteUrl, allowedUrls) {
  let rest = sitemap.trim();
  if (rest.startsWith("<?xml")) {
    const declEnd = rest.indexOf("?>");
    if (declEnd === -1) return false;
    rest = rest.slice(declEnd + 2).trim();
  }
  const openRoot = rest.match(/^<urlset\b([^>]*)>/);
  if (!openRoot || !rest.endsWith("</urlset>")) return false;
  if (!/\bxmlns\s*=\s*(?:"http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9"|'http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9')/.test(openRoot[1])) {
    return false;
  }
  const inner = rest.slice(openRoot[0].length, rest.length - "</urlset>".length);

  // Strict balanced-tag validation of <urlset> children.
  const ALLOWED_URL_CHILDREN = new Set(["loc", "lastmod", "changefreq", "priority"]);
  const stack = ["urlset"];
  const locs = [];
  let currentLeafText = "";
  let i = 0;

  while (i < inner.length) {
    if (inner[i] === "<") {
      if (inner.startsWith("<!--", i)) {
        const end = inner.indexOf("-->", i + 4);
        if (end === -1) return false;
        i = end + 3;
        continue;
      }
      const closeMatch = inner.slice(i).match(/^<\/([A-Za-z][A-Za-z0-9:-]*)\s*>/);
      if (closeMatch) {
        const name = closeMatch[1];
        if (stack.length < 2 || stack[stack.length - 1] !== name) return false;
        if (name === "loc") {
          // Reject raw unescaped '&' inside XML text.
          if (/&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)/.test(currentLeafText)) {
            return false;
          }
          locs.push(decodeHtmlEntities(currentLeafText.trim()));
        }
        currentLeafText = "";
        stack.pop();
        i += closeMatch[0].length;
        continue;
      }
      const openMatch = inner.slice(i).match(/^<([A-Za-z][A-Za-z0-9:-]*)(?:\s[^<>]*)?(\/?)>/);
      if (!openMatch) return false;
      const name = openMatch[1];
      const selfClosing = openMatch[2] === "/";
      const parent = stack[stack.length - 1];
      if (parent === "urlset" && name === "url") {
        if (selfClosing) return false;
        stack.push("url");
      } else if (parent === "url" && ALLOWED_URL_CHILDREN.has(name)) {
        if (!selfClosing) {
          stack.push(name);
          currentLeafText = "";
        }
      } else {
        return false;
      }
      i += openMatch[0].length;
      continue;
    }

    const nextLt = inner.indexOf("<", i);
    const chunk = nextLt === -1 ? inner.slice(i) : inner.slice(i, nextLt);
    const top = stack[stack.length - 1];
    if (top === "urlset" || top === "url") {
      if (chunk.trim() !== "") return false;
    } else {
      if (chunk.includes(">")) return false;
      currentLeafText += chunk;
    }
    i = nextLt === -1 ? inner.length : nextLt;
  }

  if (stack.length !== 1 || stack[0] !== "urlset") return false;
  if (!locs.includes(expectedSiteUrl)) return false;
  for (const loc of locs) {
    if (!allowedUrls.has(loc)) return false;
  }
  return true;
}

function scoreDimensions(findings) {
  const dimensions = {};
  for (const dim of DIMENSIONS) {
    let score = 4;
    for (const f of findings) {
      if (f.dimension === dim) score -= SEVERITY_PENALTY[f.severity] ?? 0;
    }
    dimensions[dim] = Math.max(0, score);
  }
  const total = DIMENSIONS.reduce((sum, dim) => sum + dimensions[dim], 0);
  return { dimensions, score: total };
}

export async function auditSite(outPath, factsPath, options = {}) {
  const { facts: parsedFacts } = await readFactsFile(factsPath);
  const facts = validateFacts(parsedFacts);

  const hasDesign = options?.designPath !== undefined && options?.designPath !== null;
  let resolvedColors;
  if (hasDesign) {
    const { design: parsedDesign } = await readDesignFile(options.designPath);
    const validDesign = validateDesign(parsedDesign);
    resolvedColors = resolveDesign(validDesign, facts.brand).colors;
  } else {
    resolvedColors = resolveBrand(facts.brand);
  }

  const outAbs = path.resolve(outPath);
  let outInfo;
  try {
    outInfo = await lstat(outAbs);
  } catch (error) {
    if (error.code === "ENOENT") {
      throw new SiteEngineError("Output folder was not found. Run build.mjs first.");
    }
    throw new SiteEngineError("Output folder could not be opened.");
  }
  if (outInfo.isSymbolicLink()) {
    throw new SiteEngineError("Output folder cannot be a symbolic link.");
  }
  if (!outInfo.isDirectory()) {
    throw new SiteEngineError("Output path is not a folder.");
  }
  let entries;
  try {
    entries = await readdir(outAbs);
  } catch {
    throw new SiteEngineError("Output folder could not be read.");
  }
  if (entries.length === 0) {
    throw new SiteEngineError("Output folder is empty. Run build.mjs first.");
  }
  let outReal;
  try {
    outReal = await realpath(outAbs);
  } catch {
    throw new SiteEngineError("Output folder could not be resolved.");
  }
  await assertNoSymlinksInTree(outReal, outReal);

  const findings = [];
  const add = (id, dimension, severity, file, message, fix) => {
    findings.push({ id, dimension, severity, file, message, fix });
  };

  // Read core artifacts safely (no symlinks, max 2 MB each).
  const markerBuf = await readRegularFileNoFollow(path.join(outReal, MARKER_FILE), MARKER_FILE, MAX_TEXT_BYTES);
  const htmlBuf = await readRegularFileNoFollow(path.join(outReal, "index.html"), "index.html", MAX_TEXT_BYTES);
  const cssBuf = await readRegularFileNoFollow(path.join(outReal, "site.css"), "site.css", MAX_TEXT_BYTES);
  const sitemapBuf = await readRegularFileNoFollow(path.join(outReal, "sitemap.xml"), "sitemap.xml", MAX_TEXT_BYTES);
  const robotsBuf = await readRegularFileNoFollow(path.join(outReal, "robots.txt"), "robots.txt", MAX_TEXT_BYTES);

  if (!markerBuf || markerBuf.toString("utf8") !== MARKER_TEXT) {
    add("missing-marker", "privacyExport", "P0", MARKER_FILE, "Missing or invalid Site Engine marker file.", "Rebuild the site with build.mjs.");
  }
  if (!htmlBuf) add("missing-html", "privacyExport", "P0", "index.html", "Missing index.html.", "Rebuild the site with build.mjs.");
  if (!cssBuf) add("missing-css", "privacyExport", "P0", "site.css", "Missing site.css.", "Rebuild the site with build.mjs.");
  if (!sitemapBuf) add("missing-sitemap", "privacyExport", "P0", "sitemap.xml", "Missing sitemap.xml.", "Rebuild the site with build.mjs.");
  if (!robotsBuf) add("missing-robots", "privacyExport", "P0", "robots.txt", "Missing robots.txt.", "Rebuild the site with build.mjs.");

  const html = htmlBuf ? htmlBuf.toString("utf8") : "";
  const css = cssBuf ? cssBuf.toString("utf8") : "";
  const sitemap = sitemapBuf ? sitemapBuf.toString("utf8") : "";
  const robots = robotsBuf ? robotsBuf.toString("utf8") : "";
  const allowedUrls = allowedUrlSet(facts);

  const htmlTokens = html ? scanHtml(html) : [];
  const openTokens = htmlTokens.filter((t) => t.type === "open");
  const scriptTokens = htmlTokens.filter((t) => t.type === "script");
  const cssRules = css ? extractCssRules(css) : [];

  // 1. privacyExport checks
  if (html) {
    const badHtmlUrls = findUnallowlistedUrlsInHtml(htmlTokens, allowedUrls);
    if (badHtmlUrls.length > 0) {
      add(
        "unallowlisted-url",
        "privacyExport",
        "P0",
        "index.html",
        `Unallowlisted URL found in index.html: ${badHtmlUrls.join(", ")}`,
        "Remove external hosts, CDNs, fonts, or trackers; only facts links and standard schema/sitemap namespaces are allowed.",
      );
    }
  }
  for (const [name, content, opts] of [
    ["site.css", css, { isCss: true }],
    ["sitemap.xml", sitemap, { decodeXml: true }],
    ["robots.txt", robots, {}],
  ]) {
    if (!content) continue;
    const badUrls = findUnallowlistedUrlsInPlain(content, allowedUrls, opts);
    if (badUrls.length > 0) {
      add(
        "unallowlisted-url",
        "privacyExport",
        "P0",
        name,
        `Unallowlisted URL found in ${name}: ${badUrls.join(", ")}`,
        "Remove external hosts, CDNs, fonts, or trackers; only facts links and standard schema/sitemap namespaces are allowed.",
      );
    }
  }

  if (html) {
    if (htmlTokens.some((tok) => tok.type === "comment")) {
      add("html-comment", "privacyExport", "P0", "index.html", "HTML comments are not allowed in built output.", "Remove HTML comments from index.html.");
    }

    const hasMalformedHtml = htmlTokens.some(
      (tok) =>
        tok.type === "malformed" ||
        tok.malformed === true ||
        (tok.type === "other" && !/^<!DOCTYPE html>$/i.test(tok.raw.trim())),
    );
    if (hasMalformedHtml) {
      add("malformed-html", "privacyExport", "P0", "index.html", "Malformed HTML markup or disallowed declaration found in index.html.", "Rebuild index.html cleanly with build.mjs.");
    }

    let flaggedProtoRel = false;
    let flaggedUnsafeScheme = false;
    let flaggedInlineStyle = false;
    let flaggedDisallowedEntity = false;
    const foundForbidden = new Set();

    const inspectUrlValue = (attrName, rawVal) => {
      const candidates =
        attrName === "srcset" || attrName === "imagesrcset"
          ? rawVal.split(",").map((part) => part.trim().split(/[ \t\n\f\r]+/, 1)[0] ?? "")
          : [rawVal];
      for (const candidate of candidates) {
        const stripped = candidate.replace(/[\t\r\n]+/g, "").replace(/^[\u0000-\u0020]+/, "");
        const slashNormalized = stripped.replaceAll("\\", "/");
        const compact = candidate.replace(/[\u0000-\u0020]+/g, "");
        if (!flaggedProtoRel && slashNormalized.startsWith("//")) {
          flaggedProtoRel = true;
          add("protocol-relative-url", "privacyExport", "P0", "index.html", `Protocol-relative URL found in ${attrName} attribute: ${stripped}`, "Remove protocol-relative URLs from HTML.");
        }
        if (!flaggedUnsafeScheme && /^(?:javascript|data):/i.test(compact)) {
          flaggedUnsafeScheme = true;
          add("unsafe-uri-scheme", "privacyExport", "P0", "index.html", `Unsafe URI scheme found in ${attrName} attribute.`, "Remove javascript: and data: URIs.");
        }
      }
    };

    for (const tok of [...openTokens, ...scriptTokens]) {
      if (tok.type === "open" && !ALLOWED_HTML_TAGS.has(tok.name)) {
        foundForbidden.add(`<${tok.name}>`);
      }

      // Inline event handlers (on*=), inline style attributes, and URL-bearing attributes on any tag
      let flaggedHandlerOnTag = false;
      for (const { name: attrName, value, rawValue } of tok.allAttrs) {
        if (!flaggedHandlerOnTag && /^on[a-z]+$/.test(attrName)) {
          flaggedHandlerOnTag = true;
          add("inline-event-handler", "privacyExport", "P0", "index.html", `Inline event handler attribute "${attrName}" is not allowed.`, "Remove inline JavaScript event handlers.");
        }
        if (!flaggedInlineStyle && attrName === "style") {
          flaggedInlineStyle = true;
          add("inline-style-attr", "privacyExport", "P0", "index.html", "Inline style attribute is not allowed in index.html.", "Move all styles into site.css.");
        }
        if (URL_ATTRS.has(attrName)) {
          if (!flaggedDisallowedEntity && hasDisallowedHtmlEntity(rawValue)) {
            flaggedDisallowedEntity = true;
            add("disallowed-html-entity", "privacyExport", "P0", "index.html", `Disallowed HTML character reference found in ${attrName} attribute.`, "Use plain URLs escaped only with standard &amp;, &lt;, &gt;, &quot;, or &#39;.");
          }
          inspectUrlValue(attrName, value);
        }
      }

      // Disallow <meta http-equiv="refresh"> and unsafe URLs in http-equiv content
      if (tok.type === "open" && tok.name === "meta") {
        const hasRefresh = tok.allAttrs.some(
          (a) => a.name === "http-equiv" && a.value.trim().toLowerCase() === "refresh",
        );
        const hasHttpEquiv = tok.allAttrs.some((a) => a.name === "http-equiv");
        if (hasRefresh) {
          add("meta-refresh", "privacyExport", "P0", "index.html", '<meta http-equiv="refresh"> redirects are not allowed.', "Remove meta refresh tags from index.html.");
        } else if (hasHttpEquiv) {
          for (const { name: attrName, value, rawValue } of tok.allAttrs) {
            if (attrName !== "content") continue;
            if (!flaggedDisallowedEntity && hasDisallowedHtmlEntity(rawValue)) {
              flaggedDisallowedEntity = true;
              add("disallowed-html-entity", "privacyExport", "P0", "index.html", "Disallowed HTML character reference found in meta content attribute.", "Use standard HTML escaping only.");
            }
            const urlParam = value.match(/\burl\s*=\s*['"]?([^'";\s]+)/i);
            if (urlParam) inspectUrlValue("content", urlParam[1]);
          }
        }
      }
    }

    if (foundForbidden.size > 0) {
      add("forbidden-html-tag", "privacyExport", "P0", "index.html", `Forbidden HTML element found: ${[...foundForbidden].join(", ")}`, "Remove disallowed HTML elements and keep only static semantic tags emitted by build.mjs.");
    }

    // <link> allowlist
    for (const tok of openTokens) {
      if (tok.name !== "link") continue;
      const rel = (tok.attrs.get("rel") ?? "").trim().toLowerCase();
      const href = (tok.attrs.get("href") ?? "").trim();
      const okCanonical = rel === "canonical" && href === facts.siteUrl;
      const okStylesheet = rel === "stylesheet" && href === "site.css";
      if (!okCanonical && !okStylesheet) {
        add("disallowed-link-tag", "privacyExport", "P0", "index.html", `Disallowed <link> tag found (rel="${rel}", href="${href}").`, "Keep only canonical and local site.css <link> tags.");
      }
    }

    // Referrer meta tag: require >= 1 and EVERY referrer meta must be no-referrer
    const referrerMetas = openTokens.filter(
      (tok) => tok.name === "meta" && (tok.attrs.get("name") ?? "").trim().toLowerCase() === "referrer",
    );
    const referrerValid =
      referrerMetas.length > 0 &&
      referrerMetas.every((tok) => (tok.attrs.get("content") ?? "").trim().toLowerCase() === "no-referrer");
    if (!referrerValid) {
      add("missing-referrer-policy", "privacyExport", "P0", "index.html", 'Missing or overridden <meta name="referrer" content="no-referrer">.', 'Keep only <meta name="referrer" content="no-referrer"> in <head>.');
    }

    // Script & JSON-LD integrity
    if (scriptTokens.length !== 1 || !scriptTokens[0].closed) {
      add("script-count", "privacyExport", "P0", "index.html", `Expected exactly 1 closed <script> block (JSON-LD), found ${scriptTokens.length}.`, "Keep only the single application/ld+json script block.");
    } else {
      const scriptTok = scriptTokens[0];
      const hasSrc = scriptTok.allAttrs.some((a) => a.name === "src");
      if ((scriptTok.attrs.get("type") ?? "").trim().toLowerCase() !== "application/ld+json" || hasSrc) {
        add("invalid-script-tag", "privacyExport", "P0", "index.html", "The single <script> block must be an inline application/ld+json block.", "Remove external script sources or non-JSON-LD script types.");
      } else if (scriptTok.body.includes("<")) {
        add("unsafe-script-content", "privacyExport", "P0", "index.html", 'JSON-LD script block contains a raw "<" character.', "Escape < as \\u003c in JSON-LD by rebuilding with build.mjs.");
      } else {
        try {
          const ld = JSON.parse(scriptTok.body);
          const expectedType = facts.location && typeof facts.location === "object" ? "LocalBusiness" : "Organization";
          if (
            ld["@context"] !== "https://schema.org" ||
            ld["@type"] !== expectedType ||
            ld.name !== facts.name ||
            ld.url !== facts.siteUrl
          ) {
            add("jsonld-mismatch", "privacyExport", "P0", "index.html", "JSON-LD metadata does not match facts.json.", "Regenerate index.html from facts.json with build.mjs.");
          }
        } catch {
          add("jsonld-invalid", "privacyExport", "P0", "index.html", "JSON-LD script block is not valid JSON.", "Regenerate valid JSON-LD with build.mjs.");
        }
      }
    }
  }

  if (css) {
    const cleanCss = stripCssComments(css);
    if (cleanCss.includes("\\")) {
      add("css-escape", "privacyExport", "P0", "site.css", "CSS backslash escapes are not allowed in site.css.", "Remove backslash escape sequences from site.css.");
    }
    if (/url\s*\(/i.test(cleanCss)) {
      add("css-url-directive", "privacyExport", "P0", "site.css", "CSS url(...) directive is not allowed.", "Remove url(...) references from site.css.");
    }
    if (/@import\b/i.test(cleanCss)) {
      add("css-import", "privacyExport", "P0", "site.css", "CSS @import directive is not allowed.", "Remove @import from site.css.");
    }
    if (/@font-face\b/i.test(cleanCss)) {
      add("css-font-face", "privacyExport", "P0", "site.css", "CSS @font-face rule is not allowed.", "Use local/system font stacks without @font-face.");
    }
    if (/(?:^|[^:])\/\/[^\s"'()]+/.test(cleanCss)) {
      add("css-protocol-relative", "privacyExport", "P0", "site.css", "Protocol-relative URL found in site.css.", "Remove protocol-relative URLs from site.css.");
    }
    if (/\b(?:javascript|data):/i.test(cleanCss)) {
      add("css-unsafe-uri", "privacyExport", "P0", "site.css", "Unsafe javascript: or data: URI found in site.css.", "Remove unsafe URIs from site.css.");
    }
  }

  if (sitemap && !isValidSitemapXml(sitemap, facts.siteUrl, allowedUrls)) {
    add("invalid-sitemap", "privacyExport", "P0", "sitemap.xml", "sitemap.xml is malformed or missing required namespace/siteUrl entry.", "Regenerate sitemap.xml with build.mjs.");
  }

  // Image metadata check in --out/images
  const checkedImagePaths = new Set();
  const imagesDir = path.join(outReal, "images");
  let imagesDirInfo = null;
  try {
    imagesDirInfo = await lstat(imagesDir);
  } catch (error) {
    if (error.code !== "ENOENT") throw new SiteEngineError("Could not inspect images folder.");
  }
  if (imagesDirInfo?.isDirectory()) {
    let imageFiles;
    try {
      imageFiles = (await readdir(imagesDir)).sort();
    } catch {
      throw new SiteEngineError("Could not read images folder.");
    }
    for (const fileName of imageFiles) {
      const rel = `images/${fileName}`;
      const fullImg = path.join(imagesDir, fileName);
      checkedImagePaths.add(fullImg);
      const buf = await readRegularFileNoFollow(fullImg, rel, MAX_IMAGE_BYTES);
      if (!buf) continue;
      const check = checkCleanImageBytes(buf);
      if (!check.ok) {
        add("image-metadata", "privacyExport", "P0", rel, `${rel}: ${check.reason}`, "Strip image metadata by rebuilding with build.mjs.");
      }
    }
  }

  // 2. accessibility checks
  const { vars: rootVars, colorSchemeValue } = extractRootVars(cssRules);

  if (html) {
    const htmlTok = openTokens.find((tok) => tok.name === "html");
    const lang = (htmlTok?.attrs.get("lang") ?? "").trim();
    if (!lang) {
      add("missing-lang", "accessibility", "P1", "index.html", "Missing non-empty lang attribute on <html>.", 'Set <html lang="en"> (or the page language).');
    }

    // <title> text (ignoring HTML comments)
    let inTitle = false;
    let sawTitle = false;
    let titleText = "";
    for (const tok of htmlTokens) {
      if (tok.type === "open" && tok.name === "title" && !sawTitle) {
        inTitle = true;
        sawTitle = true;
      } else if (tok.type === "close" && tok.name === "title" && inTitle) {
        inTitle = false;
      } else if (inTitle && tok.type === "text") {
        titleText += tok.text;
      }
    }
    if (!sawTitle || titleText.trim() === "") {
      add("missing-title", "accessibility", "P1", "index.html", "Missing non-empty <title> element.", "Add a descriptive <title> in <head>.");
    }

    // Headings hierarchy
    const headingLevels = openTokens
      .filter((tok) => /^h[1-6]$/.test(tok.name))
      .map((tok) => Number(tok.name[1]));
    const h1Count = headingLevels.filter((lvl) => lvl === 1).length;
    if (h1Count !== 1) {
      add("h1-count", "accessibility", "P1", "index.html", `Expected exactly one <h1>, found ${h1Count}.`, "Use a single <h1> for the business name.");
    }
    for (let i = 1; i < headingLevels.length; i += 1) {
      if (headingLevels[i] > headingLevels[i - 1] + 1) {
        add("heading-skip", "accessibility", "P1", "index.html", `Heading level skipped from h${headingLevels[i - 1]} to h${headingLevels[i]}.`, "Keep heading levels monotonic without skipping levels.");
        break;
      }
    }

    // Skip link & target id
    const allIds = new Set();
    for (const tok of openTokens) {
      const id = tok.attrs.get("id");
      if (id) allIds.add(id);
    }
    const anchorTokens = openTokens.filter((tok) => tok.name === "a");
    const skipAnchor = anchorTokens.find((tok) => {
      const classes = (tok.attrs.get("class") ?? "").split(/\s+/);
      const href = tok.attrs.get("href") ?? "";
      return classes.includes("skip") || href.startsWith("#");
    });
    const skipHref = skipAnchor ? skipAnchor.attrs.get("href") ?? "" : "";
    if (!skipAnchor || !skipHref.startsWith("#") || !allIds.has(skipHref.slice(1))) {
      add("missing-skip-link", "accessibility", "P1", "index.html", "Missing skip-to-content link pointing to an existing element id.", 'Add <a class="skip" href="#content"> pointing to <main id="content">.');
    }

    // External <a> rel="noopener noreferrer"
    for (const tok of anchorTokens) {
      const href = (tok.attrs.get("href") ?? "").trim();
      if (/^https?:\/\//i.test(href)) {
        const relTokens = new Set((tok.attrs.get("rel") ?? "").toLowerCase().split(/\s+/).filter(Boolean));
        if (!relTokens.has("noopener") || !relTokens.has("noreferrer")) {
          add("external-link-rel", "accessibility", "P1", "index.html", `External link "${href}" is missing rel="noopener noreferrer".`, 'Add rel="noopener noreferrer" to every external link.');
        }
      }
    }

    // <img> alt & local src existence/path safety
    const checkLocalImgPath = async (src) => {
      const normalizedSrc = src.replace(/[\t\r\n]+/g, "").replace(/^[\u0000-\u0020]+/, "").replaceAll("\\", "/");
      if (/^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(normalizedSrc)) {
        add(
          "external-img-src",
          "privacyExport",
          "P0",
          "index.html",
          `Image src "${src}" must be a local file inside the output folder, not an external or scheme URI.`,
          "Bundle local images via build.mjs so every <img> points to a local file in images/.",
        );
        return;
      }
      if (
        src.includes("\\") ||
        src.includes("?") ||
        src.includes("#") ||
        path.posix.isAbsolute(src) ||
        src.split("/").some((seg) => seg === ".." || seg === "" || seg === ".")
      ) {
        throw new SiteEngineError(`Image path escapes output folder: ${src}`);
      }
      const fullImg = path.resolve(outReal, src);
      if (!isInside(outReal, fullImg)) {
        throw new SiteEngineError(`Image path escapes output folder: ${src}`);
      }
      const existsBuf = await readRegularFileNoFollow(fullImg, src, MAX_IMAGE_BYTES);
      if (!existsBuf) {
        add("missing-img-file", "accessibility", "P1", "index.html", `Referenced image file is missing: ${src}`, "Rebuild with build.mjs so every referenced image exists.");
      } else if (!checkedImagePaths.has(fullImg)) {
        checkedImagePaths.add(fullImg);
        const check = checkCleanImageBytes(existsBuf);
        if (!check.ok) {
          add("image-metadata", "privacyExport", "P0", src, `${src}: ${check.reason}`, "Strip image metadata by rebuilding with build.mjs.");
        }
      }
    };

    for (const tok of openTokens) {
      if (tok.name !== "img") continue;
      const src = (tok.attrs.get("src") ?? "").trim();
      const alt = (tok.attrs.get("alt") ?? "").trim();
      if (!alt) {
        add("missing-img-alt", "accessibility", "P1", "index.html", `Image "${src || "(unknown)"}" is missing non-empty alt text.`, "Provide descriptive alt text for every image.");
      }
      if (!src) {
        add("missing-img-src", "accessibility", "P1", "index.html", "Image is missing a non-empty src attribute.", "Set src to a local image file inside the output folder.");
      } else {
        await checkLocalImgPath(src);
      }
      const srcset = (tok.attrs.get("srcset") ?? "").trim();
      if (srcset) {
        for (const part of srcset.split(",")) {
          const candidate = part.trim().split(/\s+/, 1)[0] ?? "";
          if (candidate) await checkLocalImgPath(candidate);
        }
      }
    }
  }

  // Contrast checks on resolved colors and CSS :root colors
  const checkContrastPairs = (palette, sourceLabel) => {
    const pairs = [
      ["text", palette.text, "background", palette.background],
      ["accent", palette.accent, "background", palette.background],
    ];
    const hasSurface = Boolean(palette.surface && palette.surface !== palette.background);
    const hasMuted = Boolean(palette.muted && palette.muted !== palette.text);
    if (hasSurface) {
      pairs.push(["text", palette.text, "surface", palette.surface]);
      pairs.push(["accent", palette.accent, "surface", palette.surface]);
    }
    if (hasMuted) pairs.push(["muted", palette.muted, "background", palette.background]);
    if (hasSurface && hasMuted) pairs.push(["muted", palette.muted, "surface", palette.surface]);

    for (const [fgRole, fgHex, bgRole, bgHex] of pairs) {
      if (!normalizeHex(fgHex) || !normalizeHex(bgHex)) continue;
      const ratio = contrastRatio(fgHex, bgHex);
      if (ratio < TEXT_CONTRAST) {
        add(
          `contrast-${sourceLabel}-${fgRole}-${bgRole}`,
          "accessibility",
          "P1",
          "site.css",
          `${fgRole} ${fgHex} on ${bgRole} ${bgHex} fails WCAG AA contrast (${ratio.toFixed(2)}:1; need 4.5:1).`,
          "Adjust colors in facts.json or design.md so contrast is at least 4.5:1.",
        );
      }
    }
  };
  checkContrastPairs(resolvedColors, "resolved");

  if (css) {
    const cssPalette = {
      background: normalizeHex(rootVars.get("--bg")),
      text: normalizeHex(rootVars.get("--text")),
      accent: normalizeHex(rootVars.get("--accent")),
      surface: normalizeHex(rootVars.get("--se-surface")),
      muted: normalizeHex(rootVars.get("--se-muted")),
    };
    if (
      cssPalette.background &&
      cssPalette.text &&
      cssPalette.accent &&
      (cssPalette.background !== resolvedColors.background ||
        cssPalette.text !== resolvedColors.text ||
        cssPalette.accent !== resolvedColors.accent ||
        (cssPalette.surface && cssPalette.surface !== resolvedColors.surface) ||
        (cssPalette.muted && cssPalette.muted !== resolvedColors.muted))
    ) {
      checkContrastPairs(cssPalette, "css");
    }

    if (!hasValidFocusVisible(cssRules)) {
      add("missing-focus-visible", "accessibility", "P1", "site.css", "Missing visible :focus-visible outline rule in site.css.", "Keep a visible :focus-visible outline using var(--accent).");
    }
  }

  // 3. themingTokens checks
  if (css) {
    const missingTokens = [];
    for (const token of ["--bg", "--text", "--accent"]) {
      if (!rootVars.has(token)) missingTokens.push(token);
    }
    if (!colorSchemeValue) missingTokens.push("color-scheme");
    if (missingTokens.length > 0) {
      add(
        "missing-root-tokens",
        "themingTokens",
        "P1",
        "site.css",
        `:root is missing required declarations: ${missingTokens.join(", ")}.`,
        "Declare color-scheme, --bg, --text, and --accent in :root.",
      );
    } else {
      const mismatches = [];
      const expectedPairs = [
        ["--bg", resolvedColors.background],
        ["--text", resolvedColors.text],
        ["--accent", resolvedColors.accent],
      ];
      if (hasDesign) {
        expectedPairs.push(
          ["--se-surface", resolvedColors.surface],
          ["--se-muted", resolvedColors.muted],
          ["--se-border", resolvedColors.border],
        );
      }
      for (const [token, expected] of expectedPairs) {
        const rawActual = rootVars.get(token);
        const actual = normalizeHex(rawActual);
        if (actual !== expected) {
          mismatches.push(`${token} is ${actual ?? rawActual ?? "missing"} (expected ${expected})`);
        }
      }
      if (!hasDesign) {
        const extraDesignTokens = [...rootVars.keys()].filter((k) => k.startsWith("--se-"));
        if (extraDesignTokens.length > 0) {
          mismatches.push(`site.css declares design tokens (${extraDesignTokens.slice(0, 3).join(", ")}) without --design`);
        }
      }
      if (mismatches.length > 0) {
        add(
          "root-color-mismatch",
          "themingTokens",
          "P1",
          "site.css",
          `Built :root colors do not match resolved colors: ${mismatches.join("; ")}.`,
          "Pass --design if the site was built with a design.md file, or rebuild with build.mjs.",
        );
      }
    }

    const rawHexes = [];
    for (const rule of cssRules) {
      const selectors = splitTopLevelCommas(rule.selector).map((s) => s.toLowerCase());
      if (selectors.every((s) => s === ":root")) continue;
      for (const { value } of rule.declarations) {
        const found = value.match(/#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})\b/gi);
        if (found) rawHexes.push(...found);
      }
    }
    if (rawHexes.length > 0) {
      add(
        "untokenized-hex",
        "themingTokens",
        "P2",
        "site.css",
        `Hardcoded hex color(s) found outside :root: ${[...new Set(rawHexes)].join(", ")}.`,
        "Reference CSS custom properties declared in :root instead of raw hex values.",
      );
    }
  }

  // 4. responsiveMotion checks
  if (html) {
    const viewportTok = openTokens.find(
      (tok) => tok.name === "meta" && (tok.attrs.get("name") ?? "").trim().toLowerCase() === "viewport",
    );
    const viewportContent = viewportTok ? viewportTok.attrs.get("content") ?? "" : "";
    if (!viewportTok || !viewportContent.trim()) {
      add("missing-viewport", "responsiveMotion", "P1", "index.html", 'Missing <meta name="viewport"> tag.', 'Include <meta name="viewport" content="width=device-width, initial-scale=1">.');
    } else if (/user-scalable\s*=\s*(?:no|0)\b|maximum-scale\s*=\s*1(?:\.0+)?\b/i.test(viewportContent)) {
      add("viewport-disables-zoom", "responsiveMotion", "P1", "index.html", "Viewport meta tag disables pinch-to-zoom.", "Remove user-scalable=no and maximum-scale=1 from viewport meta.");
    }
  }

  if (css) {
    if (!hasResponsiveImgRule(cssRules)) {
      add("missing-responsive-img", "responsiveMotion", "P1", "site.css", "Missing img { max-width: 100%; } rule.", "Add max-width: 100%; height: auto; to img rules.");
    }
    if (!hasBodyOverflowWrap(cssRules)) {
      add("missing-overflow-wrap", "responsiveMotion", "P2", "site.css", "Missing overflow-wrap guard on body.", "Add overflow-wrap: anywhere; on body to prevent horizontal overflow.");
    }
    if (!hasBoundedMeasure(cssRules, rootVars)) {
      add("unbounded-measure", "responsiveMotion", "P2", "site.css", "Missing bounded reading measure (<= 75ch or <= 48rem).", "Constrain container width to <= 75ch or <= 48rem.");
    }
    const bodySizeRem = checkBodyFontSize(cssRules, rootVars);
    if (bodySizeRem === null || bodySizeRem < 1.0) {
      add("small-body-font", "responsiveMotion", "P1", "site.css", `Body font-size is below 1rem (${bodySizeRem === null ? "missing" : `${bodySizeRem}rem`}).`, "Set body font-size to at least 1rem (16px).");
    }

    const isReducedMotionAt = (at) => /@media\b[^{]*prefers-reduced-motion\s*:\s*reduce/i.test(at);
    let hasMotion = false;
    let hasReducedMotionGuard = false;
    for (const rule of cssRules) {
      if (rule.atRules.some(isReducedMotionAt)) {
        hasReducedMotionGuard = true;
        continue;
      }
      for (const { prop, value } of rule.declarations) {
        if (/^(?:transition|animation)(?:-[a-z]+)?$/.test(prop)) {
          const clean = value.replace(/\s*!important\s*$/i, "").trim().toLowerCase();
          if (clean !== "none" && clean !== "0s" && clean !== "0ms") {
            hasMotion = true;
          }
        }
      }
    }
    if (hasMotion && !hasReducedMotionGuard) {
      add(
        "missing-reduced-motion",
        "responsiveMotion",
        "P1",
        "site.css",
        "CSS uses transitions or animations without a @media (prefers-reduced-motion: reduce) guard.",
        "Add @media (prefers-reduced-motion: reduce) disabling transitions and animations.",
      );
    }
  }

  // 5. craftFloor checks
  if (css) {
    let flaggedGradientText = false;
    let flaggedGlowHalo = false;
    let flaggedSideStripe = false;

    for (const rule of cssRules) {
      for (const { prop, value } of rule.declarations) {
        if (!flaggedGradientText && (prop === "background-clip" || prop === "-webkit-background-clip") && /\btext\b/i.test(value)) {
          flaggedGradientText = true;
          add("craft-gradient-text", "craftFloor", "P2", "site.css", "Gradient text (background-clip: text) violates craft-floor guidelines.", "Use solid WCAG AA text colors instead of clipped gradients.");
        }
        if (!flaggedGlowHalo && prop === "box-shadow" && hasGlowHaloShadow(value)) {
          flaggedGlowHalo = true;
          add("craft-glow-halo", "craftFloor", "P2", "site.css", "Decorative colored glow box-shadow violates craft-floor guidelines.", "Use flat, hairline, or subtle neutral elevation shadows instead of glow halos.");
        }
      }

      if (!flaggedSideStripe) {
        const selectors = splitTopLevelCommas(rule.selector);
        const isCardOrSection = selectors.some((sel) =>
          /(?:^|[\s>+~])(?:section|article|li)(?:$|[\s>+~,:.[#])|\.(?:card)(?:$|[\s>+~,:.[#])/i.test(sel),
        );
        if (isCardOrSection) {
          let widthPx = null;
          let colorVal = null;
          for (const { prop, value } of rule.declarations) {
            if (prop === "border-left" || prop === "border-inline-start") {
              const widthToken = value.match(/((?:\d+(?:\.\d+)?|\.\d+)(?:px|rem|em))/i);
              const px = widthToken ? parseLengthPx(widthToken[1]) : null;
              if (px !== null && px >= 3 && isChromaticColor(value)) {
                add("craft-side-stripe", "craftFloor", "P3", "site.css", `Decorative accent side-stripe border found on "${rule.selector}".`, "Remove decorative accent left-stripe borders on cards or sections.");
                flaggedSideStripe = true;
                break;
              }
            } else if (prop === "border-left-width" || prop === "border-inline-start-width") {
              widthPx = parseLengthPx(value.replace(/\s*!important\s*$/i, ""));
            } else if (prop === "border-left-color" || prop === "border-inline-start-color") {
              colorVal = value;
            }
          }
          if (!flaggedSideStripe && widthPx !== null && widthPx >= 3 && colorVal && isChromaticColor(colorVal)) {
            add("craft-side-stripe", "craftFloor", "P3", "site.css", `Decorative accent side-stripe border found on "${rule.selector}".`, "Remove decorative accent left-stripe borders on cards or sections.");
            flaggedSideStripe = true;
          }
        }
      }
    }
  }

  const { dimensions, score } = scoreDimensions(findings);
  const passed = findings.every((f) => f.severity !== "P0" && f.severity !== "P1");
  return {
    schemaVersion: 1,
    passed,
    score,
    maxScore: 20,
    dimensions,
    findings,
  };
}

function parseArgs(argv) {
  let facts = null;
  let out = null;
  let design = null;
  let json = false;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--json") {
      json = true;
      continue;
    }
    if (arg !== "--facts" && arg !== "--out" && arg !== "--design") {
      throw new SiteEngineError(USAGE);
    }
    const value = argv[index + 1];
    if (!value || value.startsWith("--")) throw new SiteEngineError(USAGE);
    if (arg === "--facts") {
      if (facts !== null) throw new SiteEngineError(USAGE);
      facts = value;
    } else if (arg === "--out") {
      if (out !== null) throw new SiteEngineError(USAGE);
      out = value;
    } else {
      if (design !== null) throw new SiteEngineError(USAGE);
      design = value;
    }
    index += 1;
  }
  if (!facts || !out) throw new SiteEngineError(USAGE);
  return { facts, out, design, json };
}

function formatPlainReport(result) {
  const lines = [
    `Site Engine QA: ${result.passed ? "PASS" : "FAIL"} (${result.score}/${result.maxScore})`,
    `Dimensions: privacyExport ${result.dimensions.privacyExport}/4, accessibility ${result.dimensions.accessibility}/4, themingTokens ${result.dimensions.themingTokens}/4, responsiveMotion ${result.dimensions.responsiveMotion}/4, craftFloor ${result.dimensions.craftFloor}/4`,
  ];
  if (result.findings.length === 0) {
    lines.push("No findings.");
  } else {
    for (const f of result.findings) {
      lines.push(`[${f.severity}] (${f.dimension}) ${f.file}: ${f.message} Fix: ${f.fix}`);
    }
  }
  return `${lines.join("\n")}\n`;
}

async function main() {
  const { facts, out, design, json } = parseArgs(process.argv.slice(2));
  const result = await auditSite(out, facts, design ? { designPath: design } : {});
  if (json) {
    process.stdout.write(`${JSON.stringify(result)}\n`);
  } else {
    process.stdout.write(formatPlainReport(result));
  }
  if (!result.passed) process.exitCode = 1;
}

const invokedDirectly =
  process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (invokedDirectly) {
  main().catch((error) => {
    const message = error instanceof Error && error.message ? error.message : "Site Engine QA failed.";
    process.stderr.write(`${message}\n`);
    process.exitCode = 1;
  });
}
