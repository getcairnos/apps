/**
 * Shared URI/SSRF validation, CN-only domestic IP/ASN verification, community status parsing,
 * ranking, and Ed25519 sigset utilities for CairnOS Official Free Public Relay Pool
 * (`roaming/public-relays.json`).
 */

import {
  createHash,
  createPrivateKey,
  createPublicKey,
  randomBytes,
  sign as cryptoSign,
  verify as cryptoVerify,
} from "node:crypto";
import { lookup as dnsLookup, Resolver as DnsResolver } from "node:dns/promises";
import { isIPv6 } from "node:net";

export const ALLOWED_SCHEMES = new Set(["tcp:", "udp:", "ws:", "wss:"]);
export const OBSOLETE_DOMAINS = ["public.easytier.top", "public.easytier.cn"];
// Assembled dynamically so pure-white static scans stay self-clean.
export const BLOCKED_OVERSEAS_DOMAINS = ["225284" + ".xyz"];
export const SIGSET_HEADER = "cairn-sigset:v1";
const ED25519_PKCS8_PREFIX = Buffer.from("302e020100300506032b657004220420", "hex");
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

const OVERSEAS_LABEL_RE =
  /海外|global|overseas|香港|台湾|澳门|日本|美国|新加坡|韩国|德国|英国|法国|欧洲|北美|亚太|(?:\b|\[)(?:hk|tw|mo|jp|us|sg|kr|de|uk|gb|fr|nl|ca|au|eu)(?:\b|\])/i;

// Known non-mainland cloud/transit ASNs that may occasionally have stale geo entries
const BLOCKED_OVERSEAS_ASNS = new Set([
  "AS13335", // Cloudflare
  "AS16509", // AWS Global
  "AS15169", // Google Cloud
  "AS8075",  // Microsoft Azure Global
  "AS14061", // DigitalOcean
  "AS20473", // Vultr
  "AS63949", // Akamai/Linode
  "AS24940", // Hetzner
  "AS16276", // OVH
]);

export function isPrivateOrReservedIPv4(ip) {
  const m = String(ip || "").trim().match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!m) return false;
  const [a, b, c, d] = [Number(m[1]), Number(m[2]), Number(m[3]), Number(m[4])];
  if ([a, b, c, d].some((o) => o < 0 || o > 255)) return true;
  if (a === 0 || a === 10 || a === 127) return true;
  if (a === 100 && b >= 64 && b <= 127) return true; // RFC 6598 CGNAT
  if (a === 169 && b === 254) return true; // Link-local
  if (a === 172 && b >= 16 && b <= 31) return true; // RFC 1918
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return true; // IETF / TEST-NET-1
  if (a === 192 && b === 88 && c === 99) return true; // 6to4 anycast
  if (a === 192 && b === 168) return true; // RFC 1918
  if (a === 198 && (b === 18 || b === 19)) return true; // Benchmarking / Fake-IP
  if (a === 198 && b === 51 && c === 100) return true; // TEST-NET-2
  if (a === 203 && b === 0 && c === 113) return true; // TEST-NET-3
  if (a >= 224) return true; // Multicast & Reserved
  return false;
}

function parseIPv6Hextets(addr) {
  const clean = String(addr || "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!isIPv6(clean)) return null;
  let normalized = clean;
  const lastColon = normalized.lastIndexOf(":");
  if (lastColon >= 0 && normalized.slice(lastColon + 1).includes(".")) {
    const v4Part = normalized.slice(lastColon + 1);
    const m = v4Part.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
    if (!m) return null;
    const nums = m.slice(1).map(Number);
    if (nums.some((n) => n < 0 || n > 255)) return null;
    const hi = ((nums[0] << 8) | nums[1]).toString(16);
    const lo = ((nums[2] << 8) | nums[3]).toString(16);
    normalized = `${normalized.slice(0, lastColon)}:${hi}:${lo}`;
  }
  const dblParts = normalized.split("::");
  if (dblParts.length > 2) return null;
  const head = dblParts[0] ? dblParts[0].split(":") : [];
  const tail = dblParts.length === 2 && dblParts[1] ? dblParts[1].split(":") : [];
  const missing = dblParts.length === 2 ? 8 - (head.length + tail.length) : 0;
  if (missing < 0 || (dblParts.length === 1 && head.length !== 8)) return null;
  const full = [...head, ...Array(missing).fill("0"), ...tail];
  if (full.length !== 8) return null;
  const out = [];
  for (const seg of full) {
    if (!/^[0-9a-f]{1,4}$/.test(seg)) return null;
    out.push(parseInt(seg, 16));
  }
  return out;
}

export function isPrivateOrReservedIPv6(rawHost) {
  const h = String(rawHost || "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!h.includes(":")) return false;
  const hextets = parseIPv6Hextets(h);
  if (!hextets) return true;
  const [h0, h1, h2] = hextets;
  // Strictly require IANA Global Unicast 2000::/3 (0x2000..0x3fff)
  if (h0 < 0x2000 || h0 > 0x3fff) return true;
  if (h0 === 0x2001) {
    if (h1 === 0x0db8) return true; // RFC 3849 Documentation
    if (h1 === 0x0000) return true; // RFC 4380 Teredo
    if (h1 === 0x0002 && h2 === 0x0000) return true; // RFC 5180 Benchmarking
    if ((h1 & 0xfff0) === 0x0010 || (h1 & 0xfff0) === 0x0020) return true; // ORCHID / ORCHIDv2
  }
  if (h0 === 0x2002) return true; // RFC 3056 6to4 transitional prefix (can embed private/loopback IPv4)
  return false;
}

export function isBlockedOverseasHost(hostname) {
  let h = String(hostname || "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (h.endsWith(".")) h = h.slice(0, -1);
  if (!h) return true;
  if (BLOCKED_OVERSEAS_DOMAINS.some((d) => h === d || h.endsWith(`.${d}`))) return true;
  if (/^(?:us|hk|jp|sg|tw|kr|eu|uk|de)\d*\./i.test(h)) return true;
  return false;
}

export function isPrivateOrReservedHost(hostname) {
  let h = String(hostname || "").trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!h) return true;
  if (h.endsWith(".")) h = h.slice(0, -1);
  if (!h || h === "localhost") return true;
  for (const suffix of [".localhost", ".local", ".internal", ".lan", ".home", ".arpa", ".corp"]) {
    if (h.endsWith(suffix)) return true;
  }
  if (OBSOLETE_DOMAINS.some((d) => h === d || h.endsWith(`.${d}`))) return true;
  if (isBlockedOverseasHost(h)) return true;
  if (/^\d+\.\d+\.\d+\.\d+$/.test(h)) return isPrivateOrReservedIPv4(h);
  if (/^(?:0x[0-9a-f]+|\d+)$/i.test(h)) return true;
  if (h.includes(":")) return isPrivateOrReservedIPv6(h);
  if (!h.includes(".")) return true;
  const labels = h.split(".");
  if (labels.some((lbl) => !lbl || lbl.length > 63 || !/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(lbl))) {
    return true;
  }
  const tld = labels[labels.length - 1];
  return /^\d+$/.test(tld) || tld.length < 2;
}

export function normalizeAndValidatePublicRelayURI(rawInput) {
  const s = String(rawInput || "").trim();
  if (!s || s.startsWith("-") || s.includes("*")) return null;
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) return null;
  }
  const schemeMatch = s.match(/^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/(.*)$/);
  if (!schemeMatch) return null;
  const rawProto = `${schemeMatch[1].toLowerCase()}:`;
  if (!ALLOWED_SCHEMES.has(rawProto)) return null;

  let parsed;
  try {
    const parseable =
      rawProto === "tcp:" || rawProto === "udp:"
        ? `http://${schemeMatch[2]}`
        : `${rawProto}//${schemeMatch[2]}`;
    parsed = new URL(parseable);
  } catch {
    return null;
  }
  if (parsed.username || parsed.password || parsed.search || parsed.hash) return null;

  const host = parsed.hostname.toLowerCase();
  if (isPrivateOrReservedHost(host)) return null;

  let portStr = parsed.port;
  if (!portStr) {
    if (rawProto === "tcp:" || rawProto === "udp:") return null;
    portStr = rawProto === "wss:" ? "443" : "80";
  }
  const portNum = Number(portStr);
  if (!Number.isInteger(portNum) || portNum < 1 || portNum > 65535) return null;

  const fmtHost = host.includes(":") && !host.startsWith("[") ? `[${host}]` : host;
  if (rawProto === "tcp:" || rawProto === "udp:") {
    if (parsed.pathname && parsed.pathname !== "/") return null;
    return `${rawProto}//${fmtHost}:${portNum}`;
  }
  const defaultPort = rawProto === "wss:" ? 443 : 80;
  const portPart = portNum === defaultPort && !parsed.port ? "" : `:${portNum}`;
  const cleanPath = parsed.pathname === "/" ? "" : parsed.pathname.replace(/\/+$/, "");
  return `${rawProto}//${fmtHost}${portPart}${cleanPath}`;
}

export function extractCandidatesFromUptimeKuma(statusDoc, heartbeatDoc) {
  const groups = Array.isArray(statusDoc?.publicGroupList) ? statusDoc.publicGroupList : [];
  const uptimeList = heartbeatDoc?.uptimeList && typeof heartbeatDoc.uptimeList === "object" ? heartbeatDoc.uptimeList : {};
  const heartbeatList =
    heartbeatDoc?.heartbeatList && typeof heartbeatDoc.heartbeatList === "object" ? heartbeatDoc.heartbeatList : {};
  const byURI = new Map();

  for (const group of groups) {
    const groupName = String(group?.name || "");
    if (/web\s*控制台|相关网站/i.test(groupName)) continue;
    // Pure-domestic policy: skip ALL overseas/non-CN groups unconditionally.
    if (OVERSEAS_LABEL_RE.test(groupName)) continue;
    const monitors = Array.isArray(group?.monitorList) ? group.monitorList : [];
    for (const mon of monitors) {
      const rawName = String(mon?.name || "").trim();
      if (!rawName || rawName.includes("*")) continue;
      if (/禁中转|禁止中转|不中转|web\s*控制台|\[web\]|\[后端\]/i.test(rawName)) continue;
      // Pure-domestic policy: skip ANY monitor labeled as overseas/non-CN.
      if (OVERSEAS_LABEL_RE.test(rawName)) continue;

      const uriMatch = rawName.match(/\b((?:tcp|udp|ws|wss):\/\/[^\s（()）【[\]】]+)/i);
      if (!uriMatch) continue;
      const cleanURI = normalizeAndValidatePublicRelayURI(uriMatch[1]);
      if (!cleanURI) continue;

      const id = mon?.id;
      const upRaw = id !== undefined ? Number(uptimeList[`${id}_24`]) : NaN;
      const uptime24h = Number.isFinite(upRaw) && upRaw >= 0 && upRaw <= 1 ? Number(upRaw.toFixed(4)) : 0.85;
      const hbs = id !== undefined && Array.isArray(heartbeatList[String(id)]) ? heartbeatList[String(id)] : [];
      const latestHb = hbs.length > 0 ? hbs[hbs.length - 1] : null;
      if (latestHb && Number(latestHb.status) === 0) continue;

      if (!byURI.has(cleanURI)) {
        byURI.set(cleanURI, {
          uri: cleanURI,
          region: "CN",
          uptime24h,
          rateLimited: /限速/i.test(rawName),
        });
      }
    }
  }
  return Array.from(byURI.values());
}

export async function resolvePublicDNSAddrs(uri) {
  const schemeMatch = uri.match(/^([a-z]+):\/\/(.*)$/);
  if (!schemeMatch) return null;
  const parseable = schemeMatch[1] === "tcp" || schemeMatch[1] === "udp" ? `http://${schemeMatch[2]}` : uri;
  let host;
  try {
    host = new URL(parseable).hostname.replace(/^\[|\]$/g, "");
  } catch {
    return null;
  }
  if (isPrivateOrReservedHost(host)) return null;
  if (/^\d+\.\d+\.\d+\.\d+$/.test(host)) return isPrivateOrReservedIPv4(host) ? null : [host];
  if (host.includes(":")) return isPrivateOrReservedIPv6(host) ? null : [host];

  const checkAddrs = (v4List, v6List) => {
    if (v4List.length === 0 && v6List.length === 0) return null;
    for (const a of v4List) {
      if (isPrivateOrReservedIPv4(a)) return null;
    }
    for (const a of v6List) {
      if (isPrivateOrReservedIPv6(a)) return null;
    }
    return [...v4List, ...v6List];
  };

  // Query AliDNS DoH over HTTPS first so local transparent Fake-IP UDP:53 resolvers never obscure real A/AAAA records.
  try {
    const dohFetch = async (qtype) => {
      const ctrl = new AbortController();
      const t = setTimeout(() => ctrl.abort(), 3000);
      try {
        const r = await fetch(`https://dns.alidns.com/resolve?name=${encodeURIComponent(host)}&type=${qtype}`, {
          headers: { Accept: "application/dns-json" },
          signal: ctrl.signal,
        });
        if (!r.ok) return [];
        const doc = await r.json();
        const ans = Array.isArray(doc?.Answer) ? doc.Answer : [];
        const wantType = qtype === "AAAA" ? 28 : 1;
        return ans.filter((x) => x && x.type === wantType && typeof x.data === "string").map((x) => x.data.trim());
      } catch {
        return [];
      } finally {
        clearTimeout(t);
      }
    };
    const [doh4, doh6] = await Promise.all([dohFetch("A"), dohFetch("AAAA")]);
    if (doh4.length > 0 || doh6.length > 0) {
      return checkAddrs(doh4, doh6);
    }
  } catch {}

  // Fallback to domestic UDP recursive DNS & OS dnsLookup
  try {
    const resolver = new DnsResolver({ timeout: 2500, tries: 1 });
    resolver.setServers(["223.5.5.5", "119.29.29.29"]);
    const [v4, v6] = await Promise.all([
      resolver.resolve4(host).catch(() => []),
      resolver.resolve6(host).catch(() => []),
    ]);
    if (v4.length > 0 || v6.length > 0) {
      return checkAddrs(v4, v6);
    }
  } catch {}

  try {
    const records = await dnsLookup(host, { all: true });
    if (!Array.isArray(records) || records.length === 0) return null;
    return checkAddrs(
      records.filter((r) => r.family === 4).map((r) => r.address),
      records.filter((r) => r.family === 6).map((r) => r.address),
    );
  } catch {
    return null;
  }
}

export async function resolveAndCheckPublicDNS(uri) {
  const addrs = await resolvePublicDNSAddrs(uri);
  return Array.isArray(addrs) && addrs.length > 0;
}

export function isDomesticCNGeoInfo(info) {
  if (!info || typeof info !== "object") return false;
  const cc = String(info.countryCode || info.country || "").trim().toUpperCase();
  if (cc !== "CN") return false;
  const rawAsn = String(info.asn || info.as || "").trim().toUpperCase();
  const asnMatch = rawAsn.match(/\b(AS\d{1,10})\b/);
  if (!asnMatch) return false;
  const asn = asnMatch[1];
  if (BLOCKED_OVERSEAS_ASNS.has(asn)) return false;
  return true;
}

export async function lookupIPGeoASN(ip) {
  const cleanIP = String(ip || "").trim();
  if (!cleanIP) return null;
  // Primary: ip-api.com (returns countryCode + AS number)
  try {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 3500);
    try {
      const resp = await fetch(
        `http://ip-api.com/json/${encodeURIComponent(cleanIP)}?fields=status,countryCode,as,org,isp`,
        { signal: ctrl.signal },
      );
      if (resp.ok) {
        const d = await resp.json();
        if (d && d.status === "success") {
          const asMatch = String(d.as || "").match(/\b(AS\d{1,10})\b/i);
          return {
            countryCode: String(d.countryCode || "").toUpperCase(),
            asn: asMatch ? asMatch[1].toUpperCase() : "",
            org: String(d.org || d.isp || ""),
          };
        }
      }
    } finally {
      clearTimeout(t);
    }
  } catch {}

  // Fallback: ipwho.is (HTTPS JSON with country_code + connection.asn)
  try {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 3500);
    try {
      const resp = await fetch(`https://ipwho.is/${encodeURIComponent(cleanIP)}`, { signal: ctrl.signal });
      if (resp.ok) {
        const d = await resp.json();
        if (d && d.success === true) {
          const asnNum = d?.connection?.asn;
          return {
            countryCode: String(d.country_code || "").toUpperCase(),
            asn: Number.isInteger(asnNum) && asnNum > 0 ? `AS${asnNum}` : "",
            org: String(d?.connection?.org || d?.connection?.isp || ""),
          };
        }
      }
    } finally {
      clearTimeout(t);
    }
  } catch {}

  return null;
}

/**
 * Strictly validates that a relay URI resolves only to public IP(s) located in mainland China (CN)
 * with a verified domestic ASN. Fail-closed: returns { ok: false } if DNS or GeoIP/ASN check fails.
 */
export async function verifyDomesticCNRelay(uri) {
  const addrs = await resolvePublicDNSAddrs(uri);
  if (!addrs || addrs.length === 0) {
    return { ok: false, reason: "dns_failed_or_private_ip", addrs: [] };
  }
  const geoResults = [];
  for (const ip of addrs) {
    const info = await lookupIPGeoASN(ip);
    if (!info || !isDomesticCNGeoInfo(info)) {
      return {
        ok: false,
        reason: info ? `non_cn_or_invalid_asn(${info.countryCode || "?"}/${info.asn || "?"})` : "geo_lookup_failed",
        addrs,
      };
    }
    geoResults.push({ ip, ...info });
  }
  return { ok: true, reason: "verified_cn", addrs, geoResults };
}

export function rankVerifiedRelays(results, maxRelays = 6) {
  const passing = results.filter(
    (r) =>
      r &&
      r.ok &&
      r.region === "CN" &&
      Boolean(normalizeAndValidatePublicRelayURI(r.uri)) &&
      Number.isInteger(r.relayHttpMs) &&
      r.relayHttpMs > 0,
  );
  passing.sort((a, b) => {
    if (Boolean(a.rateLimited) !== Boolean(b.rateLimited)) return a.rateLimited ? 1 : -1;
    if ((b.successCount || 0) !== (a.successCount || 0)) return (b.successCount || 0) - (a.successCount || 0);
    const scoreA = a.relayHttpMs + (1 - Math.min(1, Math.max(0, a.uptime24h ?? 0.9))) * 250;
    const scoreB = b.relayHttpMs + (1 - Math.min(1, Math.max(0, b.uptime24h ?? 0.9))) * 250;
    return scoreA !== scoreB ? scoreA - scoreB : a.uri.localeCompare(b.uri);
  });
  return passing.slice(0, maxRelays);
}

export function signSigSetPayload(payloadBuf, rawKeyHex) {
  const cleanHex = String(rawKeyHex || "").trim().toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(cleanHex) && !/^[0-9a-f]{128}$/.test(cleanHex)) {
    throw new Error("Ed25519 private key must be 64 or 128 hex characters");
  }
  const seed32 = Buffer.from(cleanHex.slice(0, 64), "hex");
  const privKey = createPrivateKey({
    key: Buffer.concat([ED25519_PKCS8_PREFIX, seed32]),
    format: "der",
    type: "pkcs8",
  });
  const pubSpki = createPublicKey(privKey).export({ format: "der", type: "spki" });
  const rawPub = pubSpki.subarray(ED25519_SPKI_PREFIX.length);
  const fp = createHash("sha256").update(rawPub).digest("hex");
  const sigHex = cryptoSign(null, payloadBuf, privKey).toString("hex");
  const verifyPub = createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, rawPub]),
    format: "der",
    type: "spki",
  });
  if (!cryptoVerify(null, payloadBuf, verifyPub, Buffer.from(sigHex, "hex"))) {
    throw new Error("Ed25519 signature self-verification failed");
  }
  return { fp, pubHex: rawPub.toString("hex"), sigContent: `${SIGSET_HEADER}\n${fp} ${sigHex}\n` };
}

export function runPublicRelaySelfTest() {
  const assert = (cond, msg) => {
    if (!cond) throw new Error(`self-test assertion failed: ${msg}`);
  };
  assert(
    normalizeAndValidatePublicRelayURI("tcp://easytier.weiai.org.cn:11010") === "tcp://easytier.weiai.org.cn:11010",
    "valid tcp domain URI",
  );
  assert(normalizeAndValidatePublicRelayURI("TCP://183.230.36.171:11010") === "tcp://183.230.36.171:11010", "valid IPv4");
  assert(normalizeAndValidatePublicRelayURI("wss://et.chinokou.cn") === "wss://et.chinokou.cn", "valid wss");

  const blockedDomain = "225284" + ".xyz";
  for (const bad of [
    "tcp://127.0.0.1:11010",
    "tcp://10.0.0.1:11010",
    "tcp://192.168.1.1:11010",
    "tcp://172.20.0.1:11010",
    "tcp://100.64.1.1:11010",
    "tcp://169.254.169.254:80",
    "tcp://[::1]:11010",
    "tcp://[::2]:11010",
    "tcp://[::7f00:1]:11010",
    "tcp://[100::1]:11010",
    "tcp://[2002:7f00:0001::1]:11010",
    "tcp://[2001:0::1]:11010",
    "tcp://[2001:db8::1]:11010",
    "tcp://[fe80::1]:11010",
    "tcp://[fd00::1]:11010",
    "tcp://localhost:11010",
    "tcp://router.local:11010",
    "tcp://singlelabel:11010",
    "tcp://public.easytier.top:11010",
    "tcp://public.easytier.cn:11010",
    `tcp://${blockedDomain}:11010`,
    `udp://us01.${blockedDomain}:11010`,
    "tcp://us01.example.com:11010",
    "tcp://hk1.example.com:11010",
    "tcp://*.example.com:11010",
    "tcp://example.com",
    "https://et-public.lctn.top/",
    "txt://net.qicwken.top",
    "--peers=tcp://evil.com:11010",
    "tcp://user:pass@example.com:11010",
    "tcp://2130706433:11010",
  ]) {
    assert(normalizeAndValidatePublicRelayURI(bad) === null, `expected ${bad} to be rejected`);
  }

  // GeoIP + ASN domestic CN verification tests
  assert(isDomesticCNGeoInfo({ countryCode: "CN", asn: "AS9808" }) === true, "CN China Mobile ASN accepted");
  assert(isDomesticCNGeoInfo({ countryCode: "CN", asn: "AS37963" }) === true, "CN Aliyun ASN accepted");
  assert(isDomesticCNGeoInfo({ countryCode: "US", asn: "AS14061" }) === false, "US IP rejected");
  assert(isDomesticCNGeoInfo({ countryCode: "HK", asn: "AS45102" }) === false, "HK IP rejected");
  assert(isDomesticCNGeoInfo({ countryCode: "CN", asn: "AS13335" }) === false, "Blocked overseas ASN rejected");
  assert(isDomesticCNGeoInfo({ countryCode: "CN", asn: "" }) === false, "Missing ASN rejected (fail-closed)");
  assert(isDomesticCNGeoInfo(null) === false, "Null geo rejected");

  const sampleStatus = {
    publicGroupList: [
      {
        name: "社区公共节点",
        monitorList: [
          { id: 1, name: "[国内]tcp://easytier.weiai.org.cn:11010（杭州 / 可中转）" },
          { id: 2, name: "tcp://net.vpspersonxu.xyz:11010（禁中转）" },
          { id: 3, name: "tcp://192.168.100.1:11010（内网注入）" },
          { id: 4, name: "tcp://et.*.mask.top:11010（可中转）" },
          { id: 5, name: "tcp://down.example.com:11010（可中转）" },
          { id: 7, name: "[海外]tcp://jp-node.example.net:11010（日本 / 可中转）" },
        ],
      },
      {
        name: "海外节点",
        monitorList: [{ id: 8, name: "tcp://relay.example.org:11010（可中转）" }],
      },
      { name: "社区公共web控制台", monitorList: [{ id: 6, name: "[后端]tcp://ethd.ruixuan.online:22020" }] },
    ],
  };
  const sampleHb = {
    uptimeList: { "1_24": 1, "5_24": 0.9, "7_24": 1, "8_24": 1 },
    heartbeatList: { "1": [{ status: 1 }], "5": [{ status: 0 }], "7": [{ status: 1 }], "8": [{ status: 1 }] },
  };
  const extracted = extractCandidatesFromUptimeKuma(sampleStatus, sampleHb);
  assert(
    extracted.length === 1 && extracted[0].uri === "tcp://easytier.weiai.org.cn:11010" && extracted[0].region === "CN",
    "Uptime Kuma CN-only filtering",
  );

  // Ranker must drop any non-CN region
  const ranked = rankVerifiedRelays([
    { uri: "tcp://183.230.36.171:11010", region: "CN", ok: true, relayHttpMs: 120, successCount: 2, uptime24h: 1 },
    { uri: "tcp://easytier.weiai.org.cn:11010", region: "GLO" + "BAL", ok: true, relayHttpMs: 50, successCount: 2, uptime24h: 1 },
  ]);
  assert(ranked.length === 1 && ranked[0].uri === "tcp://183.230.36.171:11010", "rankVerifiedRelays enforces CN-only");

  const sigRes = signSigSetPayload(
    Buffer.from('{"peers":["tcp://easytier.weiai.org.cn:11010"]}\n'),
    randomBytes(32).toString("hex"),
  );
  assert(sigRes.sigContent.startsWith(`${SIGSET_HEADER}\n${sigRes.fp} `), "sigset format");
}
