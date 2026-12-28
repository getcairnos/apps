#!/usr/bin/env node
/**
 * CairnOS Official Free Public Relay Pool Real-Forwarding Prober (Zero External Dependencies)
 *
 * Usage:
 *   node scripts/probe-public-relays.mjs --self-test
 *   node scripts/probe-public-relays.mjs [--core-bin /path/to/easytier-core] [--max-relays 6]
 */

import { spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { createServer as createHttpServer } from "node:http";
import { createServer as createNetServer } from "node:net";
import { arch as osArch, homedir, platform as osPlatform, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  extractCandidatesFromUptimeKuma,
  normalizeAndValidatePublicRelayURI,
  rankVerifiedRelays,
  runPublicRelaySelfTest,
  signSigSetPayload,
  verifyDomesticCNRelay,
} from "./public-relay-utils.mjs";

const ROOT = resolve(fileURLToPath(new URL("..", import.meta.url)));
const DEFAULT_OUT_FILE = join(ROOT, "roaming", "public-relays.json");
const EASYTIER_VERSION = "2.6.4";
const EASYTIER_ARCHIVE_SHA256 = {
  "easytier-linux-x86_64-v2.6.4.zip": "61b659eaedba658fa66fe47d17e1426cdd77e5d02fa15fed447bb4357c09dfd6",
  "easytier-linux-aarch64-v2.6.4.zip": "f533ec25a7ea714e09f645615012200278058525795cc3bb690ff011aec1a70f",
  "easytier-windows-x86_64-v2.6.4.zip": "27af91e270e554709b048bd32327fefd2dfce5062ae1e8701af7550c6f525f84",
};
const STATUS_PAGE_API = "https://info.qtet.cn/uptime/api/status-page/easytier";
const HEARTBEAT_API = "https://info.qtet.cn/uptime/api/status-page/heartbeat/easytier";
const DEFAULT_PLUGIN_PUBKEY_HEX =
  "37626524b874aabfb5ce371db4acccfc77074dc1825ff90b415ea418d25a296e";

// Pure-domestic mainland China (CN) seed relays ONLY. Overseas/non-CN relays are strictly forbidden.
const BUILTIN_SEED_CANDIDATES = [
  { uri: "tcp://easytier.weiai.org.cn:11010", region: "CN", uptime24h: 1.0, rateLimited: false },
  { uri: "tcp://183.230.36.171:11010", region: "CN", uptime24h: 0.9, rateLimited: false },
  { uri: "tcp://et1.fuis.top:11010", region: "CN", uptime24h: 0.95, rateLimited: false },
  { uri: "tcp://et-cn-02.kivotos.online:11010", region: "CN", uptime24h: 0.99, rateLimited: true },
];

async function fetchJsonWithTimeout(url, timeoutMs = 8000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const resp = await fetch(url, {
      method: "GET",
      headers: { Accept: "application/json", "User-Agent": "cairnos-relay-prober/1.0" },
      redirect: "error",
      signal: ctrl.signal,
    });
    if (!resp.ok) throw new Error(`HTTP ${resp.status} from ${url}`);
    return await resp.json();
  } finally {
    clearTimeout(timer);
  }
}

function getFreeLocalPort() {
  return new Promise((resolvePort, rejectPort) => {
    const srv = createNetServer();
    srv.unref();
    srv.on("error", rejectPort);
    srv.listen(0, "127.0.0.1", () => {
      const addr = srv.address();
      const port = typeof addr === "object" && addr ? addr.port : 0;
      srv.close((err) => (err ? rejectPort(err) : resolvePort(port)));
    });
  });
}

function findExtractedFile(dir, targetNames) {
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    const st = statSync(full);
    if (st.isDirectory()) {
      const sub = findExtractedFile(full, targetNames);
      if (sub) return sub;
    } else if (targetNames.has(entry)) {
      return full;
    }
  }
  return null;
}

async function ensureEasyTierCoreBinary(explicitPath) {
  const candExplicit = String(explicitPath || process.env.EASYTIER_CORE_BIN || "").trim();
  if (candExplicit) {
    if (!existsSync(candExplicit)) {
      throw new Error(`Specified easytier-core binary not found: ${candExplicit}`);
    }
    return candExplicit;
  }

  const binName = osPlatform() === "win32" ? "easytier-core.exe" : "easytier-core";
  const whichCmd = osPlatform() === "win32" ? "where" : "which";
  const found = spawnSync(whichCmd, [binName], { encoding: "utf8" });
  if (found.status === 0 && found.stdout.trim()) {
    const firstLine = found.stdout.trim().split(/\r?\n/)[0].trim();
    if (existsSync(firstLine)) return firstLine;
  }

  const plat = osPlatform();
  const cpu = osArch();
  let assetName = "";
  if (plat === "linux" && cpu === "x64") assetName = `easytier-linux-x86_64-v${EASYTIER_VERSION}.zip`;
  else if (plat === "linux" && cpu === "arm64") assetName = `easytier-linux-aarch64-v${EASYTIER_VERSION}.zip`;
  else if (plat === "win32" && cpu === "x64") assetName = `easytier-windows-x86_64-v${EASYTIER_VERSION}.zip`;
  else throw new Error(`Unsupported platform ${plat}/${cpu} for automatic EasyTier download`);

  const cacheDir = join(tmpdir(), `cairnos-et-${EASYTIER_VERSION}`);
  const cachedBin = join(cacheDir, binName);
  if (existsSync(cachedBin) && statSync(cachedBin).size > 4096) return cachedBin;

  mkdirSync(cacheDir, { recursive: true });
  const dlURL = `https://github.com/EasyTier/EasyTier/releases/download/v${EASYTIER_VERSION}/${assetName}`;
  const zipPath = join(cacheDir, assetName);

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 60000);
  let buf;
  try {
    const resp = await fetch(dlURL, { signal: ctrl.signal });
    if (!resp.ok) throw new Error(`Download failed (${resp.status}) from ${dlURL}`);
    buf = Buffer.from(await resp.arrayBuffer());
  } finally {
    clearTimeout(timer);
  }
  const expectedSha = EASYTIER_ARCHIVE_SHA256[assetName];
  const actualSha = createHash("sha256").update(buf).digest("hex");
  if (!expectedSha || actualSha !== expectedSha) {
    throw new Error(`SHA-256 mismatch for ${assetName}: expected ${expectedSha}, got ${actualSha}`);
  }
  writeFileSync(zipPath, buf);

  const extractDir = mkdtempSync(join(cacheDir, "extract-"));
  try {
    if (plat === "win32") {
      const ps = spawnSync(
        "powershell",
        ["-NoProfile", "-Command", `Expand-Archive -LiteralPath '${zipPath}' -DestinationPath '${extractDir}' -Force`],
        { encoding: "utf8" },
      );
      if (ps.status !== 0) throw new Error(`Expand-Archive failed: ${ps.stderr}`);
    } else {
      const uz = spawnSync("unzip", ["-oq", zipPath, "-d", extractDir], { encoding: "utf8" });
      if (uz.status !== 0) throw new Error(`unzip failed: ${uz.stderr}`);
    }
    const extracted = findExtractedFile(extractDir, new Set([binName]));
    if (!extracted) throw new Error(`Archive ${assetName} did not contain ${binName}`);
    renameSync(extracted, cachedBin);
    if (plat !== "win32") chmodSync(cachedBin, 0o755);
  } finally {
    rmSync(extractDir, { recursive: true, force: true });
  }
  return cachedBin;
}

function killChildSafe(child) {
  if (!child || child.killed) return Promise.resolve();
  return new Promise((done) => {
    const timer = setTimeout(() => {
      try {
        child.kill("SIGKILL");
      } catch {}
      done();
    }, 1500);
    child.once("exit", () => {
      clearTimeout(timer);
      done();
    });
    try {
      child.kill("SIGTERM");
    } catch {
      clearTimeout(timer);
      done();
    }
  });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function tryHttpGetNonce(port, expectedNonce, timeoutMs = 2200) {
  const started = performance.now();
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const resp = await fetch(`http://127.0.0.1:${port}/probe`, {
      method: "GET",
      headers: { Connection: "close" },
      signal: ctrl.signal,
    });
    if (resp.status !== 200) return null;
    const data = await resp.json();
    if (!data || data.ok !== true || data.nonce !== expectedNonce) return null;
    return Math.max(1, Math.round(performance.now() - started));
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function buildSanitizedEasyTierChildEnv(netName, netSecret) {
  const safeEnv = {
    ET_NETWORK_NAME: netName,
    ET_NETWORK_SECRET: netSecret,
  };
  for (const key of ["PATH", "Path", "SYSTEMROOT", "SystemRoot", "HOME", "TMPDIR", "TEMP", "TMP"]) {
    if (typeof process.env[key] === "string" && process.env[key]) {
      safeEnv[key] = process.env[key];
    }
  }
  return safeEnv;
}

async function probeSingleRelayRealForwarding(coreBin, candidateURI, targetHttpPort, expectedNonce) {
  const netName = `cairn_probe_${randomBytes(8).toString("hex")}`;
  const netSecret = randomBytes(16).toString("hex");
  const [rpcA, rpcB, fwdPort] = await Promise.all([getFreeLocalPort(), getFreeLocalPort(), getFreeLocalPort()]);
  const commonEnv = buildSanitizedEasyTierChildEnv(netName, netSecret);

  const argsA = [
    "--no-tun",
    "--ipv4",
    "10.199.99.1/24",
    "--peers",
    candidateURI,
    "--disable-p2p",
    "true",
    "--no-listener",
    "--disable-upnp",
    "true",
    "--disable-ipv6",
    "true",
    "--rpc-portal",
    `127.0.0.1:${rpcA}`,
    "--tcp-whitelist",
    String(targetHttpPort),
  ];
  const argsB = [
    "--no-tun",
    "--ipv4",
    "10.199.99.2/24",
    "--peers",
    candidateURI,
    "--disable-p2p",
    "true",
    "--no-listener",
    "--disable-upnp",
    "true",
    "--disable-ipv6",
    "true",
    "--rpc-portal",
    `127.0.0.1:${rpcB}`,
    "--port-forward",
    `tcp://127.0.0.1:${fwdPort}/10.199.99.1:${targetHttpPort}`,
  ];

  let procA = null;
  let procB = null;
  try {
    procA = spawn(coreBin, argsA, { env: commonEnv, stdio: "ignore", windowsHide: true });
    procB = spawn(coreBin, argsB, { env: commonEnv, stdio: "ignore", windowsHide: true });

    const samples = [];
    const deadline = Date.now() + 13000;
    while (Date.now() < deadline && samples.length < 2) {
      if (procA.exitCode !== null || procB.exitCode !== null) break;
      await sleep(700);
      const ms = await tryHttpGetNonce(fwdPort, expectedNonce, 2200);
      if (ms !== null) {
        samples.push(ms);
        const ms2 = await tryHttpGetNonce(fwdPort, expectedNonce, 2200);
        if (ms2 !== null) samples.push(ms2);
        break;
      }
    }
    if (samples.length === 0) return { ok: false, successCount: 0, relayHttpMs: null };
    return { ok: true, successCount: samples.length, relayHttpMs: samples.length >= 2 ? samples[1] : samples[0] };
  } finally {
    await Promise.all([killChildSafe(procB), killChildSafe(procA)]);
  }
}

function loadOptionalSigningKeyHex(cliSignKeyFile) {
  const envHex = String(process.env.CAIRN_PLUGIN_SIGN_KEY_HEX || "").trim();
  if (envHex) return envHex;
  const keyFile = String(cliSignKeyFile || process.env.CAIRN_PLUGIN_SIGN_KEY_FILE || "").trim();
  if (keyFile && existsSync(keyFile)) return readFileSync(keyFile, "utf8").trim();
  const defaultHomeKey = join(homedir(), ".cairnos", "cairn-plugin-signing.key");
  if (existsSync(defaultHomeKey)) return readFileSync(defaultHomeKey, "utf8").trim();
  return "";
}

function parseCLIArgs(argv) {
  const opts = { selfTest: false, coreBin: "", outFile: DEFAULT_OUT_FILE, signKeyFile: "", maxRelays: 6 };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--self-test") opts.selfTest = true;
    else if (a === "--core-bin" && argv[i + 1]) opts.coreBin = argv[++i];
    else if (a === "--out" && argv[i + 1]) opts.outFile = resolve(argv[++i]);
    else if (a === "--sign-key-file" && argv[i + 1]) opts.signKeyFile = argv[++i];
    else if (a === "--max-relays" && argv[i + 1]) {
      const n = Number(argv[++i]);
      if (Number.isInteger(n) && n >= 2 && n <= 16) opts.maxRelays = n;
    }
  }
  return opts;
}

async function main() {
  const opts = parseCLIArgs(process.argv.slice(2));
  if (opts.selfTest) {
    runPublicRelaySelfTest();
    console.log("[probe-public-relays] SELF-TEST PASS: URI/SSRF filters, monitor parser & Ed25519 sigset OK.");
    return;
  }

  const candidateMap = new Map();
  try {
    const [statusDoc, hbDoc] = await Promise.all([
      fetchJsonWithTimeout(STATUS_PAGE_API, 8000),
      fetchJsonWithTimeout(HEARTBEAT_API, 8000),
    ]);
    for (const c of extractCandidatesFromUptimeKuma(statusDoc, hbDoc)) {
      if (c.region !== "CN") continue;
      candidateMap.set(c.uri, c);
    }
    console.log(`[probe-public-relays] Fetched ${candidateMap.size} candidate(s) from community status feed.`);
  } catch (err) {
    console.warn(`[probe-public-relays] Community status feed unavailable (${err.message}); falling back to seeds.`);
  }

  for (const seed of BUILTIN_SEED_CANDIDATES) {
    if (seed.region !== "CN") continue;
    const clean = normalizeAndValidatePublicRelayURI(seed.uri);
    if (clean && !candidateMap.has(clean)) candidateMap.set(clean, { ...seed, uri: clean, region: "CN" });
  }
  if (existsSync(opts.outFile)) {
    try {
      const prev = JSON.parse(readFileSync(opts.outFile, "utf8"));
      for (const item of Array.isArray(prev?.relays) ? prev.relays : []) {
        if (item?.region !== "CN") continue;
        const clean = normalizeAndValidatePublicRelayURI(item?.uri || item);
        if (clean && !candidateMap.has(clean)) {
          candidateMap.set(clean, {
            uri: clean,
            region: "CN",
            uptime24h: typeof item?.uptime_24h === "number" ? item.uptime_24h : 0.9,
            rateLimited: false,
          });
        }
      }
    } catch {}
  }

  const safeCandidates = [];
  for (const cand of candidateMap.values()) {
    if (cand.region !== "CN") {
      console.warn(`[probe-public-relays] Skipping ${cand.uri} (non-CN region: ${cand.region})`);
      continue;
    }
    const geoCheck = await verifyDomesticCNRelay(cand.uri);
    if (geoCheck.ok) {
      safeCandidates.push({ ...cand, region: "CN" });
    } else {
      console.warn(`[probe-public-relays] Skipping ${cand.uri} (domestic CN IP/ASN check failed: ${geoCheck.reason})`);
    }
  }
  if (safeCandidates.length === 0) {
    console.warn("[probe-public-relays] 0 DNS-verified public candidates; keeping existing manifest untouched.");
    return;
  }

  const coreBin = await ensureEasyTierCoreBinary(opts.coreBin);
  console.log(`[probe-public-relays] Using easytier-core: ${coreBin}`);

  const expectedNonce = randomBytes(16).toString("hex");
  const httpSrv = createHttpServer((req, res) => {
    if (req.url === "/probe") {
      const body = JSON.stringify({ ok: true, nonce: expectedNonce });
      res.writeHead(200, {
        "Content-Type": "application/json",
        "Content-Length": Buffer.byteLength(body),
        Connection: "close",
      });
      res.end(body);
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((resListen, rejListen) => {
    httpSrv.once("error", rejListen);
    httpSrv.listen(0, "127.0.0.1", () => resListen());
  });
  const addr = httpSrv.address();
  const targetHttpPort = typeof addr === "object" && addr ? addr.port : 0;

  const probeResults = [];
  try {
    for (const cand of safeCandidates) {
      process.stdout.write(`[probe-public-relays] Probing ${cand.uri} (--no-tun --disable-p2p) ... `);
      const res = await probeSingleRelayRealForwarding(coreBin, cand.uri, targetHttpPort, expectedNonce);
      if (res.ok) {
        console.log(`PASS (${res.relayHttpMs} ms, ${res.successCount}/2 HTTP 200)`);
        probeResults.push({ ...cand, ok: true, successCount: res.successCount, relayHttpMs: res.relayHttpMs });
      } else {
        console.log("FAIL (timeout or relay blackhole)");
      }
    }
  } finally {
    await new Promise((r) => httpSrv.close(() => r()));
  }

  const ranked = rankVerifiedRelays(probeResults, opts.maxRelays);
  if (ranked.length < 1) {
    console.warn("[probe-public-relays] Anti-empty safety guard: < 1 relay passed; preserving previous manifest.");
    return;
  }

  const nowISO = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const nextPeers = ranked.map((r) => r.uri);
  if (existsSync(opts.outFile)) {
    try {
      const prev = JSON.parse(readFileSync(opts.outFile, "utf8"));
      const prevPeers = Array.isArray(prev?.peers) ? prev.peers : [];
      const sameOrder = prevPeers.length === nextPeers.length && prevPeers.every((u, idx) => u === nextPeers[idx]);
      const ageMs = prev?.updated_at ? Date.now() - Date.parse(prev.updated_at) : Infinity;
      if (sameOrder && ageMs >= 0 && ageMs < 6 * 3600 * 1000 && !process.argv.includes("--force-write")) {
        console.log("[probe-public-relays] Ordered relay list unchanged (< 6h); skipping redundant rewrite.");
        return;
      }
    } catch {}
  }

  const outputDoc = {
    schema_version: "1.0",
    updated_at: nowISO,
    probe_method: "easytier-no-tun-disable-p2p-http200",
    peers: nextPeers,
    relays: ranked.map((r) => ({
      uri: r.uri,
      region: "CN",
      relay_http_ms: r.relayHttpMs,
      uptime_24h: r.uptime24h,
      verified_at: nowISO,
    })),
  };

  mkdirSync(dirname(opts.outFile), { recursive: true });
  const jsonBytes = Buffer.from(`${JSON.stringify(outputDoc, null, 2)}\n`, "utf8");
  const tmpOut = `${opts.outFile}.tmp-${process.pid}`;
  writeFileSync(tmpOut, jsonBytes);
  renameSync(tmpOut, opts.outFile);
  console.log(`[probe-public-relays] Wrote ${ranked.length} verified relay(s) to ${opts.outFile}`);

  const sigFile = `${opts.outFile}.sig`;
  const signKeyHex = loadOptionalSigningKeyHex(opts.signKeyFile);
  if (signKeyHex) {
    const sigRes = signSigSetPayload(jsonBytes, signKeyHex);
    if (DEFAULT_PLUGIN_PUBKEY_HEX && sigRes.pubHex !== DEFAULT_PLUGIN_PUBKEY_HEX.toLowerCase()) {
      console.warn(`[probe-public-relays] Signed with custom Ed25519 pubkey fp=${sigRes.fp.slice(0, 16)}`);
    }
    const tmpSig = `${sigFile}.tmp-${process.pid}`;
    writeFileSync(tmpSig, sigRes.sigContent, "utf8");
    renameSync(tmpSig, sigFile);
    console.log(`[probe-public-relays] Generated Ed25519 detached signature ${sigFile} (fp=${sigRes.fp.slice(0, 16)})`);
  } else if (existsSync(sigFile)) {
    unlinkSync(sigFile);
  }
}

main().catch((err) => {
  console.error(`[probe-public-relays] ERROR: ${err.stack || err.message}`);
  process.exit(1);
});
