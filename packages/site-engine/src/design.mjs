import { constants, readFileSync } from "node:fs";
import { lstat, open, realpath } from "node:fs/promises";
import path from "node:path";

import { EMBER, normalizeHex } from "./contrast.mjs";
import { SiteEngineError } from "./errors.mjs";

const MAX_DESIGN_BYTES = 64 * 1024;
const CONTROL_CHARS = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/;
const FORBIDDEN_FRONTMATTER =
  /https?:\/\/|url\s*\(|@import|@font-face|data:|javascript:|<script/i;
const FORBIDDEN_CSS_VALUE = /[;{}]|\/\*|\*\//;
const FORBIDDEN_KEYS = new Set(["__proto__", "constructor", "prototype"]);
const NUMBER_RE = /^-?(?:0|[1-9]\d*)(?:\.\d+)?$/;
const KEY_RE = /^[A-Za-z][A-Za-z0-9_-]*$/;
const UTF8_DECODER = new TextDecoder("utf-8", { fatal: true });

const designSchema = JSON.parse(
  readFileSync(new URL("../schema/design.schema.json", import.meta.url), "utf8"),
);

assertSchemaIsClosed(designSchema, "design");

function assertSchemaIsClosed(node, at) {
  if (!node || typeof node !== "object") return;
  if (node.type === "object" || node.properties) {
    if (node.additionalProperties !== false) {
      throw new SiteEngineError(`Design schema must reject unknown fields (${at}).`);
    }
    for (const [key, child] of Object.entries(node.properties ?? {})) {
      assertSchemaIsClosed(child, `${at}.${key}`);
    }
  }
}

export const DESIGN_DEFAULTS = Object.freeze({
  typography: Object.freeze({
    stack: "atkinson-serif",
    baseSizeRem: 1.125,
    lineHeight: 1.6,
    measureCh: 65,
    displayMaxRem: 3.25,
    headingTrackingEm: 0,
  }),
  spacing: Object.freeze({
    sectionGapRem: 2.0,
  }),
  layout: Object.freeze({
    variant: "editorial-column",
    headerAlign: "left",
  }),
  elevation: Object.freeze({
    style: "flat",
  }),
  motion: Object.freeze({
    transitions: "none",
  }),
});

export const FONT_STACKS = Object.freeze({
  "atkinson-serif": Object.freeze({
    body: '"Atkinson Hyperlegible Next", Georgia, "Iowan Old Style", Palatino, "Palatino Linotype", serif',
    heading:
      '"Atkinson Hyperlegible Next", Georgia, "Iowan Old Style", Palatino, "Palatino Linotype", serif',
  }),
  "system-sans": Object.freeze({
    body: '"Atkinson Hyperlegible Next", -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif',
    heading:
      '"Atkinson Hyperlegible Next", -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif',
  }),
  "system-serif": Object.freeze({
    body: 'Georgia, "Iowan Old Style", "Palatino Linotype", Palatino, serif',
    heading: 'Georgia, "Iowan Old Style", "Palatino Linotype", Palatino, serif',
  }),
  "editorial-mixed": Object.freeze({
    body: '"Atkinson Hyperlegible Next", -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif',
    heading: 'Georgia, "Iowan Old Style", "Palatino Linotype", Palatino, serif',
  }),
});

function stripInlineComment(value) {
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < value.length; i += 1) {
    const ch = value[i];
    if (ch === "'" && !inDouble) {
      if (inSingle && value[i + 1] === "'") {
        i += 1;
        continue;
      }
      inSingle = !inSingle;
      continue;
    }
    if (ch === '"' && !inSingle) {
      if (inDouble) {
        let backslashes = 0;
        for (let b = i - 1; b >= 0 && value[b] === "\\"; b -= 1) backslashes += 1;
        if (backslashes % 2 === 1) continue;
      }
      inDouble = !inDouble;
      continue;
    }
    if (ch === "#" && !inSingle && !inDouble) {
      if (i === 0 || value[i - 1] === " " || value[i - 1] === "\t") {
        return value.slice(0, i).trimEnd();
      }
    }
  }
  return value.trimEnd();
}

function parseDoubleQuoted(raw, lineNumber) {
  let out = "";
  for (let i = 1; i < raw.length - 1; i += 1) {
    const ch = raw[i];
    if (ch === "\\") {
      const next = raw[i + 1];
      if (next === undefined) {
        throw new SiteEngineError(`Design frontmatter line ${lineNumber} has an unterminated escape.`);
      }
      if (next === '"' || next === "\\") {
        out += next;
        i += 1;
        continue;
      }
      throw new SiteEngineError(
        `Design frontmatter line ${lineNumber} contains an unsupported escape sequence.`,
      );
    }
    if (ch === '"') {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} has unexpected text after closing quote.`);
    }
    out += ch;
  }
  return out;
}

function parseSingleQuoted(raw, lineNumber) {
  let out = "";
  for (let i = 1; i < raw.length - 1; i += 1) {
    const ch = raw[i];
    if (ch === "'") {
      if (raw[i + 1] === "'") {
        out += "'";
        i += 1;
        continue;
      }
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} has unexpected text after closing quote.`);
    }
    out += ch;
  }
  return out;
}

function parseScalar(rawInput, fieldPath, lineNumber) {
  const cleaned = stripInlineComment(rawInput).trim();
  if (cleaned === "") {
    throw new SiteEngineError(`Design field ${fieldPath} is missing a value (line ${lineNumber}).`);
  }

  if (FORBIDDEN_FRONTMATTER.test(cleaned)) {
    throw new SiteEngineError(
      `Design field ${fieldPath} contains a forbidden URL, stylesheet directive, or script token.`,
    );
  }

  if (cleaned.startsWith('"')) {
    let trailingBackslashes = 0;
    for (let b = cleaned.length - 2; b >= 1 && cleaned[b] === "\\"; b -= 1) {
      trailingBackslashes += 1;
    }
    if (cleaned.length < 2 || !cleaned.endsWith('"') || trailingBackslashes % 2 === 1) {
      throw new SiteEngineError(`Design field ${fieldPath} has an unclosed quote (line ${lineNumber}).`);
    }
    const str = parseDoubleQuoted(cleaned, lineNumber);
    if (FORBIDDEN_FRONTMATTER.test(str) || FORBIDDEN_CSS_VALUE.test(str)) {
      throw new SiteEngineError(`Design field ${fieldPath} contains disallowed CSS or URL syntax.`);
    }
    return str;
  }

  if (cleaned.startsWith("'")) {
    if (cleaned.length < 2 || !cleaned.endsWith("'")) {
      throw new SiteEngineError(`Design field ${fieldPath} has an unclosed quote (line ${lineNumber}).`);
    }
    const str = parseSingleQuoted(cleaned, lineNumber);
    if (FORBIDDEN_FRONTMATTER.test(str) || FORBIDDEN_CSS_VALUE.test(str)) {
      throw new SiteEngineError(`Design field ${fieldPath} contains disallowed CSS or URL syntax.`);
    }
    return str;
  }

  // Reject YAML anchors, aliases, tags, block scalars, flow collections, and raw CSS punctuation.
  if (
    /^[&*!|>[\]{}%@`?:,]/.test(cleaned) ||
    /(?:^|\s)[&*!][A-Za-z0-9_-]+/.test(cleaned) ||
    FORBIDDEN_CSS_VALUE.test(cleaned)
  ) {
    throw new SiteEngineError(
      `Design field ${fieldPath} uses unsupported YAML or CSS syntax (line ${lineNumber}).`,
    );
  }

  if (cleaned === "true") return true;
  if (cleaned === "false") return false;
  if (cleaned === "null" || cleaned === "~") return null;
  if (NUMBER_RE.test(cleaned)) {
    const num = Number(cleaned);
    if (!Number.isFinite(num)) {
      throw new SiteEngineError(`Design field ${fieldPath} must be a finite number.`);
    }
    return num;
  }
  return cleaned;
}

export function parseDesignFrontmatter(rawText) {
  if (typeof rawText !== "string") {
    throw new SiteEngineError("Design file could not be read as text.");
  }
  const withoutBom = rawText.replace(/^\uFEFF/, "");
  if (CONTROL_CHARS.test(withoutBom)) {
    throw new SiteEngineError("Design file contains a disallowed control character.");
  }
  const normalized = withoutBom.replaceAll("\r\n", "\n");
  if (normalized.includes("\r")) {
    throw new SiteEngineError("Design file contains an invalid line ending.");
  }
  const lines = normalized.split("\n");
  if (lines[0] !== "---") {
    throw new SiteEngineError('Design file must begin with YAML frontmatter ("---" on line 1).');
  }

  let endIndex = -1;
  for (let i = 1; i < lines.length; i += 1) {
    const line = lines[i];
    if (line === "---") {
      endIndex = i;
      break;
    }
    if (line === "...") {
      throw new SiteEngineError("Design frontmatter must not contain multi-document YAML markers.");
    }
  }
  if (endIndex === -1) {
    throw new SiteEngineError('Design file frontmatter is missing its closing "---" line.');
  }

  const root = {};
  const stack = [{ indent: -1, childIndent: null, obj: root, prefix: "" }];

  for (let i = 1; i < endIndex; i += 1) {
    const lineNumber = i + 1;
    const rawLine = lines[i];
    if (/^\s*$/.test(rawLine)) continue;
    if (/^\s*#/.test(rawLine)) continue;
    if (/^\t/.test(rawLine) || /^ +\t/.test(rawLine)) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} must use spaces for indentation, not tabs.`);
    }

    const indent = rawLine.match(/^ */)[0].length;
    const trimmed = rawLine.slice(indent);

    if (trimmed.startsWith("- ") || trimmed === "-") {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} cannot use YAML lists.`);
    }
    if (trimmed.startsWith("<<:")) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} cannot use YAML merge keys.`);
    }
    if (FORBIDDEN_FRONTMATTER.test(trimmed)) {
      throw new SiteEngineError(
        `Design frontmatter line ${lineNumber} contains a forbidden URL, stylesheet directive, or script token.`,
      );
    }

    const colonIndex = trimmed.indexOf(":");
    if (colonIndex <= 0) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} must be a "key: value" entry.`);
    }

    const key = trimmed.slice(0, colonIndex).trim();
    if (!KEY_RE.test(key) || FORBIDDEN_KEYS.has(key)) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} has an invalid field name: ${key}`);
    }

    while (stack.length > 1 && indent <= stack[stack.length - 1].indent) {
      stack.pop();
    }
    const parent = stack[stack.length - 1];
    if (indent <= parent.indent) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} has invalid indentation.`);
    }
    if (parent.childIndent === null) {
      parent.childIndent = indent;
    } else if (indent !== parent.childIndent) {
      throw new SiteEngineError(`Design frontmatter line ${lineNumber} has misaligned indentation.`);
    }
    if (Object.hasOwn(parent.obj, key)) {
      const dupPath = parent.prefix ? `${parent.prefix}.${key}` : key;
      throw new SiteEngineError(`Duplicate design field: ${dupPath}`);
    }

    const fieldPath = parent.prefix ? `${parent.prefix}.${key}` : key;
    const rest = trimmed.slice(colonIndex + 1);
    const strippedRest = stripInlineComment(rest).trim();

    if (strippedRest === "") {
      const child = {};
      parent.obj[key] = child;
      stack.push({ indent, childIndent: null, obj: child, prefix: fieldPath });
    } else {
      parent.obj[key] = parseScalar(rest, fieldPath, lineNumber);
    }
  }

  // Markdown body below endIndex is intentionally discarded so prose can never reach output files.
  return root;
}

export async function readDesignFile(designPath) {
  const designAbs = path.resolve(designPath);
  let info;
  try {
    info = await lstat(designAbs);
  } catch {
    throw new SiteEngineError("Design file was not found.");
  }
  if (info.isSymbolicLink()) {
    throw new SiteEngineError("Design file cannot be a symbolic link.");
  }
  if (!info.isFile()) {
    throw new SiteEngineError("Design file is not a regular file.");
  }

  let handle;
  try {
    handle = await open(
      designAbs,
      constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK,
    );
  } catch (error) {
    if (error.code === "ELOOP") {
      throw new SiteEngineError("Design file cannot be a symbolic link.");
    }
    throw new SiteEngineError("Design file could not be opened.");
  }

  let buf;
  try {
    const fdInfo = await handle.stat();
    if (!fdInfo.isFile()) {
      throw new SiteEngineError("Design file is not a regular file.");
    }
    if (fdInfo.size > MAX_DESIGN_BYTES) {
      throw new SiteEngineError("Design file is too large (maximum 64 KB).");
    }
    buf = Buffer.alloc(fdInfo.size);
    let offset = 0;
    while (offset < fdInfo.size) {
      const { bytesRead } = await handle.read(buf, offset, fdInfo.size - offset, offset);
      if (bytesRead === 0) break;
      offset += bytesRead;
    }
    if (offset !== fdInfo.size) {
      throw new SiteEngineError("Design file could not be read completely.");
    }
  } finally {
    await handle.close();
  }

  let text;
  try {
    text = UTF8_DECODER.decode(buf);
  } catch {
    throw new SiteEngineError("Design file must be valid UTF-8 text.");
  }

  const realDesignPath = await realpath(designAbs);
  return {
    designPath: realDesignPath,
    design: parseDesignFrontmatter(text),
  };
}

function joinPath(prefix, key) {
  return prefix ? `${prefix}.${key}` : key;
}

function validateNode(value, node, fieldPath, errors) {
  if (Object.hasOwn(node, "const") && !Object.is(value, node.const)) {
    errors.push(`Design field ${fieldPath || "value"} must be ${JSON.stringify(node.const)}`);
    return;
  }

  if (node.type === "integer") {
    if (!Number.isInteger(value)) {
      errors.push(`Design field ${fieldPath} must be a whole number`);
      return;
    }
  } else if (node.type === "number") {
    if (typeof value !== "number" || !Number.isFinite(value)) {
      errors.push(`Design field ${fieldPath} must be a number`);
      return;
    }
  } else if (node.type === "string") {
    if (typeof value !== "string") {
      errors.push(`Design field ${fieldPath} must be text`);
      return;
    }
  } else if (node.type === "object") {
    if (value === null || typeof value !== "object" || Array.isArray(value)) {
      errors.push(`Design field ${fieldPath || "design"} must be a mapping`);
      return;
    }
  }

  if (node.type === "object") {
    const props = node.properties ?? {};
    const keys = Object.keys(value);
    if (node.additionalProperties === false) {
      for (const key of keys) {
        if (!Object.hasOwn(props, key)) {
          errors.push(`Unknown design field: ${joinPath(fieldPath, key)}`);
        }
      }
    }
    for (const key of node.required ?? []) {
      if (!Object.hasOwn(value, key)) {
        errors.push(`Missing required design field: ${joinPath(fieldPath, key)}`);
      }
    }
    for (const key of keys) {
      if (Object.hasOwn(props, key)) {
        validateNode(value[key], props[key], joinPath(fieldPath, key), errors);
      }
    }
    return;
  }

  if (node.type === "number" || node.type === "integer") {
    if (node.minimum !== undefined && value < node.minimum) {
      errors.push(`Design field ${fieldPath} must be at least ${node.minimum}`);
    }
    if (node.maximum !== undefined && value > node.maximum) {
      errors.push(`Design field ${fieldPath} must be at most ${node.maximum}`);
    }
    return;
  }

  if (node.type === "string") {
    if (node.enum && !node.enum.includes(value)) {
      errors.push(`Design field ${fieldPath} must be one of: ${node.enum.join(", ")}`);
    }
    if (node["x-kind"] === "hex-color") {
      if (!normalizeHex(value)) {
        errors.push(`Design field ${fieldPath} must be a hex color such as #f37a4a`);
      }
    }
  }
}

export function validateDesign(value) {
  const errors = [];
  validateNode(value, designSchema, "", errors);
  if (errors.length > 0) {
    throw new SiteEngineError(errors.join("\n"));
  }
  return value;
}

export function resolveDesign(design = null, factsBrand = {}) {
  const dc = design?.colors ?? {};
  const fb = factsBrand ?? {};

  // Exact 6-step precedence order: Ember -> design.md -> facts.brand for primary colors.
  const background = normalizeHex(fb.background) ?? normalizeHex(dc.background) ?? EMBER.background;
  const text = normalizeHex(fb.text) ?? normalizeHex(dc.text) ?? EMBER.text;
  const accent = normalizeHex(fb.accent) ?? normalizeHex(dc.accent) ?? EMBER.accent;
  const surface = normalizeHex(dc.surface) ?? background;
  const muted = normalizeHex(dc.muted) ?? text;
  const border = normalizeHex(dc.border) ?? muted;

  const variant = design?.layout?.variant ?? DESIGN_DEFAULTS.layout.variant;
  const headerAlign = design?.layout?.headerAlign ?? DESIGN_DEFAULTS.layout.headerAlign;
  const defaultCardRadius = variant === "cards" ? 12 : 0;

  return {
    colors: { background, surface, text, muted, accent, border },
    explicitColors: {
      surface: Boolean(normalizeHex(dc.surface)),
      muted: Boolean(normalizeHex(dc.muted)),
      border: Boolean(normalizeHex(dc.border)),
    },
    typography: {
      stack: design?.typography?.stack ?? DESIGN_DEFAULTS.typography.stack,
      baseSizeRem: design?.typography?.baseSizeRem ?? DESIGN_DEFAULTS.typography.baseSizeRem,
      lineHeight: design?.typography?.lineHeight ?? DESIGN_DEFAULTS.typography.lineHeight,
      measureCh: design?.typography?.measureCh ?? DESIGN_DEFAULTS.typography.measureCh,
      displayMaxRem: design?.typography?.displayMaxRem ?? DESIGN_DEFAULTS.typography.displayMaxRem,
      headingTrackingEm:
        design?.typography?.headingTrackingEm ?? DESIGN_DEFAULTS.typography.headingTrackingEm,
    },
    spacing: {
      sectionGapRem: design?.spacing?.sectionGapRem ?? DESIGN_DEFAULTS.spacing.sectionGapRem,
    },
    shapes: {
      cardRadiusPx: design?.shapes?.cardRadiusPx ?? defaultCardRadius,
    },
    layout: {
      variant,
      headerAlign,
    },
    elevation: {
      style: design?.elevation?.style ?? DESIGN_DEFAULTS.elevation.style,
    },
    motion: {
      transitions: design?.motion?.transitions ?? DESIGN_DEFAULTS.motion.transitions,
    },
  };
}

export { designSchema };
