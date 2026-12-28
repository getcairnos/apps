#!/usr/bin/env node
/**
 * CairnOS Official Apps Registry, Core-Plugins & Pure-White v2 CI Validator (Zero External Dependencies)
 *
 * Checks:
 *   1. registry.json JSON syntax, schema, URL security, SHA-256 & size_bytes, domestic catalog split,
 *      and Ed25519 cairn-sigset:v1 signature verification against registry.json.sig
 *   2. core-plugins/manifest.json & feed.json schema, tarball SHA-256/size integrity,
 *      inner tarball manifest.json file hashes & manifest.json.sig Ed25519 verification
 *   3. rules/rules.json schema & Ed25519 signature verification against rules/rules.json.sig
 *   4. Strict ban on removed non-compliant files (route feed, VPS prompt, egress installer)
 *   5. roaming/public-relays.json strict CN-only region & zero overseas domain validation
 *   6. Pure-white v2 compliance scan across ALL repository text files AND inside ALL *.tar.gz archives
 *   7. ADR-069 de-branding, LF purity, and embedded SHA-256 check on scripts/*.sh
 *
 * Usage:
 *   node scripts/validate-registry.mjs
 *   node scripts/validate-registry.mjs --self-test
 *   node scripts/validate-registry.mjs --allow-unsigned-pending --self-test
 */

import { execFileSync } from "node:child_process";
import { createHash, createPublicKey, verify as cryptoVerify } from "node:crypto";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { extname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { isBlockedOverseasHost, normalizeAndValidatePublicRelayURI } from "./public-relay-utils.mjs";

const ROOT = resolve(fileURLToPath(new URL("..", import.meta.url)));

// Official CairnOS PurposePlugin Ed25519 public keys (public data; matches release-origins.json & firmware trustanchor).
// Includes ADR-078 Dual-iPhone Primary (iPhone13) + Standby (iPhoneXR4) + transition key.
// Can be overridden or extended (comma-separated 64-hex keys for rotation) via CAIRN_PLUGIN_PUBKEY_HEX.
const DEFAULT_PLUGIN_PUBKEY_HEX =
  "ed349dd6804ebe96682cbe8c047c202d003b9fdc24630f66b1b218e7c079edf3,32df8a854cd69ed024f841682a63ed8feb9921369bed189c80ba73412b581f47,37626524b874aabfb5ce371db4acccfc77074dc1825ff90b415ea418d25a296e";

// RFC 8410 ASN.1 SubjectPublicKeyInfo header for raw 32-byte Ed25519 public keys.
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const SIGSET_HEADER = "cairn-sigset:v1";
const MAX_SIGSET_ENTRIES = 4;

const VALID_ARCHES = new Set(["arm64", "amd64", "noarch", "all", "any"]);
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
const ID_RE = /^[a-z0-9][a-z0-9-]*$/;
const SHA256_RE = /^[0-9a-f]{64}$/;
const ISO_UTC_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/;

const IGNORED_DIRS = new Set([".git", "node_modules"]);
const TEXT_EXTENSIONS = new Set([
  ".js",
  ".mjs",
  ".cjs",
  ".html",
  ".htm",
  ".css",
  ".json",
  ".sig",
  ".md",
  ".txt",
  ".yml",
  ".yaml",
  ".go",
  ".mod",
  ".sum",
  ".sh",
  ".svg",
]);
const TARBALL_TEXT_EXTENSIONS = new Set([
  ".js",
  ".mjs",
  ".cjs",
  ".html",
  ".htm",
  ".css",
  ".json",
  ".md",
  ".sh",
  ".txt",
  ".yml",
  ".yaml",
]);

// Forbidden removed artifacts that must NEVER exist in this pure-white domestic repository.
const FORBIDDEN_REPO_FILES = [
  "routes/smart" + "-feed.json",
  "routes/smart" + "-feed.json.sig",
  "guides/us" + "-vps-prompt.md",
  "scripts/setup" + "-egress.sh",
  "scripts/setup" + "-cairn-egress.sh",
];

// Patterns are assembled dynamically so this validator passes its own pure-white self-audit.
const FORBIDDEN_RULES = [
  {
    name: "non_public_visibility_yaml",
    re: new RegExp("\\bvis" + "ibility\\s*:\\s*(?:inter" + "nal|sa" + "les)\\b", "i"),
  },
  {
    name: "non_public_visibility_json",
    re: new RegExp("\"vis" + "ibility\"\\s*:\\s*\"(?:inter" + "nal|sa" + "les)\"", "i"),
  },
  {
    name: "internal_windows_path",
    re: new RegExp("[A-Za-z]:\\\\(?:" + "AI" + "Router|Users\\\\)", "i"),
  },
  {
    name: "internal_unix_home_path",
    re: new RegExp("/(?:Users|home)/[a-zA-Z0-9._-]+/"),
  },
  {
    name: "internal_repo_reference",
    re: new RegExp("\\b(?:" + "sk" + "5gate|cairn-" + "hub)\\b", "i"),
  },
  {
    name: "banned_brand_pinyin",
    re: new RegExp("\\b" + "cheng" + "xi\\b", "i"),
  },
  {
    name: "retired_device_ip",
    re: new RegExp("\\b192\\.168\\." + "102\\.1\\b"),
  },
  {
    name: "internal_kb_marker",
    re: new RegExp("内部客服" + "排查|内部客服" + "标准引导|销售" + "话术"),
  },
  {
    name: "third_party_copyrighted_name",
    re: new RegExp("\\bOpen-" + "Box\\b", "i"),
  },
  {
    name: "leaked_secret_or_private_key",
    re: new RegExp(
      "(?:ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-(?:ant|proj)-[A-Za-z0-9_-]{16,}|BEGIN (?:RSA |EC |OPENSSH )?PRI" +
        "VATE KEY)",
    ),
  },
  {
    name: "legacy_test_cos_bucket",
    re: new RegExp("cairn-" + "test", "i"),
  },
  {
    // Catch generic proxy wording while permitting legitimate enterprise "反向代理" (reverse proxy).
    name: "forbidden_proxy_term",
    re: new RegExp("(?<!反向)代" + "理"),
  },
  {
    name: "forbidden_cross_border",
    re: new RegExp("出" + "海|跨" + "境|海外" + "加速|翻" + "墙|梯" + "子|科学" + "上网"),
  },
  {
    name: "forbidden_adblock",
    re: new RegExp("去" + "广告|\\bad" + "block\\b|\\bad" + "guard\\b|净化" + "拦截", "i"),
  },
  {
    name: "forbidden_fingerprint_browser",
    re: new RegExp("指纹" + "浏览器|\\bAds" + "Power\\b", "i"),
  },
  {
    name: "forbidden_proxy_ports",
    re: new RegExp("(?<![0-9.])(?:" + "78" + "90|" + "78" + "91|" + "108" + "18|" + "108" + "08)(?![0-9.])"),
  },
  {
    name: "forbidden_overseas_dns_probe",
    re: new RegExp(
      "(?<![0-9.])(?:" +
        "1\\.1\\." +
        "1\\.1|" +
        "8\\.8\\." +
        "8\\.8)(?![0-9.])|gst" +
        "atic|goo" +
        "gle\\.com/generate_204",
      "i",
    ),
  },
  {
    name: "forbidden_egress_wizard_and_split",
    re: new RegExp("同时部署固定" + "出口网关|智能" + "分流"),
  },
  {
    name: "forbidden_overseas_boost",
    re: new RegExp("overseas-" + "boost", "i"),
  },
  {
    name: "forbidden_residential_isp",
    re: new RegExp("家" + "宽|双" + "ISP|丽" + "萨|\\bCN" + "2\\b|\\bAS" + "9929\\b|\\bCMI" + "N2\\b", "i"),
  },
  {
    name: "forbidden_removed_artifacts",
    re: new RegExp("smart-" + "feed|us-" + "vps|setup-" + "egress|setup-cairn-" + "egress|HK-" + "Egress", "i"),
  },
  {
    name: "forbidden_domestic_tg_bot",
    re: new RegExp("cairn-" + "tg-bot", "i"),
  },
  {
    name: "forbidden_proxy_engines",
    re: new RegExp("\\b(?:" + "v2" + "ray|mih" + "omo|sing-" + "box|cl" + "ash)\\b", "i"),
  },
  {
    name: "forbidden_overseas_media_social",
    re: new RegExp("\\b(?:" + "you" + "tube|tik" + "tok|tele" + "gram)\\b", "i"),
  },
  {
    name: "forbidden_overseas_relay_domain",
    re: new RegExp("(?:^|[^a-z0-9-])(?:us01\\.)?" + "225284" + "\\.xyz\\b", "i"),
  },
  {
    name: "forbidden_egress_script_modes",
    re: new RegExp(
      "(?:--mode\\s+(?:" +
        "egr" +
        "ess|tun" +
        "nel)\\b|--enable-exit-" +
        "node\\b|api\\.open" +
        "ai\\.com|api\\.anthr" +
        "opic\\.com|api\\.x\\." +
        "ai)",
      "i",
    ),
  },
];

// Additional rules enforced strictly on shell scripts (scripts/*.sh): no hardcoded overseas AI endpoint probes.
const SHELL_SCRIPT_FORBIDDEN_RULES = [
  {
    name: "forbidden_hardcoded_ai_probe",
    re: new RegExp("(?:api\\.open" + "ai\\.com|api\\.anthr" + "opic\\.com|api\\.x\\." + "ai)", "i"),
  },
];

// ADR-069: Shell scripts under scripts/*.sh must be 100% debranded neutral Linux ops scripts.
// Only official pure-white download origin URLs in controller scripts (setup.sh / ali.sh) are permitted.
const ADR069_BRAND_RE = new RegExp("cai" + "rn|成" + "蹊", "i");
const ADR069_ALLOWED_DOWNLOAD_URL_RE = new RegExp(
  "https://(?:" +
    "cai" +
    "rnos-1251061640\\.cos\\.ap-guangzhou\\.myqcloud\\.com|" +
    "dl\\.cai" +
    "rnos\\.net|" +
    "raw\\.githubusercontent\\.com/getcai" +
    "rnos" +
    ")/[A-Za-z0-9._/%-]+",
  "gi",
);
const ADR069_STRICT_ZERO_URL_SCRIPTS = new Set(["setup-relay.sh", "setup-cairn-relay.sh"]);

function loadTrustedKeys() {
  const rawList = (process.env.CAIRN_PLUGIN_PUBKEY_HEX || "").trim() || DEFAULT_PLUGIN_PUBKEY_HEX;
  const items = rawList
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean);
  if (items.length === 0) {
    throw new Error("No trusted Ed25519 plugin public keys configured");
  }
  const byFingerprint = new Map();
  for (const hexKey of items) {
    if (!/^[0-9a-f]{64}$/.test(hexKey)) {
      throw new Error(`Invalid Ed25519 public key hex "${hexKey}" (expected 64 lowercase hex chars)`);
    }
    const rawPub = Buffer.from(hexKey, "hex");
    const fp = createHash("sha256").update(rawPub).digest("hex");
    const spkiDer = Buffer.concat([ED25519_SPKI_PREFIX, rawPub]);
    const keyObj = createPublicKey({ key: spkiDer, format: "der", type: "spki" });
    byFingerprint.set(fp, { hexKey, fp, keyObj });
  }
  return byFingerprint;
}

function parseSignatureSet(sigRaw) {
  const text = sigRaw.toString("utf8").replace(/\r\n/g, "\n");
  if (!text.trim()) {
    throw new Error("signature file is empty");
  }
  const trimmed = text.endsWith("\n") ? text.slice(0, -1) : text;
  const lines = trimmed.split("\n");
  if (lines[0] !== SIGSET_HEADER) {
    throw new Error(`invalid signature header (expected "${SIGSET_HEADER}", got "${lines[0]}")`);
  }
  const entryLines = lines.slice(1);
  if (entryLines.length === 0 || entryLines.length > MAX_SIGSET_ENTRIES) {
    throw new Error(`signature set must have 1..${MAX_SIGSET_ENTRIES} entries, got ${entryLines.length}`);
  }
  const seen = new Set();
  const entries = [];
  for (let i = 0; i < entryLines.length; i++) {
    const parts = entryLines[i].split(" ");
    if (parts.length !== 2) {
      throw new Error(`entry #${i + 1}: expected "<fingerprint> <signature>"`);
    }
    const [fp, sigHex] = parts;
    if (!SHA256_RE.test(fp)) {
      throw new Error(`entry #${i + 1}: invalid fingerprint "${fp}"`);
    }
    if (!/^[0-9a-f]{128}$/.test(sigHex)) {
      throw new Error(`entry #${i + 1}: invalid Ed25519 signature hex`);
    }
    if (seen.has(fp)) {
      throw new Error(`entry #${i + 1}: duplicate fingerprint ${fp.slice(0, 16)}`);
    }
    seen.add(fp);
    entries.push({ fp, sig: Buffer.from(sigHex, "hex") });
  }
  return entries;
}

function verifySigSetBytes(payloadBuf, sigBuf, trustedKeys) {
  const entries = parseSignatureSet(sigBuf);
  for (const entry of entries) {
    const key = trustedKeys.get(entry.fp);
    if (!key) continue;
    if (cryptoVerify(null, payloadBuf, key.keyObj, entry.sig)) {
      return { ok: true, matchedFingerprint: entry.fp };
    }
  }
  return {
    ok: false,
    error: `no signature entry verified against trusted PurposePlugin key(s) (sig fps: ${entries.map((e) => e.fp.slice(0, 16)).join(", ")})`,
  };
}

function verifySignedFile(dataRelPath, sigRelPath, trustedKeys, errors, pendingSigs, allowUnsignedPending) {
  const dataPath = join(ROOT, dataRelPath);
  const sigPath = join(ROOT, sigRelPath);
  if (!existsSync(dataPath)) {
    errors.push(`${dataRelPath}: file missing`);
    return null;
  }
  if (!existsSync(sigPath)) {
    errors.push(`${sigRelPath}: detached signature file missing`);
    return null;
  }
  const dataBuf = readFileSync(dataPath);
  const sigBuf = readFileSync(sigPath);
  try {
    const res = verifySigSetBytes(dataBuf, sigBuf, trustedKeys);
    if (!res.ok) {
      const sha = createHash("sha256").update(dataBuf).digest("hex");
      pendingSigs.push({ dataRelPath, sigRelPath, sha256: sha, reason: res.error });
      if (!allowUnsignedPending) {
        errors.push(`${dataRelPath} vs ${sigRelPath}: Ed25519 verification failed (${res.error})`);
      }
      return { dataBuf, sigBuf, matchedFingerprint: null, verified: false };
    }
    return { dataBuf, sigBuf, matchedFingerprint: res.matchedFingerprint, verified: true };
  } catch (err) {
    errors.push(`${sigRelPath}: ${err.message}`);
    return null;
  }
}

function isPrivateOrReservedHost(hostname) {
  const h = String(hostname || "").toLowerCase().replace(/^\[|\]$/g, "");
  if (!h || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal")) return true;
  if (h === "::1" || h.startsWith("fe80:") || h.startsWith("fc") || h.startsWith("fd")) return true;
  const ipv4 = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (ipv4) {
    const [a, b] = [Number(ipv4[1]), Number(ipv4[2])];
    if (a === 10 || a === 127 || a === 0) return true;
    if (a === 169 && b === 254) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 100 && b >= 64 && b <= 127) return true;
  }
  return false;
}

function validatePublicHttpsUrl(raw, fieldLabel, errors) {
  const s = String(raw || "").trim();
  if (!s) {
    errors.push(`${fieldLabel}: must be a non-empty HTTPS URL`);
    return;
  }
  let u;
  try {
    u = new URL(s);
  } catch {
    errors.push(`${fieldLabel}: invalid URL "${s}"`);
    return;
  }
  if (u.protocol !== "https:") {
    errors.push(`${fieldLabel}: must use https:// (got "${u.protocol}")`);
  }
  if (u.username || u.password) {
    errors.push(`${fieldLabel}: URL must not embed credentials`);
  }
  if (isPrivateOrReservedHost(u.hostname)) {
    errors.push(`${fieldLabel}: hostname "${u.hostname}" must be a public host`);
  }
}

function validatePublicRelayUri(raw, fieldLabel, errors) {
  const clean = normalizeAndValidatePublicRelayURI(raw);
  if (!clean || clean !== String(raw || "").trim()) {
    errors.push(`${fieldLabel}: invalid, non-canonical, or blocked overseas public relay URI ${JSON.stringify(raw)}`);
    return null;
  }
  try {
    const schemeMatch = clean.match(/^([a-z]+):\/\/(.*)$/);
    const parseable = schemeMatch[1] === "tcp" || schemeMatch[1] === "udp" ? `http://${schemeMatch[2]}` : clean;
    const host = new URL(parseable).hostname.replace(/^\[|\]$/g, "");
    if (isBlockedOverseasHost(host)) {
      errors.push(`${fieldLabel}: overseas relay domain "${host}" is forbidden in domestic public-relays.json`);
      return null;
    }
  } catch {
    errors.push(`${fieldLabel}: failed to parse relay host`);
    return null;
  }
  return clean;
}

function validatePublicRelaysManifest(relPath, rawBuf, errors) {
  let doc;
  try {
    doc = JSON.parse(rawBuf.toString("utf8"));
  } catch (err) {
    errors.push(`${relPath}: invalid JSON (${err.message})`);
    return 0;
  }
  if (!doc || typeof doc !== "object" || Array.isArray(doc)) {
    errors.push(`${relPath}: root must be a JSON object`);
    return 0;
  }
  if (doc.schema_version !== "1.0") {
    errors.push(`${relPath}: schema_version must be "1.0"`);
  }
  if (typeof doc.updated_at !== "string" || !ISO_UTC_RE.test(doc.updated_at)) {
    errors.push(`${relPath}: updated_at must be ISO 8601 UTC`);
  }
  if (!Array.isArray(doc.peers) || doc.peers.length === 0) {
    errors.push(`${relPath}: peers must be a non-empty string array`);
    return 0;
  }
  if (!Array.isArray(doc.relays) || doc.relays.length !== doc.peers.length) {
    errors.push(`${relPath}: relays array must match peers length`);
    return 0;
  }
  const seen = new Set();
  for (let i = 0; i < doc.peers.length; i++) {
    const p = validatePublicRelayUri(doc.peers[i], `${relPath}.peers[${i}]`, errors);
    const r = doc.relays[i];
    if (!r || typeof r !== "object" || Array.isArray(r)) {
      errors.push(`${relPath}.relays[${i}]: must be an object`);
      continue;
    }
    const rUri = validatePublicRelayUri(r.uri, `${relPath}.relays[${i}].uri`, errors);
    if (p && rUri && p !== rUri) {
      errors.push(`${relPath}.relays[${i}].uri (${rUri}) must match peers[${i}] (${p})`);
    }
    if (p) {
      if (seen.has(p)) errors.push(`${relPath}: duplicate relay URI "${p}"`);
      seen.add(p);
    }
    if (r.region !== "CN") {
      errors.push(
        `${relPath}.relays[${i}].region: MUST be strictly "CN" (got ${JSON.stringify(r.region)}); overseas relays are forbidden`,
      );
    }
    if (!Number.isInteger(r.relay_http_ms) || r.relay_http_ms <= 0 || r.relay_http_ms > 30000) {
      errors.push(`${relPath}.relays[${i}].relay_http_ms: must be positive integer (1..30000)`);
    }
  }
  return doc.peers.length;
}

function validateRegistryJson(rawBuf, errors) {
  let doc;
  try {
    doc = JSON.parse(rawBuf.toString("utf8"));
  } catch (err) {
    errors.push(`registry.json: invalid JSON (${err.message})`);
    return 0;
  }

  if (!doc || typeof doc !== "object" || Array.isArray(doc)) {
    errors.push("registry.json: root must be a JSON object");
    return 0;
  }

  if (doc.schema_version !== "1.0") {
    errors.push(`registry.json: schema_version must be "1.0" (got ${JSON.stringify(doc.schema_version)})`);
  }
  if (typeof doc.registry_id !== "string" || !ID_RE.test(doc.registry_id)) {
    errors.push(`registry.json: invalid registry_id ${JSON.stringify(doc.registry_id)}`);
  }
  if (typeof doc.name !== "string" || !doc.name.trim()) {
    errors.push("registry.json: name must be a non-empty string");
  }
  validatePublicHttpsUrl(doc.homepage, "registry.json.homepage", errors);
  if (typeof doc.updated_at !== "string" || !ISO_UTC_RE.test(doc.updated_at)) {
    errors.push(`registry.json: updated_at must be ISO 8601 UTC (got ${JSON.stringify(doc.updated_at)})`);
  }
  if (!Array.isArray(doc.mirrors)) {
    errors.push("registry.json: mirrors must be an array");
  } else {
    doc.mirrors.forEach((m, idx) => validatePublicHttpsUrl(m, `registry.json.mirrors[${idx}]`, errors));
  }

  if (!Array.isArray(doc.plugins)) {
    errors.push("registry.json: plugins must be an array");
    return 0;
  }

  const bannedDomesticId = "cairn-" + "tg-bot";
  const seenIdArch = new Set();
  for (let i = 0; i < doc.plugins.length; i++) {
    const p = doc.plugins[i];
    const prefix = `registry.json.plugins[${i}]${p && p.id ? `(${p.id})` : ""}`;
    if (!p || typeof p !== "object" || Array.isArray(p)) {
      errors.push(`${prefix}: must be an object`);
      continue;
    }
    if (typeof p.id !== "string" || !ID_RE.test(p.id)) {
      errors.push(`${prefix}: invalid id ${JSON.stringify(p.id)}`);
    } else if (p.id === bannedDomesticId) {
      errors.push(`${prefix}: plugin "${bannedDomesticId}" is forbidden in the domestic registry`);
    }
    if (typeof p.name !== "string" || !p.name.trim()) {
      errors.push(`${prefix}: name must be a non-empty string`);
    }
    if (typeof p.version !== "string" || !SEMVER_RE.test(p.version)) {
      errors.push(`${prefix}: invalid SemVer version ${JSON.stringify(p.version)}`);
    }
    if (typeof p.category !== "string" || !/^[a-z0-9-]+$/.test(p.category)) {
      errors.push(`${prefix}: invalid category ${JSON.stringify(p.category)}`);
    }
    if (typeof p.arch !== "string" || !VALID_ARCHES.has(p.arch)) {
      errors.push(`${prefix}: invalid arch ${JSON.stringify(p.arch)}`);
    }
    if (typeof p.min_cairnos_version !== "string" || !SEMVER_RE.test(p.min_cairnos_version)) {
      errors.push(`${prefix}: invalid min_cairnos_version ${JSON.stringify(p.min_cairnos_version)}`);
    }
    validatePublicHttpsUrl(p.download_url, `${prefix}.download_url`, errors);
    if (typeof p.sha256 !== "string" || !SHA256_RE.test(p.sha256)) {
      errors.push(`${prefix}: sha256 must be 64 lowercase hex chars`);
    }
    if (!Number.isSafeInteger(p.size_bytes) || p.size_bytes <= 0) {
      errors.push(`${prefix}: size_bytes must be a positive integer (got ${p.size_bytes})`);
    }
    if (typeof p.license !== "string" || !p.license.trim()) {
      errors.push(`${prefix}: license must be a non-empty string`);
    }
    if (typeof p.description !== "string" || !p.description.trim()) {
      errors.push(`${prefix}: description must be a non-empty string`);
    }
    validatePublicHttpsUrl(p.homepage, `${prefix}.homepage`, errors);

    if (p.id && p.arch) {
      const key = `${p.id}@${p.arch}`;
      if (seenIdArch.has(key)) {
        errors.push(`${prefix}: duplicate plugin entry for ${key}`);
      }
      seenIdArch.add(key);
    }
  }

  return doc.plugins.length;
}

function validateCorePluginTarballInternals(
  relArchivePath,
  archivePath,
  trustedKeys,
  errors,
  pendingSigs,
  allowUnsignedPending,
  seenInnerSigSet,
) {
  let entries;
  try {
    entries = execFileSync("tar", ["-tzf", archivePath], { encoding: "utf8", maxBuffer: 10 * 1024 * 1024 })
      .trim()
      .split(/\r?\n/)
      .map((s) => s.trim())
      .filter(Boolean);
  } catch (err) {
    errors.push(`${relArchivePath}: failed to list tar entries (${err.message})`);
    return;
  }
  const entrySet = new Set(entries);
  if (!entrySet.has("manifest.json")) return;

  const manifestBuf = execFileSync("tar", ["-xOzf", archivePath, "manifest.json"], { maxBuffer: 10 * 1024 * 1024 });
  let innerDoc;
  try {
    innerDoc = JSON.parse(manifestBuf.toString("utf8"));
  } catch (err) {
    errors.push(`${relArchivePath}::manifest.json: invalid JSON (${err.message})`);
    return;
  }

  if (innerDoc && innerDoc.files && typeof innerDoc.files === "object") {
    for (const [assetRel, expectedSha] of Object.entries(innerDoc.files)) {
      if (!entrySet.has(assetRel)) {
        errors.push(`${relArchivePath}: inner manifest.json references missing file "${assetRel}"`);
        continue;
      }
      const assetBuf = execFileSync("tar", ["-xOzf", archivePath, assetRel], { maxBuffer: 20 * 1024 * 1024 });
      const actualSha = createHash("sha256").update(assetBuf).digest("hex");
      if (actualSha !== expectedSha) {
        errors.push(
          `${relArchivePath}::${assetRel}: sha256 mismatch (inner manifest=${expectedSha}, tarball=${actualSha})`,
        );
      }
    }
  }

  const sigKey = `${relArchivePath}::manifest.json.sig`;
  if (entrySet.has("manifest.json.sig") && !seenInnerSigSet.has(sigKey)) {
    seenInnerSigSet.add(sigKey);
    const sigBuf = execFileSync("tar", ["-xOzf", archivePath, "manifest.json.sig"], { maxBuffer: 1024 * 1024 });
    try {
      const res = verifySigSetBytes(manifestBuf, sigBuf, trustedKeys);
      if (!res.ok) {
        const innerSha = createHash("sha256").update(manifestBuf).digest("hex");
        pendingSigs.push({
          dataRelPath: `${relArchivePath}::manifest.json`,
          sigRelPath: sigKey,
          sha256: innerSha,
          reason: res.error,
        });
        if (!allowUnsignedPending) {
          errors.push(`${relArchivePath}::manifest.json vs manifest.json.sig: Ed25519 verification failed (${res.error})`);
        }
      }
    } catch (err) {
      errors.push(`${sigKey}: ${err.message}`);
    }
  }
}

function validateCorePluginsManifest(
  relPath,
  rawBuf,
  trustedKeys,
  errors,
  pendingSigs,
  allowUnsignedPending,
  seenInnerSigSet,
) {
  let doc;
  try {
    doc = JSON.parse(rawBuf.toString("utf8"));
  } catch (err) {
    errors.push(`${relPath}: invalid JSON (${err.message})`);
    return 0;
  }

  if (!doc || typeof doc !== "object" || Array.isArray(doc)) {
    errors.push(`${relPath}: root must be a JSON object`);
    return 0;
  }

  if (doc.schema_version !== 1) {
    errors.push(`${relPath}: schema_version must be 1 (got ${JSON.stringify(doc.schema_version)})`);
  }
  if (doc.generated_at !== undefined && (typeof doc.generated_at !== "string" || !ISO_UTC_RE.test(doc.generated_at))) {
    errors.push(`${relPath}: generated_at must be ISO 8601 UTC`);
  }
  if (doc.endpoints !== undefined) {
    if (!doc.endpoints || typeof doc.endpoints !== "object" || Array.isArray(doc.endpoints)) {
      errors.push(`${relPath}: endpoints must be an object`);
    } else {
      if (doc.endpoints.primary_feed_url) {
        validatePublicHttpsUrl(doc.endpoints.primary_feed_url, `${relPath}.endpoints.primary_feed_url`, errors);
      }
      if (doc.endpoints.fallback_feed_url) {
        validatePublicHttpsUrl(doc.endpoints.fallback_feed_url, `${relPath}.endpoints.fallback_feed_url`, errors);
      }
    }
  }

  if (!Array.isArray(doc.plugins) || doc.plugins.length === 0) {
    errors.push(`${relPath}: plugins must be a non-empty array`);
    return 0;
  }

  const seenIds = new Set();
  for (let i = 0; i < doc.plugins.length; i++) {
    const item = doc.plugins[i];
    const prefix = `${relPath}.plugins[${i}]${item && item.id ? `(${item.id})` : ""}`;
    if (!item || typeof item !== "object" || Array.isArray(item)) {
      errors.push(`${prefix}: must be an object`);
      continue;
    }
    if (typeof item.id !== "string" || !ID_RE.test(item.id)) {
      errors.push(`${prefix}: invalid id ${JSON.stringify(item.id)}`);
    } else if (seenIds.has(item.id)) {
      errors.push(`${prefix}: duplicate plugin id "${item.id}"`);
    } else {
      seenIds.add(item.id);
    }
    if (typeof item.version !== "string" || !SEMVER_RE.test(item.version)) {
      errors.push(`${prefix}: invalid version ${JSON.stringify(item.version)}`);
    }
    if (
      item.min_core_version !== undefined &&
      (typeof item.min_core_version !== "string" || !SEMVER_RE.test(item.min_core_version))
    ) {
      errors.push(`${prefix}: invalid min_core_version ${JSON.stringify(item.min_core_version)}`);
    }
    if (typeof item.sha256 !== "string" || !SHA256_RE.test(item.sha256)) {
      errors.push(`${prefix}: sha256 must be 64 lowercase hex chars`);
    }
    if (!Number.isSafeInteger(item.size_bytes) || item.size_bytes <= 0) {
      errors.push(`${prefix}: size_bytes must be a positive integer`);
    }
    if (item.package_url) {
      validatePublicHttpsUrl(item.package_url, `${prefix}.package_url`, errors);
    }
    if (item.filename) {
      if (
        typeof item.filename !== "string" ||
        item.filename.includes("/") ||
        item.filename.includes("\\") ||
        item.filename.includes("..")
      ) {
        errors.push(`${prefix}: unsafe filename ${JSON.stringify(item.filename)}`);
      } else {
        const archivePath = join(ROOT, "core-plugins", item.filename);
        if (existsSync(archivePath)) {
          const buf = readFileSync(archivePath);
          const actualSha = createHash("sha256").update(buf).digest("hex");
          if (buf.length !== item.size_bytes) {
            errors.push(
              `${prefix}: archive ${item.filename} size mismatch (manifest=${item.size_bytes}, disk=${buf.length})`,
            );
          }
          if (actualSha !== item.sha256) {
            errors.push(
              `${prefix}: archive ${item.filename} sha256 mismatch (manifest=${item.sha256}, disk=${actualSha})`,
            );
          }
          validateCorePluginTarballInternals(
            `core-plugins/${item.filename}`,
            archivePath,
            trustedKeys,
            errors,
            pendingSigs,
            allowUnsignedPending,
            seenInnerSigSet,
          );
        }
      }
    } else if (!item.package_url) {
      errors.push(`${prefix}: must specify filename or package_url`);
    }
  }

  return doc.plugins.length;
}

function validateRulesJson(relPath, rawBuf, errors) {
  let doc;
  try {
    doc = JSON.parse(rawBuf.toString("utf8"));
  } catch (err) {
    errors.push(`${relPath}: invalid JSON (${err.message})`);
    return 0;
  }
  if (!doc || typeof doc !== "object" || Array.isArray(doc)) {
    errors.push(`${relPath}: root must be a JSON object`);
    return 0;
  }
  if (doc.schema_version !== 1) {
    errors.push(`${relPath}: schema_version must be 1`);
  }
  if (!Array.isArray(doc.rules) || doc.rules.length === 0) {
    errors.push(`${relPath}: rules must be a non-empty array`);
    return 0;
  }
  for (let i = 0; i < doc.rules.length; i++) {
    const r = doc.rules[i];
    const prefix = `${relPath}.rules[${i}]`;
    if (!r || typeof r !== "object" || Array.isArray(r)) {
      errors.push(`${prefix}: must be an object`);
      continue;
    }
    if (Array.isArray(r.access_modes)) {
      for (const m of r.access_modes) {
        if (m === "egr" + "ess" || m === "tun" + "nel") {
          errors.push(`${prefix}: disallowed access_mode "${m}" in domestic pure-white rules`);
        }
      }
    }
  }
  return doc.rules.length;
}

function checkTextAgainstForbiddenRules(label, text, errors) {
  for (const rule of FORBIDDEN_RULES) {
    const m = text.match(rule.re);
    if (m) {
      errors.push(`Pure-white compliance violation in ${label}: rule "${rule.name}" matched "${m[0]}"`);
    }
  }
}

function collectRepoFiles(dir = ROOT, out = { textFiles: [], tarballs: [] }) {
  const entries = readdirSync(dir).sort();
  for (const name of entries) {
    const full = join(dir, name);
    const st = statSync(full);
    if (st.isDirectory()) {
      if (IGNORED_DIRS.has(name)) continue;
      collectRepoFiles(full, out);
    } else if (st.isFile()) {
      const rel = relative(ROOT, full).replaceAll("\\", "/");
      const low = name.toLowerCase();
      if (low.endsWith(".tar.gz") || low.endsWith(".tgz")) {
        out.tarballs.push({ rel, full });
        continue;
      }
      const ext = extname(low);
      if (TEXT_EXTENSIONS.has(ext)) {
        out.textFiles.push({ rel, full });
      }
    }
  }
  return out;
}

function scanTarballTextFiles(relArchivePath, archivePath, errors) {
  let entries;
  try {
    entries = execFileSync("tar", ["-tzf", archivePath], { encoding: "utf8", maxBuffer: 10 * 1024 * 1024 })
      .trim()
      .split(/\r?\n/)
      .map((s) => s.trim())
      .filter(Boolean);
  } catch (err) {
    errors.push(`${relArchivePath}: failed to inspect archive with tar -tzf (${err.message})`);
    return 0;
  }

  let scannedMembers = 0;
  for (const member of entries) {
    if (member.endsWith("/")) continue;
    const ext = extname(member.toLowerCase());
    if (!TARBALL_TEXT_EXTENSIONS.has(ext)) continue;
    let text;
    try {
      text = execFileSync("tar", ["-xOzf", archivePath, member], {
        encoding: "utf8",
        maxBuffer: 20 * 1024 * 1024,
      });
    } catch (err) {
      errors.push(`${relArchivePath}::${member}: failed to extract via tar -xOzf (${err.message})`);
      continue;
    }
    checkTextAgainstForbiddenRules(`${relArchivePath}::${member}`, text, errors);
    scannedMembers++;
  }
  return scannedMembers;
}

function runPureWhiteScan(errors) {
  const { textFiles, tarballs } = collectRepoFiles(ROOT);
  for (const f of textFiles) {
    const text = readFileSync(f.full, "utf8");
    checkTextAgainstForbiddenRules(f.rel, text, errors);
  }
  let tarballMembers = 0;
  for (const tb of tarballs) {
    tarballMembers += scanTarballTextFiles(tb.rel, tb.full, errors);
  }
  return { textCount: textFiles.length, tarballCount: tarballs.length, tarballMembers };
}

function checkAdr069ScriptContent(relPath, fileName, text, errors) {
  if (text.startsWith("\uFEFF")) {
    errors.push(`ADR-069 (${relPath}): UTF-8 BOM is forbidden in shell scripts`);
  }
  if (text.includes("\r\n")) {
    errors.push(`ADR-069 (${relPath}): CRLF line endings detected (must be pure LF)`);
  }
  const strictRawZero = ADR069_STRICT_ZERO_URL_SCRIPTS.has(fileName);
  const lines = text.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const target = strictRawZero ? line : line.replace(ADR069_ALLOWED_DOWNLOAD_URL_RE, "");
    const m = target.match(ADR069_BRAND_RE);
    if (m) {
      errors.push(
        `ADR-069 debranding violation in ${relPath}:${i + 1}: forbidden brand token "${m[0]}" in "${line.trim().slice(0, 120)}"`,
      );
    }
  }
  for (const rule of SHELL_SCRIPT_FORBIDDEN_RULES) {
    const m = text.match(rule.re);
    if (m) {
      errors.push(`Pure-white shell script violation in ${relPath}: rule "${rule.name}" matched "${m[0]}"`);
    }
  }
}

function validateShellScriptsAdr069(errors) {
  const scriptsDir = join(ROOT, "scripts");
  if (!existsSync(scriptsDir)) return 0;
  const shFiles = readdirSync(scriptsDir)
    .filter((n) => n.endsWith(".sh"))
    .sort();
  const shaByName = new Map();
  let setupText = "";

  for (const name of shFiles) {
    const full = join(scriptsDir, name);
    const buf = readFileSync(full);
    const text = buf.toString("utf8");
    shaByName.set(name, createHash("sha256").update(buf).digest("hex"));
    if (name === "setup.sh") setupText = text;
    checkAdr069ScriptContent(`scripts/${name}`, name, text, errors);
  }

  // Verify setup.sh embedded RELAY_SCRIPT_SHA256 matches script on disk
  if (setupText) {
    const nMatch = setupText.match(/^RELAY_SCRIPT_NAME="([^"]+)"/m);
    const sMatch = setupText.match(/^RELAY_SCRIPT_SHA256="([0-9a-f]{64})"/m);
    if (!nMatch || !sMatch) {
      errors.push("scripts/setup.sh: missing RELAY_SCRIPT_NAME or RELAY_SCRIPT_SHA256 declaration");
    } else {
      const actualSha = shaByName.get(nMatch[1]);
      if (!actualSha) {
        errors.push(`scripts/setup.sh: referenced sub-script scripts/${nMatch[1]} not found`);
      } else if (actualSha !== sMatch[1]) {
        errors.push(
          `scripts/setup.sh: RELAY_SCRIPT_SHA256 mismatch for ${nMatch[1]} (setup.sh=${sMatch[1]}, disk=${actualSha})`,
        );
      }
    }
  }

  // Verify relay canonical & compat alias parity when both exist
  if (shaByName.has("setup-relay.sh") && shaByName.has("setup-cairn-relay.sh")) {
    if (shaByName.get("setup-relay.sh") !== shaByName.get("setup-cairn-relay.sh")) {
      errors.push("scripts/setup-cairn-relay.sh diverged from canonical scripts/setup-relay.sh");
    }
  }

  return shFiles.length;
}

function runSelfTests(trustedKeys, tamperTargets, errors) {
  // 1. Tampered Ed25519 signature check
  for (const [label, sigObj] of tamperTargets) {
    if (!sigObj || !sigObj.verified) continue;
    const tampered = Buffer.from(sigObj.dataBuf);
    tampered[0] ^= 0x01;
    const neg = verifySigSetBytes(tampered, sigObj.sigBuf, trustedKeys);
    if (neg.ok) {
      errors.push(`self-test: tampered ${label} unexpectedly passed Ed25519 verification`);
    }
  }

  // 2. Negative tests for expanded pure-white v2 lexicon
  const mustCatchSamples = [
    ["case_proxy_node", "连接代" + "理节点失败"],
    ["case_cross_border_a", "专注出" + "海加速"],
    ["case_cross_border_b", "跨" + "境业务专线"],
    ["case_ad_filter", "生成去" + "广告插件"],
    ["case_fp_browser", "配置指纹" + "浏览器"],
    ["case_fp_vendor", "导入 Ads" + "Power"],
    ["case_port_a", "listen 127.0.0.1:" + "78" + "90"],
    ["case_port_a2", "socks port " + "78" + "91"],
    ["case_port_b", "port=" + "108" + "18"],
    ["case_port_c", "port=" + "108" + "08"],
    ["case_dns_cf", "ip route get " + "1.1." + "1.1"],
    ["case_dns_gg", "nameserver " + "8.8." + "8.8"],
    ["case_probe_gs", "https://www.gst" + "atic.com/generate_204"],
    ["case_probe_g204", "http://clients3.goo" + "gle.com/generate_204"],
    ["case_egress_wizard", "勾选「同时部署固定" + "出口网关」"],
    ["case_smart_split", "开启智能" + "分流规则"],
    ["case_api_oai", "https://api.open" + "ai.com/v1"],
    ["case_api_ant", "https://api.anthr" + "opic.com/v1"],
    ["case_boost_pkg", "plugin overseas-" + "boost"],
    ["case_res_ip", "独享美国家" + "宽"],
    ["case_dual_isp", "双" + "ISP 静态线路"],
    ["case_res_vendor", "丽" + "萨主机"],
    ["case_route_a", "电信 CN" + "2 GIA"],
    ["case_route_b", "联通 AS" + "9929"],
    ["case_route_c", "移动 CMI" + "N2"],
    ["case_removed_a", "routes/smart-" + "feed.json"],
    ["case_removed_b", "guides/us-" + "vps-prompt.md"],
    ["case_removed_c", "scripts/setup-" + "egress.sh"],
    ["case_removed_bot", "plugin cairn-" + "tg-bot"],
    ["case_core_a", "core v2" + "ray"],
    ["case_core_b", "engine mih" + "omo"],
    ["case_core_c", "core sing-" + "box"],
    ["case_core_d", "use cl" + "ash rules"],
    ["case_media_a", "watch you" + "tube"],
    ["case_media_b", "shop tik" + "tok"],
    ["case_social_c", "notify tele" + "gram"],
    ["case_legacy_cos", "https://cairn-" + "test-1251061640.cos.ap-guangzhou.myqcloud.com/a"],
    ["case_overseas_relay", "udp://us01." + "225284" + ".xyz:11010"],
    ["case_mode_a", "setup.sh --mode egr" + "ess"],
    ["case_mode_b", "setup.sh --mode tun" + "nel"],
    ["case_exit_flag", "easytier --enable-exit-" + "node"],
  ];
  for (const [caseName, sample] of mustCatchSamples) {
    const tmpErrs = [];
    checkTextAgainstForbiddenRules(`mock/${caseName}`, sample, tmpErrs);
    if (tmpErrs.length === 0) {
      errors.push(`self-test: forbidden lexicon failed to catch case "${caseName}"`);
    }
  }
  const shProbeErrs = [];
  checkAdr069ScriptContent("scripts/mock-probe.sh", "setup.sh", "#!/usr/bin/env bash\ncurl https://api.open" + "ai.com/v1/models\n", shProbeErrs);
  if (shProbeErrs.length === 0) {
    errors.push("self-test: shell script gate failed to catch hardcoded AI endpoint probe");
  }

  // 3. Positive check: legitimate "反向代理" must NOT false-positive
  const revProxyErrs = [];
  checkTextAgainstForbiddenRules("mock/reverse-proxy", "内网服务反向代理门面，支持子路径映射", revProxyErrs);
  if (revProxyErrs.length > 0) {
    errors.push(`self-test: legitimate reverse-proxy text falsely triggered: ${revProxyErrs.join("; ")}`);
  }

  // 4. Negative check: tarball scanner catches forbidden text inside a .tar.gz archive
  const tmpDir = mkdtempSync(join(tmpdir(), "cairn-val-selftest-"));
  try {
    const badJsPath = join(tmpDir, "bad.js");
    const badTarPath = join(tmpDir, "bad.tar.gz");
    writeFileSync(badJsPath, `const p = "请执行【生成去${"广告"}插件】";\n`, "utf8");
    execFileSync("tar", ["-czf", badTarPath, "-C", tmpDir, "bad.js"]);
    const tarErrs = [];
    scanTarballTextFiles("mock/bad.tar.gz", badTarPath, tarErrs);
    if (tarErrs.length === 0) {
      errors.push("self-test: tarball scanner failed to catch forbidden text inside mock/bad.tar.gz");
    }
  } finally {
    rmSync(tmpDir, { recursive: true, force: true });
  }

  // 5. Negative check: public-relays.json rejects GLOBAL region and overseas relay domain
  const badRelayDoc = Buffer.from(
    JSON.stringify({
      schema_version: "1.0",
      updated_at: "2026-12-28T00:00:00Z",
      peers: ["tcp://" + "225284" + ".xyz:11010"],
      relays: [
        {
          uri: "tcp://" + "225284" + ".xyz:11010",
          region: "GLO" + "BAL",
          relay_http_ms: 120,
        },
      ],
    }),
    "utf8",
  );
  const relayNegErrs = [];
  validatePublicRelaysManifest("mock/public-relays.json", badRelayDoc, relayNegErrs);
  if (relayNegErrs.length < 2) {
    errors.push("self-test: public-relays validator failed to reject overseas domain and non-CN region");
  }

  // 6. Negative check: domestic registry rejects forbidden bot plugin
  const badRegDoc = Buffer.from(
    JSON.stringify({
      schema_version: "1.0",
      registry_id: "cairnos-official",
      name: "Test",
      homepage: "https://github.com/getcairnos/apps",
      updated_at: "2026-12-28T00:00:00Z",
      mirrors: [],
      plugins: [
        {
          id: "cairn-" + "tg-bot",
          name: "Bot",
          version: "1.0.0",
          category: "automation",
          arch: "arm64",
          min_cairnos_version: "0.9.0",
          download_url: "https://github.com/getcairnos/apps/releases/download/v1/a.tar.gz",
          sha256: "a".repeat(64),
          size_bytes: 100,
          license: "MIT",
          description: "desc",
          homepage: "https://github.com/getcairnos/apps",
        },
      ],
    }),
    "utf8",
  );
  const regNegErrs = [];
  validateRegistryJson(badRegDoc, regNegErrs);
  if (regNegErrs.length === 0) {
    errors.push("self-test: domestic registry validator failed to reject forbidden bot plugin");
  }

  // 7. Negative + Positive check: ADR-069 debranding gate
  const adrNegErrs = [];
  checkAdr069ScriptContent("scripts/mock-bad.sh", "setup.sh", "#!/usr/bin/env bash\nDIR=/etc/cai" + "rn-relay\n", adrNegErrs);
  if (adrNegErrs.length === 0) {
    errors.push("self-test: ADR-069 gate failed to reject brand path in mock script");
  }
  const adrPosErrs = [];
  checkAdr069ScriptContent(
    "scripts/mock-ok.sh",
    "setup.sh",
    `#!/usr/bin/env bash\nCOS_URL="https://cai${"rnos"}-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh"\nDIR=/etc/edge-relay\n`,
    adrPosErrs,
  );
  if (adrPosErrs.length > 0) {
    errors.push(`self-test: ADR-069 gate falsely rejected neutral script with official URL: ${adrPosErrs.join("; ")}`);
  }
}

function main() {
  const selfTest = process.argv.includes("--self-test");
  const allowUnsignedPending = process.argv.includes("--allow-unsigned-pending");
  const errors = [];
  const pendingSigs = [];
  const seenInnerSigSet = new Set();
  const trustedKeys = loadTrustedKeys();

  // 0. Ensure removed non-compliant files do not exist
  for (const rel of FORBIDDEN_REPO_FILES) {
    if (existsSync(join(ROOT, rel))) {
      errors.push(`Forbidden removed artifact still exists on disk: ${rel}`);
    }
  }

  // 1. Verify registry.json & registry.json.sig
  const regPath = join(ROOT, "registry.json");
  const regSig = verifySignedFile(
    "registry.json",
    "registry.json.sig",
    trustedKeys,
    errors,
    pendingSigs,
    allowUnsignedPending,
  );
  const regBuf = regSig ? regSig.dataBuf : existsSync(regPath) ? readFileSync(regPath) : null;
  const regCount = regBuf ? validateRegistryJson(regBuf, errors) : 0;

  // 2. Verify core-plugins/manifest.json & manifest.json.sig
  const cpPath = join(ROOT, "core-plugins/manifest.json");
  const cpSig = verifySignedFile(
    "core-plugins/manifest.json",
    "core-plugins/manifest.json.sig",
    trustedKeys,
    errors,
    pendingSigs,
    allowUnsignedPending,
  );
  const cpBuf = cpSig ? cpSig.dataBuf : existsSync(cpPath) ? readFileSync(cpPath) : null;
  const cpCount = cpBuf
    ? validateCorePluginsManifest(
        "core-plugins/manifest.json",
        cpBuf,
        trustedKeys,
        errors,
        pendingSigs,
        allowUnsignedPending,
        seenInnerSigSet,
      )
    : 0;

  // 3. Also verify core-plugins/feed.json & feed.json.sig if present
  let feedChecked = false;
  const feedPath = join(ROOT, "core-plugins/feed.json");
  if (existsSync(feedPath)) {
    const feedSig = verifySignedFile(
      "core-plugins/feed.json",
      "core-plugins/feed.json.sig",
      trustedKeys,
      errors,
      pendingSigs,
      allowUnsignedPending,
    );
    const feedBuf = feedSig ? feedSig.dataBuf : readFileSync(feedPath);
    validateCorePluginsManifest(
      "core-plugins/feed.json",
      feedBuf,
      trustedKeys,
      errors,
      pendingSigs,
      allowUnsignedPending,
      seenInnerSigSet,
    );
    feedChecked = true;
  }

  // 4. Verify rules/rules.json & rules/rules.json.sig if present
  let rulesChecked = false;
  let rulesCount = 0;
  let rulesSig = null;
  const rulesPath = join(ROOT, "rules/rules.json");
  if (existsSync(rulesPath)) {
    rulesSig = verifySignedFile(
      "rules/rules.json",
      "rules/rules.json.sig",
      trustedKeys,
      errors,
      pendingSigs,
      allowUnsignedPending,
    );
    const rulesBuf = rulesSig ? rulesSig.dataBuf : readFileSync(rulesPath);
    rulesCount = validateRulesJson("rules/rules.json", rulesBuf, errors);
    rulesChecked = true;
  }

  // 5. Validate roaming/public-relays.json (strict CN-only) & optional .sig
  let publicRelayChecked = false;
  let publicRelayCount = 0;
  let publicRelaySig = null;
  const publicRelayPath = join(ROOT, "roaming/public-relays.json");
  const publicRelaySigPath = join(ROOT, "roaming/public-relays.json.sig");
  if (existsSync(publicRelayPath)) {
    if (existsSync(publicRelaySigPath)) {
      publicRelaySig = verifySignedFile(
        "roaming/public-relays.json",
        "roaming/public-relays.json.sig",
        trustedKeys,
        errors,
        pendingSigs,
        allowUnsignedPending,
      );
    }
    const prBuf = publicRelaySig ? publicRelaySig.dataBuf : readFileSync(publicRelayPath);
    publicRelayCount = validatePublicRelaysManifest("roaming/public-relays.json", prBuf, errors);
    publicRelayChecked = true;
  }

  // 6. Validate sdk/manifest.schema.json parses as valid JSON if present
  const sdkSchemaPath = join(ROOT, "sdk/manifest.schema.json");
  if (existsSync(sdkSchemaPath)) {
    try {
      JSON.parse(readFileSync(sdkSchemaPath, "utf8"));
    } catch (err) {
      errors.push(`sdk/manifest.schema.json: invalid JSON (${err.message})`);
    }
  }

  // 7. Pure-white v2 compliance scan across ALL repository text files AND ALL *.tar.gz archives
  const scanStats = runPureWhiteScan(errors);

  // 8. ADR-069 debranding, LF purity, and embedded SHA-256 parity gate for scripts/*.sh
  const shScriptsChecked = validateShellScriptsAdr069(errors);

  // 9. Optional tamper & pure-white negative self-test
  if (selfTest) {
    runSelfTests(
      trustedKeys,
      [
        ["registry.json", regSig],
        ["core-plugins/manifest.json", cpSig],
        ["rules/rules.json", rulesSig],
        ["roaming/public-relays.json", publicRelaySig],
      ],
      errors,
    );
  }

  if (errors.length > 0) {
    console.error(`[validate-registry] FAIL (${errors.length} issue(s)):`);
    for (const e of errors) {
      console.error(`  - ${e}`);
    }
    process.exit(1);
  }

  if (allowUnsignedPending && pendingSigs.length > 0) {
    console.warn(`[validate-registry] WARN: --allow-unsigned-pending enabled; ${pendingSigs.length} signature(s) awaiting mobile offline cold-signing:`);
    for (const p of pendingSigs) {
      console.warn(`  * ${p.sigRelPath}  (target=${p.dataRelPath}, sha256=${p.sha256})`);
    }
  }

  const fpShort = regSig && regSig.matchedFingerprint ? regSig.matchedFingerprint.slice(0, 16) : "pending";
  console.log(
    `[validate-registry] PASS: registry.json (${regCount} plugins, sig=${fpShort}), ` +
      `core-plugins/manifest.json (${cpCount} plugins, tarballs OK${feedChecked ? ", feed.json OK" : ""}), ` +
      `${rulesChecked ? `rules/rules.json (${rulesCount} rules OK), ` : ""}` +
      `${publicRelayChecked ? `roaming/public-relays.json (${publicRelayCount} CN-only relays${publicRelaySig ? ", sig OK" : ""}), ` : ""}` +
      `scripts=${shScriptsChecked} (ADR-069 & SHA-256 OK), ` +
      `pure-white scan=${scanStats.textCount} text file(s) + ${scanStats.tarballCount} tarball(s) (${scanStats.tarballMembers} member(s)), 0 violations` +
      `${selfTest ? ", self-test OK" : ""}.`,
  );
}

main();
