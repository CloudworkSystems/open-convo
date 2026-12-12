#!/usr/bin/env node
import { constants } from "node:fs";
import { lstat, open, readdir, realpath } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

import { contrastRatio, normalizeHex, resolveBrand } from "./contrast.mjs";
import { readDesignFile, resolveDesign, validateDesign } from "./design.mjs";
import { SiteEngineError } from "./errors.mjs";
import { escapeText } from "./escape.mjs";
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

function isInside(root, candidate) {
  const rel = path.relative(root, candidate);
  return rel === "" || (rel !== ".." && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel));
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
    const fdInfo = await handle.stat();
    if (!fdInfo.isFile()) {
      throw new SiteEngineError(`Output entry is not a regular file: ${displayName}`);
    }
    if (fdInfo.size > maxBytes) {
      const limitLabel = maxBytes === MAX_TEXT_BYTES ? "2 MB" : "32 MB";
      throw new SiteEngineError(`Output file is too large (maximum ${limitLabel}): ${displayName}`);
    }
    const buf = Buffer.alloc(fdInfo.size);
    let offset = 0;
    while (offset < fdInfo.size) {
      const { bytesRead } = await handle.read(buf, offset, fdInfo.size - offset, offset);
      if (bytesRead === 0) break;
      offset += bytesRead;
    }
    if (offset !== fdInfo.size) {
      throw new SiteEngineError(`Could not read output file completely: ${displayName}`);
    }
    return buf;
  } finally {
    await handle.close();
  }
}

async function assertNoSymlinksInTree(rootReal, currentDir, relPrefix = "") {
  const entries = (await readdir(currentDir)).sort();
  for (const name of entries) {
    const rel = relPrefix ? `${relPrefix}/${name}` : name;
    const full = path.join(currentDir, name);
    const info = await lstat(full);
    if (info.isSymbolicLink()) {
      throw new SiteEngineError(`Output folder contains a symbolic link: ${rel}`);
    }
    if (info.isDirectory()) {
      await assertNoSymlinksInTree(rootReal, full, rel);
    } else if (!info.isFile()) {
      throw new SiteEngineError(`Output folder contains a non-regular file: ${rel}`);
    } else {
      const real = await realpath(full);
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

function findUnallowlistedUrls(text, allowed) {
  const matches = text.match(/https?:\/\/[^\s"'<>)]+/gi) ?? [];
  const bad = [];
  for (const raw of matches) {
    const cleaned = raw.replaceAll("&amp;", "&").replace(/[.,;]+$/, "");
    if (!allowed.has(cleaned)) bad.push(cleaned);
  }
  return [...new Set(bad)];
}

function parseAttributes(tagText) {
  const attrs = new Map();
  const attrRe = /([A-Za-z_:][-A-Za-z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
  // Skip opening "<tagname"
  const spaceIdx = tagText.search(/\s/);
  if (spaceIdx === -1) return attrs;
  const body = tagText.slice(spaceIdx, tagText.endsWith("/>") ? -2 : -1);
  let match;
  while ((match = attrRe.exec(body)) !== null) {
    const name = match[1].toLowerCase();
    const val = match[2] ?? match[3] ?? match[4] ?? "";
    attrs.set(name, val);
  }
  return attrs;
}

function stripScriptBlocks(html) {
  return html.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, "");
}

function stripCssComments(css) {
  return css.replace(/\/\*[\s\S]*?\*\//g, "");
}

function extractRootVars(css) {
  const clean = stripCssComments(css);
  const vars = new Map();
  let colorSchemeValue = null;
  const rootRe = /:root\s*\{([^}]*)\}/gi;
  let match;
  while ((match = rootRe.exec(clean)) !== null) {
    const body = match[1];
    for (const decl of body.split(";")) {
      const colon = decl.indexOf(":");
      if (colon === -1) continue;
      const prop = decl.slice(0, colon).trim().toLowerCase();
      const val = decl.slice(colon + 1).trim();
      if (prop === "color-scheme") colorSchemeValue = val;
      else if (prop.startsWith("--")) vars.set(prop, val);
    }
  }
  return { vars, colorSchemeValue };
}

function stripRootBlocks(css) {
  return stripCssComments(css).replace(/:root\s*\{[^}]*\}/gi, "");
}

function stripReducedMotionBlocks(css) {
  // Remove @media (prefers-reduced-motion: reduce) { ... } blocks with balanced braces.
  const clean = stripCssComments(css);
  const out = [];
  const re = /@media[^{]*prefers-reduced-motion\s*:\s*reduce[^{]*\{/gi;
  let lastIndex = 0;
  let match;
  while ((match = re.exec(clean)) !== null) {
    out.push(clean.slice(lastIndex, match.index));
    let depth = 1;
    let i = match.index + match[0].length;
    while (i < clean.length && depth > 0) {
      if (clean[i] === "{") depth += 1;
      else if (clean[i] === "}") depth -= 1;
      i += 1;
    }
    lastIndex = i;
    re.lastIndex = i;
  }
  out.push(clean.slice(lastIndex));
  return out.join("");
}

function isChromaticColor(str) {
  if (/var\(\s*--accent\s*\)/i.test(str)) return true;
  const hexMatches = str.match(/#(?:[0-9a-f]{3}|[0-9a-f]{6})\b/gi) ?? [];
  for (const raw of hexMatches) {
    const hex = normalizeHex(raw);
    if (!hex) continue;
    const r = Number.parseInt(hex.slice(1, 3), 16);
    const g = Number.parseInt(hex.slice(3, 5), 16);
    const b = Number.parseInt(hex.slice(5, 7), 16);
    if (Math.max(r, g, b) - Math.min(r, g, b) >= 24) return true;
  }
  const rgbRe = /rgba?\(\s*(\d+)\s*[, ]\s*(\d+)\s*[, ]\s*(\d+)/gi;
  let m;
  while ((m = rgbRe.exec(str)) !== null) {
    const r = Number(m[1]);
    const g = Number(m[2]);
    const b = Number(m[3]);
    if (Math.max(r, g, b) - Math.min(r, g, b) >= 24) return true;
  }
  const hslRe = /hsla?\(\s*[\d.]+\s*[, ]\s*([\d.]+)%/gi;
  while ((m = hslRe.exec(str)) !== null) {
    if (Number(m[1]) >= 15) return true;
  }
  return false;
}

function parseLengthPx(token) {
  const m = token.trim().match(/^(-?\d+(?:\.\d+)?)(px|rem|em)$/i);
  if (!m) return null;
  const num = Number(m[1]);
  const unit = m[2].toLowerCase();
  return unit === "px" ? num : num * 16;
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

function hasGlowHaloShadow(value) {
  if (!isChromaticColor(value)) return false;
  const layers = splitTopLevelCommas(value);
  let largeBlurCount = 0;
  for (const layer of layers) {
    // Strip color functions so length extraction doesn't read inside rgba(...)
    const noFunc = layer.replace(/[a-z]+\([^)]*\)/gi, " ").replace(/#[0-9a-f]+/gi, " ");
    const lengths = noFunc
      .split(/\s+/)
      .filter((t) => /^-?\d+(?:\.\d+)?(?:px|rem|em|0)$/i.test(t) || t === "0")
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

function parseBodyFontSizeRem(css, rootVars) {
  const clean = stripCssComments(css);
  const bodyRe = /(?:^|[}\s])body\s*\{([^}]*)\}/gi;
  let match;
  while ((match = bodyRe.exec(clean)) !== null) {
    const fsMatch = match[1].match(/font-size\s*:\s*([^;]+)/i);
    if (!fsMatch) continue;
    let raw = fsMatch[1].trim();
    const varMatch = raw.match(/^var\(\s*(--[A-Za-z0-9_-]+)\s*\)$/);
    if (varMatch && rootVars.has(varMatch[1].toLowerCase())) {
      raw = rootVars.get(varMatch[1].toLowerCase());
    }
    const remMatch = raw.match(/^(\d+(?:\.\d+)?)rem$/i);
    if (remMatch) return Number(remMatch[1]);
    const pxMatch = raw.match(/^(\d+(?:\.\d+)?)px$/i);
    if (pxMatch) return Number(pxMatch[1]) / 16;
  }
  return null;
}

function hasBoundedMeasure(css, rootVars) {
  const clean = stripCssComments(css);
  const minRemRe = /width\s*:\s*min\(\s*(\d+(?:\.\d+)?)rem\s*,/gi;
  let m;
  while ((m = minRemRe.exec(clean)) !== null) {
    if (Number(m[1]) <= 48) return true;
  }
  const maxWidthCh = clean.match(/max-width\s*:\s*(\d+(?:\.\d+)?)ch/i);
  if (maxWidthCh && Number(maxWidthCh[1]) <= 75) return true;
  const maxWidthRem = clean.match(/max-width\s*:\s*(\d+(?:\.\d+)?)rem/i);
  if (maxWidthRem && Number(maxWidthRem[1]) <= 48) return true;
  const seMeasure = rootVars.get("--se-measure");
  if (seMeasure && clean.includes("var(--se-measure)")) {
    const ch = seMeasure.match(/^(\d+(?:\.\d+)?)ch$/i);
    if (ch && Number(ch[1]) <= 75) return true;
  }
  return false;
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

  let resolvedColors;
  if (options?.designPath !== undefined && options?.designPath !== null) {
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
  const entries = await readdir(outAbs);
  if (entries.length === 0) {
    throw new SiteEngineError("Output folder is empty. Run build.mjs first.");
  }
  const outReal = await realpath(outAbs);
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

  // 1. privacyExport checks
  for (const [name, content] of [
    ["index.html", html],
    ["site.css", css],
    ["sitemap.xml", sitemap],
    ["robots.txt", robots],
  ]) {
    if (!content) continue;
    const badUrls = findUnallowlistedUrls(content, allowedUrls);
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
    const htmlNoScripts = stripScriptBlocks(html);

    // Protocol-relative URLs in HTML attributes (quoted or unquoted)
    const protoRelAttr = htmlNoScripts.match(
      /\b(?:href|src|action|content)\s*=\s*(?:["']\s*\/\/[^"']+["']|\/\/[^\s>]+)/gi,
    );
    if (protoRelAttr) {
      add("protocol-relative-url", "privacyExport", "P0", "index.html", `Protocol-relative URL found in index.html: ${protoRelAttr[0]}`, "Remove protocol-relative URLs from HTML.");
    }

    // javascript: or data: URIs in HTML attributes (quoted or unquoted)
    const badSchemeAttr = htmlNoScripts.match(
      /\b(?:href|src|action)\s*=\s*(?:["']\s*(?:javascript|data):[^"']*["']|(?:javascript|data):[^\s>]+)/gi,
    );
    if (badSchemeAttr) {
      add("unsafe-uri-scheme", "privacyExport", "P0", "index.html", `Unsafe URI scheme found in index.html: ${badSchemeAttr[0]}`, "Remove javascript: and data: URIs.");
    }

    // Forbidden HTML elements
    const forbiddenTags = htmlNoScripts.match(/<(?:iframe|object|embed|form|style|svg)\b/gi);
    if (forbiddenTags) {
      add("forbidden-html-tag", "privacyExport", "P0", "index.html", `Forbidden HTML element found: ${[...new Set(forbiddenTags.map((t) => t.toLowerCase()))].join(", ")}`, "Remove embedded frames, forms, inline styles, and inline SVGs.");
    }

    // Inline event handlers (on*=) on HTML tags
    const openTags = htmlNoScripts.match(/<[A-Za-z][^>]*>/g) ?? [];
    for (const tag of openTags) {
      const attrs = parseAttributes(tag);
      for (const attrName of attrs.keys()) {
        if (/^on[a-z]+$/.test(attrName)) {
          add("inline-event-handler", "privacyExport", "P0", "index.html", `Inline event handler attribute "${attrName}" is not allowed.`, "Remove inline JavaScript event handlers.");
          break;
        }
      }
    }

    // <link> allowlist
    const linkTags = htmlNoScripts.match(/<link\b[^>]*>/gi) ?? [];
    for (const tag of linkTags) {
      const attrs = parseAttributes(tag);
      const rel = (attrs.get("rel") ?? "").toLowerCase();
      const href = (attrs.get("href") ?? "").replaceAll("&amp;", "&");
      const okCanonical = rel === "canonical" && href === facts.siteUrl;
      const okStylesheet = rel === "stylesheet" && href === "site.css";
      if (!okCanonical && !okStylesheet) {
        add("disallowed-link-tag", "privacyExport", "P0", "index.html", `Disallowed <link> tag found (rel="${rel}", href="${href}").`, "Keep only canonical and local site.css <link> tags.");
      }
    }

    // Referrer meta tag
    const metaTags = htmlNoScripts.match(/<meta\b[^>]*>/gi) ?? [];
    const hasNoReferrer = metaTags.some((tag) => {
      const attrs = parseAttributes(tag);
      return attrs.get("name")?.toLowerCase() === "referrer" && attrs.get("content")?.toLowerCase() === "no-referrer";
    });
    if (!hasNoReferrer) {
      add("missing-referrer-policy", "privacyExport", "P0", "index.html", 'Missing <meta name="referrer" content="no-referrer">.', 'Add <meta name="referrer" content="no-referrer"> to <head>.');
    }

    // Script & JSON-LD integrity
    const openScriptCount = (html.match(/<script\b/gi) ?? []).length;
    const scriptMatches = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
    if (openScriptCount !== 1 || scriptMatches.length !== 1) {
      add("script-count", "privacyExport", "P0", "index.html", `Expected exactly 1 <script> block (JSON-LD), found ${Math.max(openScriptCount, scriptMatches.length)}.`, "Keep only the single application/ld+json script block.");
    } else {
      const attrs = parseAttributes(`<script${scriptMatches[0][1]}>`);
      const scriptBody = scriptMatches[0][2];
      if ((attrs.get("type") ?? "").toLowerCase() !== "application/ld+json" || attrs.has("src")) {
        add("invalid-script-tag", "privacyExport", "P0", "index.html", "The single <script> block must be an inline application/ld+json block.", "Remove external script sources or non-JSON-LD script types.");
      } else {
        try {
          const ld = JSON.parse(scriptBody);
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

  if (sitemap) {
    const expectedLoc = `<loc>${escapeText(facts.siteUrl)}</loc>`;
    if (
      !sitemap.includes('xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"') ||
      !sitemap.includes(expectedLoc)
    ) {
      add("invalid-sitemap", "privacyExport", "P0", "sitemap.xml", "sitemap.xml is missing required namespace or siteUrl entry.", "Regenerate sitemap.xml with build.mjs.");
    }
  }

  // Image metadata check in --out/images
  const imagesDir = path.join(outReal, "images");
  let imagesDirInfo = null;
  try {
    imagesDirInfo = await lstat(imagesDir);
  } catch (error) {
    if (error.code !== "ENOENT") throw new SiteEngineError("Could not inspect images folder.");
  }
  if (imagesDirInfo?.isDirectory()) {
    const imageFiles = (await readdir(imagesDir)).sort();
    for (const fileName of imageFiles) {
      const rel = `images/${fileName}`;
      const buf = await readRegularFileNoFollow(path.join(imagesDir, fileName), rel, MAX_IMAGE_BYTES);
      if (!buf) continue;
      const check = checkCleanImageBytes(buf);
      if (!check.ok) {
        add("image-metadata", "privacyExport", "P0", rel, `${rel}: ${check.reason}`, "Strip image metadata by rebuilding with build.mjs.");
      }
    }
  }

  // 2. accessibility checks
  const { vars: rootVars, colorSchemeValue } = extractRootVars(css);

  if (html) {
    const htmlNoScripts = stripScriptBlocks(html);
    const htmlTag = htmlNoScripts.match(/<html\b[^>]*>/i);
    const lang = htmlTag ? (parseAttributes(htmlTag[0]).get("lang") ?? "").trim() : "";
    if (!lang) {
      add("missing-lang", "accessibility", "P1", "index.html", 'Missing non-empty lang attribute on <html>.', 'Set <html lang="en"> (or the page language).');
    }

    const titleMatch = htmlNoScripts.match(/<title\b[^>]*>([\s\S]*?)<\/title>/i);
    if (!titleMatch || titleMatch[1].trim() === "") {
      add("missing-title", "accessibility", "P1", "index.html", "Missing non-empty <title> element.", "Add a descriptive <title> in <head>.");
    }

    // Headings hierarchy
    const headingLevels = [...htmlNoScripts.matchAll(/<h([1-6])\b[^>]*>/gi)].map((m) => Number(m[1]));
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
    for (const tag of htmlNoScripts.match(/<[A-Za-z][^>]*>/g) ?? []) {
      const id = parseAttributes(tag).get("id");
      if (id) allIds.add(id);
    }
    const anchorTags = htmlNoScripts.match(/<a\b[^>]*>/gi) ?? [];
    const skipAnchor = anchorTags.find((tag) => {
      const attrs = parseAttributes(tag);
      return (attrs.get("class") ?? "").split(/\s+/).includes("skip") || (attrs.get("href") ?? "").startsWith("#");
    });
    const skipHref = skipAnchor ? parseAttributes(skipAnchor).get("href") ?? "" : "";
    if (!skipAnchor || !skipHref.startsWith("#") || !allIds.has(skipHref.slice(1))) {
      add("missing-skip-link", "accessibility", "P1", "index.html", "Missing skip-to-content link pointing to an existing element id.", 'Add <a class="skip" href="#content"> pointing to <main id="content">.');
    }

    // External <a> rel="noopener noreferrer"
    for (const tag of anchorTags) {
      const attrs = parseAttributes(tag);
      const href = (attrs.get("href") ?? "").trim();
      if (/^https:\/\//i.test(href)) {
        const relTokens = new Set((attrs.get("rel") ?? "").toLowerCase().split(/\s+/).filter(Boolean));
        if (!relTokens.has("noopener") || !relTokens.has("noreferrer")) {
          add("external-link-rel", "accessibility", "P1", "index.html", `External link "${href}" is missing rel="noopener noreferrer".`, 'Add rel="noopener noreferrer" to every external link.');
        }
      }
    }

    // <img> alt & src existence/path safety
    const imgTags = htmlNoScripts.match(/<img\b[^>]*>/gi) ?? [];
    for (const tag of imgTags) {
      const attrs = parseAttributes(tag);
      const src = (attrs.get("src") ?? "").trim();
      const alt = (attrs.get("alt") ?? "").trim();
      if (!alt) {
        add("missing-img-alt", "accessibility", "P1", "index.html", `Image "${src || "(unknown)"}" is missing non-empty alt text.`, "Provide descriptive alt text for every image.");
      }
      if (src && !/^(?:https?:|data:|javascript:|\/\/)/i.test(src)) {
        if (
          src.includes("\\") ||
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

    const focusMatch = stripCssComments(css).match(/:focus-visible\s*\{([^}]*)\}/i);
    if (!focusMatch || /outline\s*:\s*(?:none|0)\b/i.test(focusMatch[1])) {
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
      for (const [token, expected] of [
        ["--bg", resolvedColors.background],
        ["--text", resolvedColors.text],
        ["--accent", resolvedColors.accent],
      ]) {
        const actual = normalizeHex(rootVars.get(token));
        if (actual !== expected) {
          mismatches.push(`${token} is ${actual ?? rootVars.get(token)} (expected ${expected})`);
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

    const nonRootCss = stripRootBlocks(css);
    const rawHexes = nonRootCss.match(/#(?:[0-9a-f]{3}|[0-9a-f]{6})\b/gi);
    if (rawHexes && rawHexes.length > 0) {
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
    const metaTags = stripScriptBlocks(html).match(/<meta\b[^>]*>/gi) ?? [];
    const viewportTag = metaTags.find((tag) => parseAttributes(tag).get("name")?.toLowerCase() === "viewport");
    const viewportContent = viewportTag ? parseAttributes(viewportTag).get("content") ?? "" : "";
    if (!viewportTag || !viewportContent.trim()) {
      add("missing-viewport", "responsiveMotion", "P1", "index.html", 'Missing <meta name="viewport"> tag.', 'Include <meta name="viewport" content="width=device-width, initial-scale=1">.');
    } else if (/user-scalable\s*=\s*(?:no|0)\b|maximum-scale\s*=\s*1(?:\.0+)?\b/i.test(viewportContent)) {
      add("viewport-disables-zoom", "responsiveMotion", "P1", "index.html", "Viewport meta tag disables pinch-to-zoom.", "Remove user-scalable=no and maximum-scale=1 from viewport meta.");
    }
  }

  if (css) {
    const cleanCss = stripCssComments(css);
    const imgRuleMatch = cleanCss.match(/(?:^|[}\s])img\s*\{([^}]*)\}/i);
    if (!imgRuleMatch || !/max-width\s*:\s*100%/i.test(imgRuleMatch[1])) {
      add("missing-responsive-img", "responsiveMotion", "P1", "site.css", "Missing img { max-width: 100%; } rule.", "Add max-width: 100%; height: auto; to img rules.");
    }
    const bodyRuleMatch = cleanCss.match(/(?:^|[}\s])body\s*\{([^}]*)\}/i);
    if (!bodyRuleMatch || !/overflow-wrap\s*:/i.test(bodyRuleMatch[1])) {
      add("missing-overflow-wrap", "responsiveMotion", "P2", "site.css", "Missing overflow-wrap guard on body.", "Add overflow-wrap: anywhere; on body to prevent horizontal overflow.");
    }
    if (!hasBoundedMeasure(css, rootVars)) {
      add("unbounded-measure", "responsiveMotion", "P2", "site.css", "Missing bounded reading measure (<= 75ch or <= 48rem).", "Constrain container width to <= 75ch or <= 48rem.");
    }
    const bodySizeRem = parseBodyFontSizeRem(css, rootVars);
    if (bodySizeRem === null || bodySizeRem < 1.0) {
      add("small-body-font", "responsiveMotion", "P1", "site.css", `Body font-size is below 1rem (${bodySizeRem === null ? "missing" : `${bodySizeRem}rem`}).`, "Set body font-size to at least 1rem (16px).");
    }

    const outsideReducedMotion = stripReducedMotionBlocks(css);
    const hasMotion = /\b(?:transition|animation)(?:-[a-z]+)?\s*:/i.test(outsideReducedMotion);
    const hasReducedMotionGuard = /@media[^{]*prefers-reduced-motion\s*:\s*reduce/i.test(cleanCss);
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
    const cleanCss = stripCssComments(css);
    if (/(?:-webkit-)?background-clip\s*:\s*text\b/i.test(cleanCss)) {
      add("craft-gradient-text", "craftFloor", "P2", "site.css", "Gradient text (background-clip: text) violates craft-floor guidelines.", "Use solid WCAG AA text colors instead of clipped gradients.");
    }

    const shadowRe = /box-shadow\s*:\s*([^;]+)/gi;
    let shadowMatch;
    while ((shadowMatch = shadowRe.exec(cleanCss)) !== null) {
      if (hasGlowHaloShadow(shadowMatch[1])) {
        add("craft-glow-halo", "craftFloor", "P2", "site.css", "Decorative colored glow box-shadow violates craft-floor guidelines.", "Use flat, hairline, or subtle neutral elevation shadows instead of glow halos.");
        break;
      }
    }

    const ruleRe = /([^{}]+)\{([^{}]+)\}/g;
    let ruleMatch;
    while ((ruleMatch = ruleRe.exec(cleanCss)) !== null) {
      const selector = ruleMatch[1].trim();
      const decls = ruleMatch[2];
      if (!/(?:^|[\s>+~,])(?:section|article|li|\.card)(?:$|[\s>+~,:.[])/i.test(selector)) {
        continue;
      }
      const stripeShorthand = /border-(?:left|inline-start)\s*:\s*([^;]+)/gi;
      let stripeMatch;
      let flagged = false;
      while ((stripeMatch = stripeShorthand.exec(decls)) !== null) {
        const val = stripeMatch[1];
        const widthToken = val.match(/(\d+(?:\.\d+)?(?:px|rem|em))/i);
        const px = widthToken ? parseLengthPx(widthToken[1]) : null;
        if (px !== null && px >= 3 && isChromaticColor(val)) {
          add("craft-side-stripe", "craftFloor", "P3", "site.css", `Decorative accent side-stripe border found on "${selector}".`, "Remove decorative accent left-stripe borders on cards or sections.");
          flagged = true;
          break;
        }
      }
      if (!flagged) {
        const widthProp = decls.match(/border-(?:left|inline-start)-width\s*:\s*([^;]+)/i);
        const colorProp = decls.match(/border-(?:left|inline-start)-color\s*:\s*([^;]+)/i);
        const px = widthProp ? parseLengthPx(widthProp[1]) : null;
        if (px !== null && px >= 3 && colorProp && isChromaticColor(colorProp[1])) {
          add("craft-side-stripe", "craftFloor", "P3", "site.css", `Decorative accent side-stripe border found on "${selector}".`, "Remove decorative accent left-stripe borders on cards or sections.");
          flagged = true;
        }
      }
      if (flagged) break;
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
