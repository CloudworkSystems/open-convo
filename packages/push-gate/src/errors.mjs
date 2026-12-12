// The ways a step can fail, each with a plain reason. No error carries a
// token or a key: callers pass text through scrub() before it is shown.
//
// Attribution for permissive secret-detection patterns adapted here:
// - Provider key shapes adapted from gitleaks (MIT License, Copyright (c) 2019 Zachary Rice).
// - Encoded-secret decoding (base64, base64url, hex, percent) adapted from
//   pipelock Apache-2.0 core (commit d24f8fcd9c58a16166058e66a54b4bb502a6a5fd,
//   Copyright 2026 Joshua Waldrep; enterprise/ excluded).

/** A check from the plan failed. The request is refused and never retried. */
export class CheckFailed extends Error {}

/** GitHub can't be reached. The request waits and is tried again next run. */
export class NoConnection extends Error {}

/** GitHub answered 429 or "secondary rate limit". Every write stops for `waitMs`. */
export class RateLimited extends Error {
  constructor(message, waitMs) {
    super(message);
    this.waitMs = waitMs;
  }
}

/** The hourly cap on writes is used up. The request waits until `until`. */
export class CapReached extends Error {
  constructor(until) {
    super('the hourly cap on writes is used up');
    this.until = until;
  }
}

/** GitHub answered 401. Every write stops until the owner restarts the gate. */
export class SignInFailed extends Error {}

/** GitHub refused this one request (403, 404, 422). `reason` is GitHub's, in plain words. */
export class GitHubRefused extends Error {
  /** `why`, when given, is the whole clause for the refusal sentence: what is wrong and what to change. */
  constructor(reason, status, why) {
    super(reason);
    this.status = status;
    this.why = why;
  }
}

/** Git failed on the gate's own Mac (a full disk, a folder it can't write). Nothing was refused by GitHub: requests wait. */
export class LocalFailure extends Error {}

/** 1Password or the app's key can't be opened. Every request waits. */
export class KeyUnavailable extends Error {}

/** The installation reaches something other than this one repo. */
export class WrongReach extends Error {}

const HIDDEN = '[hidden]';
const MAX_DECODE_TOKEN_CHARS = 65_536; // covers full PR/comment text (LIMITS.textChars = 60,000)
const MAX_DECODE_PASSES = 2;
const ENCODED_CHUNK_CHARS = 128 * 1024;
const ENCODED_SPLIT_SCAN = 10_000;

// High-specificity secret shapes paired with plain one-sentence-safe labels.
// Patterns whose body permits `-` or `.` end with a negative lookahead instead of `\b`
// so tokens ending in `-` are never missed.
const LOOKALIKES = [
  [/-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----/g, 'a private key'],
  [/-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----(?:(?:(?:\\r)?\\n|\r?\n)(?:(?:\\\/|[A-Za-z0-9+/=]){4,}(?:(?:\.{2,3}|…|\\u2026)(?=$|\r?\n|(?:\\r)?\\n|["'\s])|(?=$|\r?\n|(?:\\r)?\\n|["']))|[A-Za-z-]+:[ \t]*[^\r\n"\\]*))+/g, 'a private key'],
  [/-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----/g, 'a private key'],
  [/\bgh[pousr]_[A-Za-z0-9]{20,}(?![A-Za-z0-9])/g, 'a GitHub token'],
  [/\bgithub_pat_[A-Za-z0-9_]{20,}(?![A-Za-z0-9_])/g, 'a GitHub token'],
  [/\bops_(?=[A-Za-z0-9+/=_-]*[A-Z0-9+/=])[A-Za-z0-9+/=_-]{20,}(?![A-Za-z0-9+/=_-])/g, 'a 1Password sign-in'],
  [/\bA3-[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}\b/g, 'a 1Password secret key'],
  [/(?<![A-Za-z0-9_-])sk-(?:(?:ant-|proj-|svcacct-|live_|test_)[A-Za-z0-9_-]{16,}|[A-Za-z0-9]{20,})(?![A-Za-z0-9_-])/g, 'an API secret key'],
  [/(?<![A-Za-z0-9_-])(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{16,}(?![A-Za-z0-9])/g, 'a Stripe key'],
  [/\bwhsec_[A-Za-z0-9]{24,}\b/g, 'a Stripe webhook secret'],
  [/\b(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b/g, 'an AWS access key'],
  [/\bglpat-[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])/g, 'a GitLab token'],
  [/\bxox[abprs]-[A-Za-z0-9-]{10,}(?![A-Za-z0-9-])/g, 'a Slack token'],
  [/\bhooks\.slack\.com\\?\/services\\?\/T[A-Z0-9]+\\?\/B[A-Z0-9]+\\?\/[A-Za-z0-9]+/g, 'a Slack webhook'],
  [/\bAIza[0-9A-Za-z_-]{35}(?![A-Za-z0-9_-])/g, 'a Google API key'],
  [/\bya29\.[A-Za-z0-9._-]{20,}(?![A-Za-z0-9._-])/g, 'a Google OAuth token'],
  [/\bxai-[A-Za-z0-9]{20,}\b/g, 'an xAI API key'],
  [/\bgsk_[A-Za-z0-9]{20,}\b/g, 'a Groq API key'],
  [/\bpplx-[A-Za-z0-9]{20,}\b/g, 'a Perplexity API key'],
  [/\bhf_[A-Za-z0-9]{20,}\b/g, 'a HuggingFace token'],
  [/\br8_[A-Za-z0-9]{20,}\b/g, 'a Replicate token'],
  [/\bre_(?:[A-Za-z0-9]{8,}_[A-Za-z0-9]{16,}|(?=[A-Za-z0-9]*\d)[A-Za-z0-9]{20,})\b/g, 'a Resend API key'],
  [/\bnpm_[A-Za-z0-9]{36}\b/g, 'an npm access token'],
  [/\bpypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{30,}(?![A-Za-z0-9_-])/g, 'a PyPI token'],
  [/\bdckr_pat_[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])/g, 'a Docker token'],
  [/\bsbp_[a-f0-9]{40}\b/g, 'a Supabase token'],
  [/\blin_api_[A-Za-z0-9]{30,}\b/g, 'a Linear API key'],
  [/\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])/g, 'a SendGrid API key'],
  [/\b\d{8,10}:AA[A-Za-z0-9_-]{30,}(?![A-Za-z0-9_-])/g, 'a Telegram bot token'],
  [/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(?![A-Za-z0-9_-])/g, 'a JSON Web Token'],
];

// Inline credentials inside a URL authority (scheme://[user]:secret@host, including JSON-escaped
// `scheme:\/\/`). Permits RFC 3986 sub-delims (`,`, `;`, `(`, `)`, `'`) inside passwords while
// filtering `:port` boundary false positives next to emails or @mentions. Also matches `[hidden]`
// as username so prior redaction of a known username secret never prevents redacting its password.
const URL_CREDENTIALS =
  /\b([a-z][a-z0-9+.-]*:(?:\\\/\\\/|\/\/))((?:[^\s:@/?#"<>[\]{}\\]|\[hidden\])*):([^\s@/?#"<>[\]{}\\]+)@/gi;

// HTTP Authorization headers in plain, JSON-quoted, JS-quoted, YAML list, array, or rawHeaders tuple forms.
// Basic values are verified as base64 decoding to `user:pass` so prose like "Authorization: Basic auth" passes.
const AUTH_HEADER_CREDENTIALS =
  /(\b(?:Proxy-)?Authorization(?:['"]?\s*[:=]\s*(?:-\s+)?['"]?|['"]\s*,\s*['"])(Basic|Bearer|Token)\s+)((?:\\\/|[A-Za-z0-9._~+/=-]){4,})/gi;

const AUTH_HEADER_ARRAY_OPEN =
  /\b(?:Proxy-)?Authorization['"]?\s*[:=]\s*\[/gi;

const AUTH_HEADER_YAML_KEY =
  /\b(?:Proxy-)?Authorization['"]?\s*:[ \t]*(?:#[^\r\n]*)?(?=\r?\n)/gi;

const AUTH_SCHEME_VALUE =
  /(\b(Basic|Bearer|Token)\s+)((?:\\\/|[A-Za-z0-9._~+/=-]){4,})/gi;

function findYamlListEnd(text, afterKeyIdx) {
  let pos = afterKeyIdx;
  let lastItemEnd = -1;
  while (pos < text.length) {
    if (text[pos] === '\r' && text[pos + 1] === '\n') pos += 2;
    else if (text[pos] === '\n') pos += 1;
    else break;
    let lineEnd = text.indexOf('\n', pos);
    if (lineEnd === -1) lineEnd = text.length;
    const rawLine = lineEnd > pos && text[lineEnd - 1] === '\r' ? text.slice(pos, lineEnd - 1) : text.slice(pos, lineEnd);
    if (/^[ \t]*(?:#.*)?$/.test(rawLine)) {
      pos = lineEnd;
      continue;
    }
    if (/^[ \t]*-[ \t]+/.test(rawLine)) {
      lastItemEnd = lineEnd;
      pos = lineEnd;
      continue;
    }
    break;
  }
  return lastItemEnd;
}

function scrubAuthHeaderYamlLists(text) {
  AUTH_HEADER_YAML_KEY.lastIndex = 0;
  let out = '';
  let cursor = 0;
  let match;
  while ((match = AUTH_HEADER_YAML_KEY.exec(text)) !== null) {
    const afterKeyIdx = match.index + match[0].length;
    if (afterKeyIdx < cursor) continue;
    const listEnd = findYamlListEnd(text, afterKeyIdx);
    if (listEnd === -1) continue;
    const block = text.slice(afterKeyIdx, listEnd);
    const scrubbedBlock = block.replace(AUTH_SCHEME_VALUE, (itemFull, prefix, scheme, token) => {
      if (!isRealAuthHeaderMatch(scheme, token)) return itemFull;
      const { trail } = splitTrailingSentencePunct(token);
      return `${prefix}${HIDDEN}${trail}`;
    });
    out += text.slice(cursor, afterKeyIdx) + scrubbedBlock;
    cursor = listEnd;
    AUTH_HEADER_YAML_KEY.lastIndex = listEnd;
  }
  return cursor === 0 ? text : out + text.slice(cursor);
}

function findArrayEnd(text, openIdx) {
  let depth = 1;
  let quote = '';
  for (let i = openIdx + 1; i < text.length; i++) {
    const ch = text[i];
    if (quote) {
      if (ch === '\\') {
        i++;
      } else if (ch === quote) {
        quote = '';
      }
      continue;
    }
    const prev = i > 0 ? text[i - 1] : '';
    if (ch === '"' || (ch === "'" && /[\s[:,]/.test(prev))) {
      quote = ch;
    } else if (ch === '[') {
      depth++;
    } else if (ch === ']') {
      depth--;
      if (depth === 0) return i;
    }
  }
  return text.length;
}

function scrubAuthHeaderArrays(text) {
  AUTH_HEADER_ARRAY_OPEN.lastIndex = 0;
  let out = '';
  let cursor = 0;
  let match;
  while ((match = AUTH_HEADER_ARRAY_OPEN.exec(text)) !== null) {
    const openIdx = match.index + match[0].length - 1;
    if (openIdx < cursor) continue;
    const closeIdx = findArrayEnd(text, openIdx);
    const inner = text.slice(openIdx + 1, closeIdx);
    const scrubbedInner = inner.replace(AUTH_SCHEME_VALUE, (itemFull, prefix, scheme, token) => {
      if (!isRealAuthHeaderMatch(scheme, token)) return itemFull;
      const { trail } = splitTrailingSentencePunct(token);
      return `${prefix}${HIDDEN}${trail}`;
    });
    out += text.slice(cursor, openIdx + 1) + scrubbedInner;
    cursor = closeIdx;
    AUTH_HEADER_ARRAY_OPEN.lastIndex = closeIdx;
  }
  return cursor === 0 ? text : out + text.slice(cursor);
}

function isPortBoundaryFalsePositive(text, offset, fullLength, user, pass) {
  const isLoopbackOrIp =
    user.toLowerCase() === 'localhost' ||
    /^\d{1,3}(?:\.\d{1,3}){3}$/.test(user);
  const isHostLabel =
    /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*$/i.test(user);
  if (!isLoopbackOrIp && !isHostLabel) return false;

  const portMatch = pass.match(/^(\d{1,5})(.*)$/);
  if (!portMatch) return false;
  const port = Number(portMatch[1]);
  if (port < 1 || port > 65535) return false;
  const rest = portMatch[2];
  if (!rest) return false; // `scheme://user:12345@host` has no closing boundary before `@`

  const before = offset > 0 ? text[offset - 1] : '';
  const afterTail = text.slice(offset + fullLength).match(/^\S*/)?.[0] ?? '';

  // Matched enclosing delimiter closed right after `:port` (works for http, https, postgres, redis, etc.
  // and single-label local service names like `db` or `redis`).
  if (before === '(') {
    if (rest === ')' && !afterTail.includes(')') && !afterTail.includes('/')) return true;
    if (/^\)[,;][A-Za-z0-9._+-]+$/.test(rest)) return true;
  }
  if (before === "'") {
    if (rest === "'" && !afterTail.includes("'") && !afterTail.includes('/')) return true;
    if (/^'[,;]'[A-Za-z0-9._+-]+$/.test(rest)) return true;
  }
  if (before === '`') {
    if (rest === '`' && !afterTail.includes('`') && !afterTail.includes('/')) return true;
    if (/^`[,;]`?[A-Za-z0-9._+-]+$/.test(rest)) return true;
  }

  // Unquoted CSV after loopback or IPv4 only (for example a local host:port followed by a comma and email).
  if (isLoopbackOrIp && /^,[A-Za-z0-9._+-]+$/.test(rest)) return true;

  return false;
}

function splitTrailingSentencePunct(token) {
  const clean = token.replace(/[.,;:!?]+$/, '');
  return { clean, trail: token.slice(clean.length) };
}

function isRealAuthHeaderMatch(scheme, token) {
  const { clean } = splitTrailingSentencePunct(token);
  const normalized = clean.replace(/\\\//g, '/');
  if (scheme.toLowerCase() === 'basic') {
    if (!/^[A-Za-z0-9+/=-]{4,}$/.test(normalized)) return false;
    try {
      const padded = normalized.length % 4 === 0 ? normalized : normalized + '='.repeat(4 - (normalized.length % 4));
      const decoded = Buffer.from(padded, 'base64').toString('utf8');
      return decoded.includes(':') && isMostlyPrintableUtf8(decoded);
    } catch {
      return false;
    }
  }
  return normalized.length >= 12;
}

function matchRawLookalike(text) {
  for (const [pattern, name] of LOOKALIKES) {
    pattern.lastIndex = 0;
    if (pattern.test(text)) {
      pattern.lastIndex = 0;
      return name;
    }
  }
  URL_CREDENTIALS.lastIndex = 0;
  for (const m of text.matchAll(URL_CREDENTIALS)) {
    if (!isPortBoundaryFalsePositive(text, m.index, m[0].length, m[2], m[3])) return 'a credentialed web address';
  }
  AUTH_HEADER_CREDENTIALS.lastIndex = 0;
  for (const m of text.matchAll(AUTH_HEADER_CREDENTIALS)) {
    if (isRealAuthHeaderMatch(m[2], m[3])) return 'an authorization header token';
  }
  AUTH_HEADER_ARRAY_OPEN.lastIndex = 0;
  let arrMatch;
  while ((arrMatch = AUTH_HEADER_ARRAY_OPEN.exec(text)) !== null) {
    const openIdx = arrMatch.index + arrMatch[0].length - 1;
    const closeIdx = findArrayEnd(text, openIdx);
    const inner = text.slice(openIdx + 1, closeIdx);
    AUTH_SCHEME_VALUE.lastIndex = 0;
    for (const item of inner.matchAll(AUTH_SCHEME_VALUE)) {
      if (isRealAuthHeaderMatch(item[2], item[3])) return 'an authorization header token';
    }
    AUTH_HEADER_ARRAY_OPEN.lastIndex = closeIdx;
  }
  AUTH_HEADER_YAML_KEY.lastIndex = 0;
  let yamlMatch;
  while ((yamlMatch = AUTH_HEADER_YAML_KEY.exec(text)) !== null) {
    const afterKeyIdx = yamlMatch.index + yamlMatch[0].length;
    const listEnd = findYamlListEnd(text, afterKeyIdx);
    if (listEnd === -1) continue;
    const block = text.slice(afterKeyIdx, listEnd);
    AUTH_SCHEME_VALUE.lastIndex = 0;
    for (const item of block.matchAll(AUTH_SCHEME_VALUE)) {
      if (isRealAuthHeaderMatch(item[2], item[3])) return 'an authorization header token';
    }
    AUTH_HEADER_YAML_KEY.lastIndex = listEnd;
  }
  return null;
}

function isMostlyPrintableUtf8(str) {
  if (!str) return false;
  let bad = 0;
  for (let i = 0; i < str.length; i++) {
    const c = str.charCodeAt(i);
    if (c === 0xfffd || (c < 0x20 && c !== 0x09 && c !== 0x0a && c !== 0x0d)) bad++;
  }
  return bad / str.length <= 0.1;
}

function decodeBase64Safe(token) {
  try {
    const std = token.includes('-') || token.includes('_')
      ? token.replace(/-/g, '+').replace(/_/g, '/')
      : token;
    const padded = std.length % 4 === 0 ? std : std + '='.repeat(4 - (std.length % 4));
    const buf = Buffer.from(padded, 'base64');
    if (buf.length < 12) return null;
    const decoded = buf.toString('utf8');
    return isMostlyPrintableUtf8(decoded) ? decoded : null;
  } catch {
    return null;
  }
}

function decodeHexSafe(token) {
  if (token.length % 2 !== 0) return null;
  try {
    const buf = Buffer.from(token, 'hex');
    if (buf.length < 16) return null;
    const decoded = buf.toString('utf8');
    return isMostlyPrintableUtf8(decoded) ? decoded : null;
  } catch {
    return null;
  }
}

function decodePercentSafe(token) {
  try {
    const decoded = decodeURIComponent(token);
    return decoded === token ? null : decoded;
  } catch {
    return null;
  }
}

function containsKnownSecret(text, known) {
  for (const s of known) {
    if (text.includes(s)) return true;
  }
  return false;
}

function decodedContainsSecret(text, known, depth = 0) {
  if (!text || text.length > MAX_DECODE_TOKEN_CHARS) return false;
  if (matchRawLookalike(text) !== null || containsKnownSecret(text, known)) return true;
  if (depth >= MAX_DECODE_PASSES - 1) return false;
  const trimmed = text.trim();
  if (!trimmed) return false;
  if (/%[0-9A-Fa-f]{2}/.test(trimmed)) {
    const next = decodePercentSafe(trimmed);
    if (next && decodedContainsSecret(next, known, depth + 1)) return true;
  }
  if (/^[A-Za-z0-9+/_-]{24,}={0,2}$/.test(trimmed)) {
    const next = decodeBase64Safe(trimmed);
    if (next && decodedContainsSecret(next, known, depth + 1)) return true;
  }
  if (/^(?:[A-Fa-f0-9]{2}){16,}$/.test(trimmed)) {
    const next = decodeHexSafe(trimmed);
    if (next && decodedContainsSecret(next, known, depth + 1)) return true;
  }
  return false;
}

function scrubEncodedChunk(chunk, known) {
  let s = chunk;

  // 0. Multi-line MIME-wrapped Base64 blocks (including YAML/Markdown indented lines):
  //    reassemble wrapped lines so middle lines never survive after the header line is redacted.
  s = s.replace(/(^|\r?\n)([ \t]*[A-Za-z0-9+/]{40,}(?:\r?\n[ \t]*[A-Za-z0-9+/]{4,}={0,2})+)(?=$|\r?\n)/g, (full, lead, block) => {
    const joined = block.replace(/\s+/g, '');
    if (joined.length > MAX_DECODE_TOKEN_CHARS) return full;
    const dec = decodeBase64Safe(joined);
    return dec && decodedContainsSecret(dec, known) ? `${lead}${HIDDEN}` : full;
  });

  if (/%[0-9A-Fa-f]{2}/.test(s)) {
    s = s.replace(/([^\s"'`<>]{6,65536})/g, (tok) => {
      if (!/%[0-9A-Fa-f]{2}/.test(tok)) return tok;
      let replacedAny = false;
      const scrubbedSegments = tok.replace(/[^/?&#=]{6,65536}/g, (seg) => {
        if (!/%[0-9A-Fa-f]{2}/.test(seg)) return seg;
        const dec = decodePercentSafe(seg);
        if (dec && decodedContainsSecret(dec, known)) {
          replacedAny = true;
          return HIDDEN;
        }
        return seg;
      });
      if (replacedAny) return scrubbedSegments;
      const wholeDec = decodePercentSafe(tok);
      return wholeDec && decodedContainsSecret(wholeDec, known) ? HIDDEN : tok;
    });
  }

  // Whole standard Base64 segments (may contain '/' or JSON-escaped '\/' inside payload, up to 65,536 chars).
  s = s.replace(/(?<![A-Za-z0-9+/_-])[A-Za-z0-9+/](?:\\\/|[A-Za-z0-9+/]){23,65535}={0,2}(?![A-Za-z0-9+/=_-])/g, (tok) => {
    const dec = decodeBase64Safe(tok.replace(/\\\//g, '/'));
    return dec && decodedContainsSecret(dec, known) ? HIDDEN : tok;
  });

  // Path- or prefix-delimited Base64 / Base64url segments (linear on long hyphen runs).
  s = s.replace(/(?<![A-Za-z0-9+_-])[A-Za-z0-9+_-]{24,65536}={0,2}(?![A-Za-z0-9+=_-])/g, (tok) => {
    const dec = decodeBase64Safe(tok);
    if (dec && decodedContainsSecret(dec, known)) return HIDDEN;
    if (tok.includes('-')) {
      return tok.replace(/[A-Za-z0-9+_]{24,65536}={0,2}/g, (part) => {
        const pDec = decodeBase64Safe(part);
        return pDec && decodedContainsSecret(pDec, known) ? HIDDEN : part;
      });
    }
    return tok;
  });

  // Hex-encoded segments (32+ hex chars, even length; ordinary git SHAs fail printable UTF-8 + secret shape).
  s = s.replace(/(?<![A-Fa-f0-9])(?:[A-Fa-f0-9]{2}){16,32768}(?![A-Fa-f0-9])/g, (tok) => {
    const dec = decodeHexSafe(tok);
    return dec && decodedContainsSecret(dec, known) ? HIDDEN : tok;
  });

  return s;
}

function isTokenChar(ch) {
  return !/[\s"'`<>]/.test(ch);
}

/**
 * Split long inputs strictly on whitespace, quote, or angle-bracket boundaries (matching
 * scrubEncodedChunk's broadest token class) so no encoded secret or URL is ever bisected.
 */
function scrubEncodedText(text, known) {
  if (text.length <= ENCODED_CHUNK_CHARS) return scrubEncodedChunk(text, known);
  const parts = [];
  let start = 0;
  while (start < text.length) {
    let end = Math.min(text.length, start + ENCODED_CHUNK_CHARS);
    if (end < text.length) {
      const minEnd = Math.max(start + 1, end - ENCODED_SPLIT_SCAN);
      let snapped = -1;
      for (let i = end; i > minEnd; i--) {
        if (!isTokenChar(text[i - 1])) {
          snapped = i;
          break;
        }
      }
      if (snapped === -1) {
        const maxEnd = Math.min(text.length, end + ENCODED_SPLIT_SCAN);
        for (let i = end; i < maxEnd; i++) {
          if (!isTokenChar(text[i])) {
            snapped = i + 1;
            break;
          }
        }
      }
      if (snapped !== -1) end = snapped;
    }
    parts.push(scrubEncodedChunk(text.slice(start, end), known));
    start = end;
  }
  return parts.join('');
}

/** What `text` holds that looks like a secret (raw or encoded), or null. */
export function secretLookalike(text) {
  const s = String(text ?? '');
  if (!s) return null;
  const raw = matchRawLookalike(s);
  if (raw) return raw;
  if (scrubEncodedText(s, []) !== s) return 'an encoded secret';
  return null;
}

/** `text` on one line with anything secret-shaped (raw or encoded), and the given secrets, removed. */
export function scrub(text, secrets = []) {
  let out = String(text ?? '');
  const uniqueKnown = [...new Set(secrets)]
    .filter((s) => typeof s === 'string' && s.length > 0)
    .sort((a, b) => b.length - a.length);

  for (const secret of uniqueKnown) {
    out = out.split(secret).join(HIDDEN);
    if (secret.length >= 6) {
      const pct = encodeURIComponent(secret);
      if (pct !== secret) out = out.split(pct).join(HIDDEN);
      const b64 = Buffer.from(secret, 'utf8').toString('base64').replace(/=+$/, '');
      if (b64.length >= 8) out = out.split(b64).join(HIDDEN);
      const b64u = Buffer.from(secret, 'utf8').toString('base64url');
      if (b64u.length >= 8) out = out.split(b64u).join(HIDDEN);
      const hex = Buffer.from(secret, 'utf8').toString('hex');
      if (hex.length >= 12) {
        out = out.split(hex).join(HIDDEN);
        out = out.split(hex.toUpperCase()).join(HIDDEN);
      }
    }
  }

  // Scrub URL passwords and Authorization headers BEFORE provider-key lookalikes so replacing
  // a key-shaped URL username (such as an AWS access-key ID) with `[hidden]` never hides its password.
  out = out.replace(URL_CREDENTIALS, (full, scheme, user, pass, offset, whole) =>
    isPortBoundaryFalsePositive(whole, offset, full.length, user, pass) ? full : `${scheme}${user}:${HIDDEN}@`,
  );
  out = out.replace(AUTH_HEADER_CREDENTIALS, (full, prefix, scheme, token) => {
    if (!isRealAuthHeaderMatch(scheme, token)) return full;
    const { trail } = splitTrailingSentencePunct(token);
    return `${prefix}${HIDDEN}${trail}`;
  });
  out = scrubAuthHeaderArrays(out);
  out = scrubAuthHeaderYamlLists(out);
  for (const [pattern] of LOOKALIKES) out = out.replace(pattern, HIDDEN);
  out = scrubEncodedText(out, uniqueKnown.filter((s) => s.length >= 6));
  return out.replace(/\s+/g, ' ').trim();
}
