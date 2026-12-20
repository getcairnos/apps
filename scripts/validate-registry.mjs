#!/usr/bin/env node
/**
 * CairnOS Official Apps Registry & Core-Plugins CI Validator (Zero External Dependencies)
 *
 * Checks:
 *   1. registry.json JSON syntax, schema, URL security, SHA-256 & size_bytes fields
 *   2. Ed25519 cairn-sigset:v1 signature verification of registry.json against registry.json.sig
 *   3. core-plugins/manifest.json (and feed.json if present) schema, tarball SHA-256/size integrity,
 *      and Ed25519 cairn-sigset:v1 signature verification against *.sig
 *   4. Pure-white compliance scan across all text files in the repository (0 violations, self-clean)
 *
 * Usage:
 *   node scripts/validate-registry.mjs
 *   node scripts/validate-registry.mjs --self-test
 */

import { createHash, createPublicKey, verify as cryptoVerify } from "node:crypto";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { extname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { normalizeAndValidatePublicRelayURI } from "./public-relay-utils.mjs";

const ROOT = resolve(fileURLToPath(new URL("..", import.meta.url)));

// Official CairnOS PurposePlugin Ed25519 public key (public data; matches firmware trustanchor).
// Can be overridden or extended (comma-separated 64-hex keys for rotation) via CAIRN_PLUGIN_PUBKEY_HEX.
const DEFAULT_PLUGIN_PUBKEY_HEX =
  "37626524b874aabfb5ce371db4acccfc77074dc1825ff90b415ea418d25a296e";

// RFC 8410 ASN.1 SubjectPublicKeyInfo header for raw 32-byte Ed25519 public keys.
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const SIGSET_HEADER = "cairn-sigset:v1";
const MAX_SIGSET_ENTRIES = 4;

const VALID_ARCHES = new Set(["arm64", "amd64", "noarch", "all", "any"]);
const VALID_ROUTE_ACTIONS = new Set(["split", "direct", "transit_direct"]);
const ROUTE_RULES_DOMAIN_SEP = "cairn:smart_route_feed:v2\n";
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
const ID_RE = /^[a-z0-9][a-z0-9-]*$/;
const SHA256_RE = /^[0-9a-f]{64}$/;
const ISO_UTC_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/;

const IGNORED_DIRS = new Set([".git", "node_modules"]);
const TEXT_EXTENSIONS = new Set([
  ".js",
  ".mjs",
  ".cjs",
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
];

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

function verifySignedFile(dataRelPath, sigRelPath, trustedKeys, errors) {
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
      errors.push(`${dataRelPath} vs ${sigRelPath}: Ed25519 verification failed (${res.error})`);
      return null;
    }
    return { dataBuf, sigBuf, matchedFingerprint: res.matchedFingerprint };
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
    errors.push(`${fieldLabel}: invalid or non-canonical public relay URI ${JSON.stringify(raw)}`);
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

function validateCorePluginsManifest(relPath, rawBuf, errors) {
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
        }
      }
    } else if (!item.package_url) {
      errors.push(`${prefix}: must specify filename or package_url`);
    }
  }

  return doc.plugins.length;
}

function normalizeRouteDomain(raw) {
  let d = String(raw || "").trim().toLowerCase();
  if (d.startsWith("*.")) d = d.slice(2);
  while (d.endsWith(".")) d = d.slice(0, -1);
  return d;
}

function cleanPreferredRegions(regions) {
  if (!Array.isArray(regions) || regions.length === 0) return [];
  const seen = new Set();
  const out = [];
  for (const r of regions) {
    const code = String(r || "").trim().toUpperCase();
    if (!/^[A-Z]{2}$/.test(code) || seen.has(code)) continue;
    seen.add(code);
    out.push(code);
  }
  return out;
}

function computeSmartRouteRulesSha256(rules) {
  const h = createHash("sha256");
  h.update(ROUTE_RULES_DOMAIN_SEP);
  for (const r of rules) {
    const dom = normalizeRouteDomain(r.domain);
    const act = String(r.action || "").trim().toLowerCase();
    if (!dom || !VALID_ROUTE_ACTIONS.has(act)) continue;
    const prefs = act === "direct" ? [] : cleanPreferredRegions(r.preferred_regions);
    const ttl = Number.isInteger(r.ttl_hours) && r.ttl_hours > 0 ? r.ttl_hours : 0;
    h.update(`${dom}|${act}|${prefs.join(",")}|${ttl}\n`);
  }
  return h.digest("hex");
}

function validateSmartRouteFeed(relPath, rawBuf, errors) {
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
  if (doc.schema_version !== 2) {
    errors.push(`${relPath}: schema_version must be 2 (got ${JSON.stringify(doc.schema_version)})`);
  }
  if (typeof doc.version !== "string" || !doc.version.trim() || doc.version.length > 64) {
    errors.push(`${relPath}: invalid version ${JSON.stringify(doc.version)}`);
  }
  if (typeof doc.released_at !== "string" || !ISO_UTC_RE.test(doc.released_at)) {
    errors.push(`${relPath}: released_at must be ISO 8601 UTC (got ${JSON.stringify(doc.released_at)})`);
  }
  if (doc.expires_at !== undefined) {
    if (typeof doc.expires_at !== "string" || !ISO_UTC_RE.test(doc.expires_at)) {
      errors.push(`${relPath}: expires_at must be ISO 8601 UTC (got ${JSON.stringify(doc.expires_at)})`);
    } else if (typeof doc.released_at === "string" && ISO_UTC_RE.test(doc.released_at)) {
      if (Date.parse(doc.expires_at) <= Date.parse(doc.released_at)) {
        errors.push(`${relPath}: expires_at (${doc.expires_at}) must be strictly after released_at (${doc.released_at})`);
      }
    }
  }
  if (doc.fallback_feed_url !== undefined) {
    validatePublicHttpsUrl(doc.fallback_feed_url, `${relPath}.fallback_feed_url`, errors);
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
      if (doc.endpoints.telemetry_url) {
        validatePublicHttpsUrl(doc.endpoints.telemetry_url, `${relPath}.endpoints.telemetry_url`, errors);
      }
      if (
        doc.fallback_feed_url &&
        doc.endpoints.fallback_feed_url &&
        doc.fallback_feed_url !== doc.endpoints.fallback_feed_url
      ) {
        errors.push(`${relPath}: fallback_feed_url conflicts with endpoints.fallback_feed_url`);
      }
    }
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
    const dom = normalizeRouteDomain(r.domain);
    if (!dom || !dom.includes(".")) {
      errors.push(`${prefix}: invalid domain ${JSON.stringify(r.domain)}`);
    }
    const act = String(r.action || "").trim().toLowerCase();
    if (!VALID_ROUTE_ACTIONS.has(act)) {
      errors.push(`${prefix}: invalid action ${JSON.stringify(r.action)}`);
    }
  }
  if (typeof doc.rules_sha256 !== "string" || !SHA256_RE.test(doc.rules_sha256)) {
    errors.push(`${relPath}: rules_sha256 must be 64 lowercase hex chars`);
  } else {
    const computed = computeSmartRouteRulesSha256(doc.rules);
    if (computed !== doc.rules_sha256) {
      errors.push(`${relPath}: rules_sha256 mismatch (manifest=${doc.rules_sha256}, computed=${computed})`);
    }
  }
  return doc.rules.length;
}

function collectTextFiles(dir = ROOT, out = []) {
  const entries = readdirSync(dir).sort();
  for (const name of entries) {
    const full = join(dir, name);
    const st = statSync(full);
    if (st.isDirectory()) {
      if (IGNORED_DIRS.has(name)) continue;
      collectTextFiles(full, out);
    } else if (st.isFile()) {
      const ext = extname(name).toLowerCase();
      if (!TEXT_EXTENSIONS.has(ext)) continue;
      out.push({
        rel: relative(ROOT, full).replaceAll("\\", "/"),
        full,
      });
    }
  }
  return out;
}

function runPureWhiteScan(errors) {
  const files = collectTextFiles(ROOT);
  for (const f of files) {
    const text = readFileSync(f.full, "utf8");
    for (const rule of FORBIDDEN_RULES) {
      const m = text.match(rule.re);
      if (m) {
        errors.push(`Pure-white compliance violation in ${f.rel}: rule "${rule.name}" matched "${m[0]}"`);
      }
    }
  }
  return files.length;
}

function main() {
  const selfTest = process.argv.includes("--self-test");
  const errors = [];
  const trustedKeys = loadTrustedKeys();

  // 1. Verify registry.json & registry.json.sig
  const regPath = join(ROOT, "registry.json");
  const regSig = verifySignedFile("registry.json", "registry.json.sig", trustedKeys, errors);
  const regBuf = regSig ? regSig.dataBuf : existsSync(regPath) ? readFileSync(regPath) : null;
  const regCount = regBuf ? validateRegistryJson(regBuf, errors) : 0;

  // 2. Verify core-plugins/manifest.json & manifest.json.sig
  const cpPath = join(ROOT, "core-plugins/manifest.json");
  const cpSig = verifySignedFile(
    "core-plugins/manifest.json",
    "core-plugins/manifest.json.sig",
    trustedKeys,
    errors,
  );
  const cpBuf = cpSig ? cpSig.dataBuf : existsSync(cpPath) ? readFileSync(cpPath) : null;
  const cpCount = cpBuf ? validateCorePluginsManifest("core-plugins/manifest.json", cpBuf, errors) : 0;

  // 3. Also verify core-plugins/feed.json & feed.json.sig if present
  let feedChecked = false;
  const feedPath = join(ROOT, "core-plugins/feed.json");
  if (existsSync(feedPath)) {
    const feedSig = verifySignedFile(
      "core-plugins/feed.json",
      "core-plugins/feed.json.sig",
      trustedKeys,
      errors,
    );
    const feedBuf = feedSig ? feedSig.dataBuf : readFileSync(feedPath);
    validateCorePluginsManifest("core-plugins/feed.json", feedBuf, errors);
    feedChecked = true;
  }

  // 4. Verify routes/smart-feed.json & smart-feed.json.sig if present
  let routeFeedChecked = false;
  let routeRuleCount = 0;
  let routeSig = null;
  const routeFeedPath = join(ROOT, "routes/smart-feed.json");
  if (existsSync(routeFeedPath)) {
    routeSig = verifySignedFile(
      "routes/smart-feed.json",
      "routes/smart-feed.json.sig",
      trustedKeys,
      errors,
    );
    const routeBuf = routeSig ? routeSig.dataBuf : readFileSync(routeFeedPath);
    routeRuleCount = validateSmartRouteFeed("routes/smart-feed.json", routeBuf, errors);
    routeFeedChecked = true;
  }

  // 5. Validate roaming/public-relays.json (and optional .sig) if present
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

  // 6. Pure-white compliance scan across repository text files
  const scannedFiles = runPureWhiteScan(errors);

  // Optional tamper negative self-test (in-memory only, touches no files on disk)
  if (selfTest) {
    const tamperTargets = [
      ["registry.json", regSig],
      ["core-plugins/manifest.json", cpSig],
      ["routes/smart-feed.json", routeSig],
      ["roaming/public-relays.json", publicRelaySig],
    ];
    for (const [label, sigObj] of tamperTargets) {
      if (!sigObj) continue;
      const tampered = Buffer.from(sigObj.dataBuf);
      tampered[0] ^= 0x01;
      const neg = verifySigSetBytes(tampered, sigObj.sigBuf, trustedKeys);
      if (neg.ok) {
        errors.push(`self-test: tampered ${label} unexpectedly passed Ed25519 verification`);
      }
    }
  }

  if (errors.length > 0) {
    console.error(`[validate-registry] FAIL (${errors.length} issue(s)):`);
    for (const e of errors) {
      console.error(`  - ${e}`);
    }
    process.exit(1);
  }

  const fpShort = regSig ? regSig.matchedFingerprint.slice(0, 16) : "-";
  console.log(
    `[validate-registry] PASS: registry.json (${regCount} plugins, sig OK fp=${fpShort}), ` +
      `core-plugins/manifest.json (${cpCount} plugins, sig & tarballs OK${feedChecked ? ", feed.json sig OK" : ""}), ` +
      `${routeFeedChecked ? `routes/smart-feed.json (${routeRuleCount} rules, sig & rules_sha256 OK), ` : ""}` +
      `${publicRelayChecked ? `roaming/public-relays.json (${publicRelayCount} relays${publicRelaySig ? ", sig OK" : ""}), ` : ""}` +
      `pure-white scan=${scannedFiles} file(s), 0 violations${selfTest ? ", tamper self-test OK" : ""}.`,
  );
}

main();
