// JKK ReaTools Private ReaPack & License Gateway (Cloudflare Worker)
// Free-tier safe: KV reads + streaming proxy + <1ms XML prefix rewrite

const LICENSE_PREFIX = "lic:";
const PUBLIC_GITHUB_INDEX_URL = "https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml";
const LAST_SEEN_THROTTLE_MS = 60 * 60 * 1000; // 1 hour (keeps KV writes minimal)
const OFFLINE_GRACE_SECONDS = 14 * 24 * 60 * 60; // 14 days
const DEVICE_WINDOW_MS = 30 * 24 * 60 * 60 * 1000; // 30 days
const MAX_DEVICES_30D = 5;
const MAX_DAILY_BUNDLES = 15;
const KEY_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // excludes 0, O, 1, I

// Per-isolate in-memory auth failure rate limiter & short write-through cache (zero extra KV writes)
const FAIL_BUCKETS = new Map();
const RECORD_CACHE = new Map();
const RECORD_CACHE_TTL_MS = 60 * 1000;

function cacheGetRecord(key) {
  const entry = RECORD_CACHE.get(key);
  if (!entry) return null;
  if (Date.now() - entry.ts > RECORD_CACHE_TTL_MS) {
    RECORD_CACHE.delete(key);
    return null;
  }
  return entry.record;
}

function cacheSetRecord(key, record) {
  if (RECORD_CACHE.size > 1000) RECORD_CACHE.clear();
  RECORD_CACHE.set(key, { record, ts: Date.now() });
}

function cacheDeleteRecord(key) {
  RECORD_CACHE.delete(key);
}

function getClientIp(request) {
  return (request.headers.get("CF-Connecting-IP") || "unknown").slice(0, 64);
}

function checkRateLimit(bucketPrefix, ip, maxFails, windowMs) {
  const key = `${bucketPrefix}:${ip}`;
  const now = Date.now();
  const entry = FAIL_BUCKETS.get(key);
  if (!entry) return true;
  if (now - entry.resetAt > windowMs) {
    FAIL_BUCKETS.delete(key);
    return true;
  }
  return entry.count < maxFails;
}

function recordAuthFailure(bucketPrefix, ip, windowMs) {
  const key = `${bucketPrefix}:${ip}`;
  const now = Date.now();
  const entry = FAIL_BUCKETS.get(key);
  if (!entry || now - entry.resetAt > windowMs) {
    if (FAIL_BUCKETS.size > 2000) FAIL_BUCKETS.clear();
    FAIL_BUCKETS.set(key, { count: 1, resetAt: now });
  } else {
    entry.count += 1;
  }
}

function normalizeInstallId(raw) {
  if (!raw || typeof raw !== "string") return "";
  const cleaned = raw.trim().toLowerCase().replace(/[^a-z0-9-]/g, "");
  return cleaned.length >= 16 && cleaned.length <= 64 ? cleaned : "";
}

function pruneRecentDevices(record, now) {
  const rawList = Array.isArray(record.devices) ? record.devices : [];
  return rawList.filter((d) => d && typeof d.id === "string" && now - (d.lastSeen || 0) <= DEVICE_WINDOW_MS);
}

function todayUtcKey(now) {
  return new Date(now).toISOString().slice(0, 10);
}

async function enforceUsageAndTrack(env, ctx, record, installId, source, isBundle) {
  const now = Date.now();
  const isOwner = record.staging === true;
  const devices = pruneRecentDevices(record, now);
  let deviceChanged = devices.length !== (Array.isArray(record.devices) ? record.devices.length : 0);

  if (installId) {
    const idx = devices.findIndex((d) => d.id === installId);
    if (idx === -1) {
      if (!isOwner && devices.length >= MAX_DEVICES_30D) {
        return {
          allowed: false,
          status: 403,
          reason: "device_limit",
          message: `등록 가능한 기기 수(30일 기준 ${MAX_DEVICES_30D}대)를 초과했습니다. 기기 교체가 필요하시면 제작자에게 연락해 기기 초기화를 요청해 주세요.`,
        };
      }
      devices.push({ id: installId, firstSeen: now, lastSeen: now });
      deviceChanged = true;
    } else if (now - (devices[idx].lastSeen || 0) >= LAST_SEEN_THROTTLE_MS) {
      devices[idx].lastSeen = now;
      deviceChanged = true;
    }
  }

  const day = todayUtcKey(now);
  const prevDaily = record.dailyBundles && record.dailyBundles.day === day ? record.dailyBundles.count || 0 : 0;
  let nextDailyCount = prevDaily;
  let dailyChanged = false;
  if (isBundle) {
    if (!isOwner && prevDaily >= MAX_DAILY_BUNDLES) {
      return {
        allowed: false,
        status: 429,
        reason: "daily_bundle_limit",
        message: `일일 정식 파일 다운로드 한도(${MAX_DAILY_BUNDLES}회)를 초과했습니다. 내일 다시 시도하거나 제작자에게 문의해 주세요.`,
      };
    }
    nextDailyCount = prevDaily + 1;
    dailyChanged = true;
  }

  const prevSeen = record.lastSeenAt ? Date.parse(record.lastSeenAt) : 0;
  const seenStale = !prevSeen || now - prevSeen >= LAST_SEEN_THROTTLE_MS;

  if (deviceChanged || dailyChanged || seenStale) {
    const updated = {
      ...record,
      devices,
      dailyBundles: { day, count: nextDailyCount },
      lastSeenAt: new Date(now).toISOString(),
      lastSource: source,
      seenCount: (record.seenCount || 0) + 1,
    };
    cacheSetRecord(record.key, updated);
    const putPromise = env.LICENSES.put(LICENSE_PREFIX + record.key, JSON.stringify(updated)).catch((err) => {
      console.error(JSON.stringify({ event: "track_usage_error", error: String(err) }));
    });
    if (deviceChanged || dailyChanged) {
      await putPromise;
    } else {
      ctx.waitUntil(putPromise);
    }
  }
  return { allowed: true, deviceCount: devices.length, dailyBundleCount: nextDailyCount };
}

function jsonResponse(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}

function textResponse(text, status = 200, contentType = "text/plain; charset=utf-8") {
  return new Response(text, {
    status,
    headers: {
      "Content-Type": contentType,
      "Cache-Control": "no-store",
    },
  });
}

function normalizeKey(raw) {
  if (!raw || typeof raw !== "string") return "";
  return raw.trim().toUpperCase().replace(/[^A-Z0-9-]/g, "");
}

function isValidKeyFormat(key) {
  return /^[A-Z0-9][A-Z0-9-]{5,63}$/.test(key);
}

function generateLicenseKey() {
  const bytes = new Uint8Array(12);
  crypto.getRandomValues(bytes);
  let chars = "";
  for (let i = 0; i < bytes.length; i++) {
    chars += KEY_ALPHABET[bytes[i] % KEY_ALPHABET.length];
  }
  return `JKK-${chars.slice(0, 4)}-${chars.slice(4, 8)}-${chars.slice(8, 12)}`;
}

async function constantTimeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  const enc = new TextEncoder();
  const [ha, hb] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(a)),
    crypto.subtle.digest("SHA-256", enc.encode(b)),
  ]);
  const ba = new Uint8Array(ha);
  const bb = new Uint8Array(hb);
  let diff = 0;
  for (let i = 0; i < ba.length; i++) diff |= ba[i] ^ bb[i];
  return diff === 0;
}

async function hmacHex(secret, message) {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(message));
  return Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function checkAdminAuth(request, env) {
  if (!env.ADMIN_SECRET) return false;
  const authHeader = request.headers.get("Authorization") || "";
  let candidate = "";
  if (authHeader.startsWith("Bearer ")) {
    candidate = authHeader.slice(7).trim();
  } else {
    candidate = (request.headers.get("X-Admin-Secret") || "").trim();
  }
  if (!candidate) return false;
  return constantTimeEqual(candidate, env.ADMIN_SECRET);
}

async function lookupLicense(env, rawKey) {
  const key = normalizeKey(rawKey);
  if (!isValidKeyFormat(key)) {
    return { valid: false, reason: "invalid_format", key };
  }
  const cached = cacheGetRecord(key);
  if (cached) {
    if (cached.active !== true) {
      return { valid: false, reason: "revoked", key, record: cached };
    }
    return { valid: true, key, record: cached };
  }
  const raw = await env.LICENSES.get(LICENSE_PREFIX + key);
  if (!raw) {
    return { valid: false, reason: "not_found", key };
  }
  try {
    const record = JSON.parse(raw);
    if (!record || record.active !== true) {
      return { valid: false, reason: "revoked", key, record };
    }
    return { valid: true, key, record };
  } catch {
    return { valid: false, reason: "corrupt", key };
  }
}

function touchLastSeen(env, ctx, record, source) {
  const now = Date.now();
  const prev = record.lastSeenAt ? Date.parse(record.lastSeenAt) : 0;
  if (prev && now - prev < LAST_SEEN_THROTTLE_MS) return;

  const updated = {
    ...record,
    lastSeenAt: new Date(now).toISOString(),
    lastSource: source,
    seenCount: (record.seenCount || 0) + 1,
  };
  ctx.waitUntil(
    env.LICENSES.put(LICENSE_PREFIX + record.key, JSON.stringify(updated)).catch((err) => {
      console.error(JSON.stringify({ event: "touch_last_seen_error", error: String(err) }));
    })
  );
}

function getUpstreamConfig(env) {
  const repo = (env.DIST_REPO || "junkikim-sound/JKK_ReaTools-dist").trim();
  const branch = (env.DIST_BRANCH || "main").trim();
  const token = (env.GITHUB_DIST_TOKEN || "").trim();
  return { repo, branch, token };
}

async function fetchGithubRaw(env, ref, filePath) {
  const { repo, token } = getUpstreamConfig(env);
  if (!token) {
    return {
      ok: false,
      response: textResponse(
        "배포 저장소 토큰(GITHUB_DIST_TOKEN)이 아직 설정되지 않았습니다.",
        503
      ),
    };
  }
  const cleanPath = filePath.replace(/^\/+/, "");
  const encodedPath = cleanPath
    .split("/")
    .map((seg) => encodeURIComponent(decodeURIComponent(seg)))
    .join("/");
  const upstreamUrl = `https://raw.githubusercontent.com/${repo}/${encodeURIComponent(ref)}/${encodedPath}`;
  const resp = await fetch(upstreamUrl, {
    headers: {
      Authorization: `Bearer ${token}`,
      "User-Agent": "JKK-ReaTools-Gate/1.0",
    },
    cf: { cacheTtl: 0, cacheEverything: false },
  });
  return { ok: true, response: resp, repo };
}


async function handlePublicReleaseIndex(request, env) {
  const { branch } = getUpstreamConfig(env);
  const fetched = await fetchGithubRaw(env, branch, "index.xml");
  if (!fetched.ok) return fetched.response;

  const upstream = fetched.response;
  if (!upstream.ok) {
    console.error(
      JSON.stringify({ event: "public_index_error", status: upstream.status })
    );
    return textResponse(
      `배포 서버에서 정식 index.xml을 불러오지 못했습니다 (HTTP ${upstream.status}).`,
      upstream.status === 404 ? 404 : 502
    );
  }

  const origin = new URL(request.url).origin;
  const xml = await upstream.text();
  const proxyPrefix = `${origin}/r/`;
  const rawPrefix = `https://raw.githubusercontent.com/${fetched.repo}/`;
  const rewritten = xml.replaceAll(rawPrefix, proxyPrefix);

  return new Response(rewritten, {
    status: 200,
    headers: {
      "Content-Type": "application/xml; charset=utf-8",
      "Cache-Control": "public, max-age=60",
    },
  });
}

async function handlePublicReleaseFile(env, ref, filePath) {
  if (!ref || !/^[A-Za-z0-9._-]{1,100}$/.test(ref) || ref.toLowerCase() === "staging") {
    return textResponse("Invalid ref", 403);
  }
  if (!filePath || filePath.includes("..") || filePath.includes("\\")) {
    return textResponse("Invalid path", 400);
  }
  const fetched = await fetchGithubRaw(env, ref, filePath);
  if (!fetched.ok) return fetched.response;

  const upstream = fetched.response;
  const headers = new Headers();
  const ct = upstream.headers.get("Content-Type");
  if (ct) headers.set("Content-Type", ct);
  const cl = upstream.headers.get("Content-Length");
  if (cl) headers.set("Content-Length", cl);
  headers.set("Cache-Control", "public, max-age=300");

  return new Response(upstream.body, {
    status: upstream.status,
    headers,
  });
}

async function handleIndexXml(request, env, ctx, rawKey, branchOverride = null) {
  const lic = await lookupLicense(env, rawKey);
  if (!lic.valid) {
    console.log(JSON.stringify({ event: "index_denied", reason: lic.reason }));
    return textResponse(
      "유효하지 않거나 정지된 JKK ReaTools 라이선스 키입니다. 제작자(junkikim.sound@gmail.com)에게 문의하세요.",
      403
    );
  }
  if (branchOverride && lic.record.staging !== true) {
    return textResponse("가배포(Staging) 채널 접근 권한이 없는 키입니다.", 403);
  }

  touchLastSeen(env, ctx, lic.record, branchOverride ? "reapack_staging_index" : "reapack_index");
  const { branch } = getUpstreamConfig(env);
  const targetBranch = branchOverride || branch;
  const fetched = await fetchGithubRaw(env, targetBranch, "index.xml");
  if (!fetched.ok) return fetched.response;

  const upstream = fetched.response;
  if (!upstream.ok) {
    console.error(
      JSON.stringify({ event: "upstream_index_error", status: upstream.status })
    );
    return textResponse(
      `배포 서버에서 index.xml을 불러오지 못했습니다 (HTTP ${upstream.status}).`,
      upstream.status === 404 ? 404 : 502
    );
  }

  const origin = new URL(request.url).origin;
  const xml = await upstream.text();
  const proxyPrefix = `${origin}/f/${encodeURIComponent(lic.key)}/`;
  const rawPrefix = `https://raw.githubusercontent.com/${fetched.repo}/`;
  const rewritten = xml.replaceAll(rawPrefix, proxyPrefix);

  return new Response(rewritten, {
    status: 200,
    headers: {
      "Content-Type": "application/xml; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

async function handleFileProxy(env, ctx, rawKey, ref, filePath) {
  const lic = await lookupLicense(env, rawKey);
  if (!lic.valid) {
    return textResponse("유효하지 않거나 정지된 라이선스 키입니다.", 403);
  }
  if (lic.record.staging !== true) {
    return textResponse("가배포(Staging) 채널 전용 경로입니다.", 403);
  }
  if (!ref || !/^[A-Za-z0-9._-]{1,100}$/.test(ref)) {
    return textResponse("Invalid ref", 400);
  }
  if (!filePath || filePath.includes("..") || filePath.includes("\\")) {
    return textResponse("Invalid path", 400);
  }

  touchLastSeen(env, ctx, lic.record, "reapack_file");
  const fetched = await fetchGithubRaw(env, ref, filePath);
  if (!fetched.ok) return fetched.response;

  const upstream = fetched.response;
  const headers = new Headers();
  const ct = upstream.headers.get("Content-Type");
  if (ct) headers.set("Content-Type", ct);
  const cl = upstream.headers.get("Content-Length");
  if (cl) headers.set("Content-Length", cl);
  headers.set("Cache-Control", "no-store");

  return new Response(upstream.body, {
    status: upstream.status,
    headers,
  });
}

async function resolveHeaderAuth(request, env) {
  const ip = getClientIp(request);
  if (!checkRateLimit("lic", ip, 20, 10 * 60 * 1000)) {
    return {
      ok: false,
      response: jsonResponse(
        { ok: false, reason: "rate_limited", message: "인증 시도가 너무 많습니다. 10분 후 다시 시도해 주세요." },
        429
      ),
    };
  }
  const rawKey = request.headers.get("X-JKK-License") || "";
  const lic = await lookupLicense(env, rawKey);
  if (!lic.valid) {
    recordAuthFailure("lic", ip, 10 * 60 * 1000);
    return {
      ok: false,
      response: jsonResponse(
        {
          ok: false,
          reason: lic.reason === "revoked" ? "revoked" : "invalid",
          message:
            lic.reason === "revoked"
              ? "정지된 라이선스 키입니다. 제작자에게 문의해 주세요."
              : "유효하지 않은 라이선스 키입니다. 키를 다시 확인해 주세요.",
        },
        403
      ),
    };
  }
  const reqChannel = (request.headers.get("X-JKK-Channel") || "").trim().toLowerCase();
  const { branch } = getUpstreamConfig(env);
  const targetBranch = reqChannel === "staging" && lic.record.staging === true ? "staging" : branch;
  const installId = normalizeInstallId(request.headers.get("X-JKK-Install-Id") || "");
  return { ok: true, lic, targetBranch, installId };
}

async function handleApiBundle(request, env, ctx) {
  const auth = await resolveHeaderAuth(request, env);
  if (!auth.ok) return auth.response;

  const usage = await enforceUsageAndTrack(env, ctx, auth.lic.record, auth.installId, `bundle_${auth.targetBranch}`, true);
  if (!usage.allowed) {
    return jsonResponse({ ok: false, reason: usage.reason, message: usage.message }, usage.status);
  }
  const fetched = await fetchGithubRaw(env, auth.targetBranch, "payload/jkk-lua-bundle.zip");
  if (!fetched.ok) return fetched.response;

  const upstream = fetched.response;
  if (!upstream.ok) {
    console.error(JSON.stringify({ event: "upstream_bundle_error", status: upstream.status, branch: auth.targetBranch }));
    return jsonResponse(
      { ok: false, message: `배포 번들을 불러오지 못했습니다 (HTTP ${upstream.status}).` },
      upstream.status === 404 ? 404 : 502
    );
  }

  const headers = new Headers();
  headers.set("Content-Type", "application/zip");
  headers.set("Cache-Control", "no-store");
  headers.set("X-JKK-Channel", auth.targetBranch);
  const cl = upstream.headers.get("Content-Length");
  if (cl) headers.set("Content-Length", cl);
  const etag = upstream.headers.get("ETag");
  if (etag) headers.set("ETag", etag);

  return new Response(upstream.body, { status: 200, headers });
}

async function handleApiManifest(request, env, ctx) {
  const auth = await resolveHeaderAuth(request, env);
  if (!auth.ok) return auth.response;

  const fetched = await fetchGithubRaw(env, auth.targetBranch, "payload/manifest.json");
  if (!fetched.ok) return fetched.response;
  const upstream = fetched.response;
  if (!upstream.ok) {
    return jsonResponse(
      { ok: false, message: `매니페스트를 불러오지 못했습니다 (HTTP ${upstream.status}).` },
      upstream.status === 404 ? 404 : 502
    );
  }
  return new Response(upstream.body, {
    status: 200,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-JKK-Channel": auth.targetBranch,
    },
  });
}

async function handleApiIndexXml(request, env, ctx) {
  const auth = await resolveHeaderAuth(request, env);
  if (!auth.ok) return auth.response;

  const usage = await enforceUsageAndTrack(env, ctx, auth.lic.record, auth.installId, `api_index_${auth.targetBranch}`, false);
  if (!usage.allowed) {
    return jsonResponse({ ok: false, reason: usage.reason, message: usage.message }, usage.status);
  }
  const fetched = await fetchGithubRaw(env, auth.targetBranch, "index.xml");
  if (!fetched.ok) return fetched.response;
  const upstream = fetched.response;
  if (!upstream.ok) {
    return textResponse(
      `배포 서버에서 index.xml을 불러오지 못했습니다 (HTTP ${upstream.status}).`,
      upstream.status === 404 ? 404 : 502
    );
  }
  return new Response(upstream.body, {
    status: 200,
    headers: {
      "Content-Type": "application/xml; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

async function handleVerify(request, env, ctx) {
  const ip = getClientIp(request);
  if (!checkRateLimit("lic", ip, 20, 10 * 60 * 1000)) {
    return jsonResponse(
      { ok: false, reason: "rate_limited", message: "인증 시도가 너무 많습니다. 10분 후 다시 시도해 주세요." },
      429
    );
  }
  let rawKey = request.headers.get("X-JKK-License") || "";
  if (!rawKey && request.method === "POST") {
    const ct = (request.headers.get("Content-Type") || "").toLowerCase();
    if (ct.includes("application/json")) {
      try {
        const body = await request.json();
        rawKey = body?.key || "";
      } catch {
        rawKey = "";
      }
    } else {
      const text = (await request.text()).trim();
      const m = text.match(/(?:^|&)key=([^&]+)/i);
      rawKey = m ? decodeURIComponent(m[1]) : text;
    }
  }
  if (!rawKey) {
    const url = new URL(request.url);
    rawKey = url.searchParams.get("key") || "";
  }

  const lic = await lookupLicense(env, rawKey);
  if (!lic.valid) {
    recordAuthFailure("lic", ip, 10 * 60 * 1000);
    console.log(JSON.stringify({ event: "verify_denied", reason: lic.reason }));
    return jsonResponse(
      {
        ok: false,
        reason: lic.reason === "revoked" ? "revoked" : "invalid",
        message:
          lic.reason === "revoked"
            ? "정지된 라이선스 키입니다. 제작자에게 문의해 주세요."
            : "유효하지 않은 라이선스 키입니다. 키를 다시 확인해 주세요.",
      },
      403
    );
  }

  const installId = normalizeInstallId(request.headers.get("X-JKK-Install-Id") || "");
  const usage = await enforceUsageAndTrack(env, ctx, lic.record, installId, "reaper_verify", false);
  if (!usage.allowed) {
    return jsonResponse({ ok: false, reason: usage.reason, message: usage.message }, usage.status);
  }

  const nowSec = Math.floor(Date.now() / 1000);
  const expiresAt = nowSec + OFFLINE_GRACE_SECONDS;
  const sig = env.SIGNING_SECRET
    ? await hmacHex(env.SIGNING_SECRET, `${lic.key}:${expiresAt}`)
    : "";

  const origin = new URL(request.url).origin;
  return jsonResponse({
    ok: true,
    key: lic.key,
    owner: lic.record.name || "지인",
    repo_url: `${origin}/index.xml`,
    staging: lic.record.staging === true,
    checked_at: nowSec,
    expires_at: expiresAt,
    devices_30d: usage.deviceCount,
    max_devices: lic.record.staging === true ? 999 : MAX_DEVICES_30D,
    sig,
  });
}

async function handleAdminApi(request, env, pathname) {
  const ip = getClientIp(request);
  if (!checkRateLimit("adm", ip, 10, 15 * 60 * 1000)) {
    return jsonResponse({ ok: false, error: "관리자 인증 시도가 너무 많습니다. 15분 후 다시 시도해 주세요." }, 429);
  }
  if (!(await checkAdminAuth(request, env))) {
    recordAuthFailure("adm", ip, 15 * 60 * 1000);
    return jsonResponse({ ok: false, error: "Unauthorized" }, 401);
  }

  // GET /api/admin/keys
  if (pathname === "/api/admin/keys" && request.method === "GET") {
    const keys = [];
    let cursor = undefined;
    do {
      const page = await env.LICENSES.list({ prefix: LICENSE_PREFIX, cursor });
      for (const item of page.keys) {
        const raw = await env.LICENSES.get(item.name);
        if (raw) {
          try {
            keys.push(JSON.parse(raw));
          } catch {
            keys.push({ key: item.name.slice(LICENSE_PREFIX.length), corrupt: true });
          }
        }
      }
      cursor = page.list_complete ? undefined : page.cursor;
    } while (cursor);

    keys.sort((a, b) => (b.createdAt || "").localeCompare(a.createdAt || ""));
    const origin = new URL(request.url).origin;
    const now = Date.now();
    const today = todayUtcKey(now);
    return jsonResponse({
      ok: true,
      origin,
      keys: keys.map((k) => ({
        ...k,
        deviceCount30d: pruneRecentDevices(k, now).length,
        maxDevices30d: k.staging === true ? null : MAX_DEVICES_30D,
        todayBundles: k.dailyBundles && k.dailyBundles.day === today ? k.dailyBundles.count || 0 : 0,
        repoUrl: `${origin}/index.xml`,
      })),
    });
  }

  // POST /api/admin/keys
  if (pathname === "/api/admin/keys" && request.method === "POST") {
    const body = await request.json().catch(() => ({}));
    const name = String(body.name || "").trim();
    const note = String(body.note || "").trim();
    if (!name) return jsonResponse({ ok: false, error: "이름(name)을 입력해 주세요." }, 400);

    let key = body.customKey ? normalizeKey(body.customKey) : generateLicenseKey();
    if (!isValidKeyFormat(key)) {
      return jsonResponse({ ok: false, error: "키 형식이 올바르지 않습니다." }, 400);
    }
    const existing = await env.LICENSES.get(LICENSE_PREFIX + key);
    if (existing) {
      return jsonResponse({ ok: false, error: "이미 존재하는 키입니다." }, 409);
    }

    const record = {
      key,
      name,
      note,
      active: true,
      createdAt: new Date().toISOString(),
      lastSeenAt: null,
      lastSource: null,
      seenCount: 0,
    };
    await env.LICENSES.put(LICENSE_PREFIX + key, JSON.stringify(record));
    const origin = new URL(request.url).origin;
    return jsonResponse(
      {
        ok: true,
        record: { ...record, repoUrl: PUBLIC_GITHUB_INDEX_URL },
      },
      201
    );
  }

  // POST /api/admin/keys/:key/reset-devices
  const resetMatch = pathname.match(/^\/api\/admin\/keys\/([^/]+)\/reset-devices$/);
  if (resetMatch && request.method === "POST") {
    const key = normalizeKey(decodeURIComponent(resetMatch[1]));
    const raw = await env.LICENSES.get(LICENSE_PREFIX + key);
    if (!raw) return jsonResponse({ ok: false, error: "키를 찾을 수 없습니다." }, 404);
    const record = JSON.parse(raw);
    record.devices = [];
    record.dailyBundles = { day: todayUtcKey(Date.now()), count: 0 };
    record.updatedAt = new Date().toISOString();
    await env.LICENSES.put(LICENSE_PREFIX + key, JSON.stringify(record));
    cacheSetRecord(key, record);
    return jsonResponse({ ok: true, key, reset: true });
  }

  // PATCH or DELETE /api/admin/keys/:key
  const match = pathname.match(/^\/api\/admin\/keys\/([^/]+)$/);
  if (match) {
    const key = normalizeKey(decodeURIComponent(match[1]));
    const raw = await env.LICENSES.get(LICENSE_PREFIX + key);
    if (!raw) return jsonResponse({ ok: false, error: "키를 찾을 수 없습니다." }, 404);

    if (request.method === "DELETE") {
      await env.LICENSES.delete(LICENSE_PREFIX + key);
      cacheDeleteRecord(key);
      return jsonResponse({ ok: true, deleted: key });
    }
    if (request.method === "PATCH") {
      const record = JSON.parse(raw);
      const body = await request.json().catch(() => ({}));
      if (typeof body.active === "boolean") record.active = body.active;
      if (typeof body.staging === "boolean") record.staging = body.staging;
      if (typeof body.name === "string" && body.name.trim()) record.name = body.name.trim();
      if (typeof body.note === "string") record.note = body.note.trim();
      record.updatedAt = new Date().toISOString();
      await env.LICENSES.put(LICENSE_PREFIX + key, JSON.stringify(record));
      cacheSetRecord(key, record);
      return jsonResponse({ ok: true, record });
    }
  }

  return jsonResponse({ ok: false, error: "Not found" }, 404);
}

function renderAdminHtml() {
  return `<!doctype html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>JKK ReaTools 라이선스 관리</title>
<style>
  :root{--bg:#121318;--card:#1b1d24;--line:#2b2e3a;--text:#eceef4;--muted:#9aa0b2;--accent:#e3db8e;--danger:#ef5350;--ok:#66bb6a;}
  *{box-sizing:border-box}
  body{margin:0;background:var(--bg);color:var(--text);font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Malgun Gothic",sans-serif;padding:24px;max-width:960px;margin:0 auto;}
  h1{margin:0 0 8px;color:var(--accent);font-size:22px}
  p.sub{margin:0 0 20px;color:var(--muted);font-size:13px}
  .card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px;margin-bottom:16px}
  .row{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
  input{background:#101217;border:1px solid var(--line);color:var(--text);padding:9px 12px;border-radius:6px;font-size:14px}
  input:focus{outline:none;border-color:var(--accent)}
  button{background:var(--accent);color:#121318;border:none;padding:9px 14px;border-radius:6px;font-weight:700;cursor:pointer;font-size:13px}
  button.sec{background:#282b36;color:var(--text)}
  button.danger{background:#472226;color:#ff8a80}
  button.ok{background:#1f3b26;color:#a5d6a7}
  table{width:100%;border-collapse:collapse;font-size:13px;margin-top:8px}
  th,td{padding:10px 8px;border-bottom:1px solid var(--line);text-align:left;vertical-align:middle}
  th{color:var(--muted);font-weight:600}
  .badge{display:inline-block;padding:2px 8px;border-radius:99px;font-size:11px;font-weight:700}
  .badge.on{background:#1f3b26;color:var(--ok)}
  .badge.off{background:#472226;color:var(--danger)}
  code{background:#101217;padding:3px 6px;border-radius:4px;font-family:ui-monospace,Consolas,monospace;font-size:12px}
  .msg{margin-top:10px;font-size:13px;color:var(--accent)}
  .hidden{display:none}
</style>
</head>
<body>
  <h1>JKK ReaTools 라이선스 관리</h1>
  <p class="sub">지인별 라이선스 키 발급 · 즉시 정지 · ReaPack 주소 복사</p>

  <div class="card" id="loginCard">
    <div class="row">
      <input id="secret" type="password" placeholder="관리자 비밀번호 (ADMIN_SECRET)" style="flex:1;min-width:240px">
      <button onclick="login()">로그인</button>
    </div>
    <div id="loginMsg" class="msg"></div>
  </div>

  <div id="app" class="hidden">
    <div class="card">
      <div class="row">
        <input id="newName" placeholder="지인 이름 (예: 홍길동)" style="flex:1;min-width:160px">
        <input id="newNote" placeholder="메모 (선택, 예: 대학 동기)" style="flex:1;min-width:180px">
        <button onclick="createKey()">새 키 발급</button>
        <button class="sec" onclick="loadKeys()">새로고침</button>
        <button class="sec" onclick="logout()">로그아웃</button>
      </div>
      <div id="appMsg" class="msg"></div>
    </div>

    <div class="card" style="overflow-x:auto">
      <table>
        <thead>
          <tr><th>상태</th><th>이름 / 메모</th><th>라이선스 키</th><th>기기(30일) / 최근 사용</th><th>관리</th></tr>
        </thead>
        <tbody id="tbody"></tbody>
      </table>
    </div>
  </div>

<script>
const storeKey = "jkk_admin_secret";
let adminSecret = sessionStorage.getItem(storeKey) || "";
if (adminSecret) { document.getElementById("secret").value = adminSecret; login(); }

async function api(path, opts = {}) {
  const res = await fetch(path, {
    ...opts,
    headers: { "Content-Type": "application/json", "Authorization": "Bearer " + adminSecret, ...(opts.headers || {}) }
  });
  const data = await res.json().catch(() => ({}));
  return { ok: res.ok, status: res.status, data };
}

async function login() {
  adminSecret = document.getElementById("secret").value.trim();
  const r = await api("/api/admin/keys");
  if (!r.ok) {
    document.getElementById("loginMsg").textContent = "인증 실패: 관리자 비밀번호를 확인하세요.";
    return;
  }
  sessionStorage.setItem(storeKey, adminSecret);
  document.getElementById("loginCard").classList.add("hidden");
  document.getElementById("app").classList.remove("hidden");
  renderList(r.data.keys || []);
}

function logout() {
  sessionStorage.removeItem(storeKey);
  location.reload();
}

async function loadKeys() {
  const r = await api("/api/admin/keys");
  if (r.ok) renderList(r.data.keys || []);
}

async function createKey() {
  const name = document.getElementById("newName").value.trim();
  const note = document.getElementById("newNote").value.trim();
  if (!name) return alert("지인 이름을 입력해 주세요.");
  const r = await api("/api/admin/keys", { method: "POST", body: JSON.stringify({ name, note }) });
  if (!r.ok) {
    document.getElementById("appMsg").textContent = "발급 실패: " + (r.data.error || r.status);
    return;
  }
  document.getElementById("newName").value = "";
  document.getElementById("newNote").value = "";
  const rec = r.data.record;
  document.getElementById("appMsg").innerHTML =
    "발급 완료: <b>" + escapeHtml(rec.name) + "</b> — <code>" + rec.key + "</code> (키가 복사 준비됨)";
  loadKeys();
}

async function toggleKey(key, nextActive) {
  const r = await api("/api/admin/keys/" + encodeURIComponent(key), {
    method: "PATCH", body: JSON.stringify({ active: nextActive })
  });
  if (r.ok) loadKeys();
}

async function resetDevices(key, name) {
  if (!confirm(name + " (" + key + ") 키의 등록 기기 목록과 오늘 다운로드 카운트를 초기화할까요?")) return;
  const r = await api("/api/admin/keys/" + encodeURIComponent(key) + "/reset-devices", { method: "POST" });
  if (r.ok) {
    document.getElementById("appMsg").textContent = name + " 키의 기기 목록을 초기화했습니다.";
    loadKeys();
  }
}

async function deleteKey(key, name) {
  if (!confirm(name + " (" + key + ") 키를 영구 삭제할까요?")) return;
  const r = await api("/api/admin/keys/" + encodeURIComponent(key), { method: "DELETE" });
  if (r.ok) loadKeys();
}

function copyText(text, label) {
  navigator.clipboard.writeText(text).then(() => {
    document.getElementById("appMsg").textContent = label + " 복사 완료!";
  });
}

function escapeHtml(s) {
  return String(s || "").replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

function renderList(keys) {
  const tb = document.getElementById("tbody");
  if (!keys.length) {
    tb.innerHTML = '<tr><td colspan="5" style="color:var(--muted);text-align:center;padding:24px">발급된 키가 없습니다.</td></tr>';
    return;
  }
  tb.innerHTML = "";
  for (const k of keys) {
    const tr = document.createElement("tr");
    const seen = k.lastSeenAt ? new Date(k.lastSeenAt).toLocaleString("ko-KR") : "미사용";

    const tdStatus = document.createElement("td");
    tdStatus.innerHTML = k.active ? '<span class="badge on">활성</span>' : '<span class="badge off">정지</span>';

    const tdOwner = document.createElement("td");
    const b = document.createElement("b");
    b.textContent = k.name || "";
    const note = document.createElement("div");
    note.style.cssText = "color:var(--muted);font-size:12px";
    note.textContent = k.note || "";
    tdOwner.append(b, note);

    const tdKey = document.createElement("td");
    const code = document.createElement("code");
    code.textContent = k.key;
    tdKey.append(code);

    const tdSeen = document.createElement("td");
    tdSeen.style.cssText = "font-size:12px;color:var(--muted)";
    const devLabel = k.maxDevices30d ? (k.deviceCount30d || 0) + "/" + k.maxDevices30d + "대" : (k.deviceCount30d || 0) + "대(무제한)";
    const dlLabel = "오늘 " + (k.todayBundles || 0) + "회";
    tdSeen.innerHTML = "<div>" + escapeHtml(devLabel + " · " + dlLabel) + "</div><div>" + escapeHtml(seen) + "</div>";

    const tdAct = document.createElement("td");
    const row = document.createElement("div");
    row.className = "row";

    const btnCopyKey = document.createElement("button");
    btnCopyKey.className = "sec";
    btnCopyKey.textContent = "키 복사";
    btnCopyKey.onclick = () => copyText(k.key, "키");

    const btnCopyUrl = document.createElement("button");
    btnCopyUrl.className = "sec";
    btnCopyUrl.textContent = "URL 복사";
    btnCopyUrl.onclick = () => copyText(k.repoUrl, "ReaPack URL");

    const btnResetDev = document.createElement("button");
    btnResetDev.className = "sec";
    btnResetDev.textContent = "기기 초기화";
    btnResetDev.onclick = () => resetDevices(k.key, k.name || k.key);

    const btnToggle = document.createElement("button");
    btnToggle.className = k.active ? "danger" : "ok";
    btnToggle.textContent = k.active ? "정지" : "재활성화";
    btnToggle.onclick = () => toggleKey(k.key, !k.active);

    const btnDel = document.createElement("button");
    btnDel.className = "sec";
    btnDel.textContent = "삭제";
    btnDel.onclick = () => deleteKey(k.key, k.name || k.key);

    row.append(btnCopyKey, btnCopyUrl, btnResetDev, btnToggle, btnDel);
    tdAct.append(row);
    tr.append(tdStatus, tdOwner, tdKey, tdSeen, tdAct);
    tb.append(tr);
  }
}
</script>
</body>
</html>`;
}

export default {
  async fetch(request, env, ctx) {
    try {
      const url = new URL(request.url);
      const { pathname } = url;

      if (pathname === "/health") {
        return jsonResponse({
          ok: true,
          service: "jkk-reatools-gate",
          distConfigured: Boolean(env.GITHUB_DIST_TOKEN),
        });
      }

      if (pathname === "/admin" || pathname === "/admin/") {
        return textResponse(renderAdminHtml(), 200, "text/html; charset=utf-8");
      }

      if (pathname.startsWith("/api/admin/")) {
        return handleAdminApi(request, env, pathname);
      }

      if (pathname === "/api/verify") {
        if (request.method !== "POST" && request.method !== "GET") {
          return jsonResponse({ ok: false, error: "Method not allowed" }, 405);
        }
        return handleVerify(request, env, ctx);
      }

      if (pathname === "/api/bundle" && request.method === "GET") {
        return handleApiBundle(request, env, ctx);
      }

      if (pathname === "/api/manifest" && request.method === "GET") {
        return handleApiManifest(request, env, ctx);
      }

      if (pathname === "/api/index.xml" && request.method === "GET") {
        return handleApiIndexXml(request, env, ctx);
      }

      // Public key-free ReaPack release channel (works with workers.dev or custom domain)
      if ((pathname === "/index.xml" || pathname === "/release/index.xml") && request.method === "GET") {
        return handlePublicReleaseIndex(request, env);
      }

      // Public key-free release file proxy: /r/<COMMIT_OR_MAIN_REF>/<PATH...> (staging blocked)
      const publicFileMatch = pathname.match(/^\/r\/([^/]+)\/(.+)$/);
      if (publicFileMatch && request.method === "GET") {
        return handlePublicReleaseFile(
          env,
          decodeURIComponent(publicFileMatch[1]),
          publicFileMatch[2]
        );
      }

      // ReaPack Staging index: /s/<LICENSE_KEY>/index.xml (Owner pre-release testing only)
      const stagingMatch = pathname.match(/^\/s\/([^/]+)\/index\.xml$/);
      if (stagingMatch && request.method === "GET") {
        return handleIndexXml(request, env, ctx, decodeURIComponent(stagingMatch[1]), "staging");
      }

      // ReaPack file proxy: /f/<LICENSE_KEY>/<COMMIT_OR_REF>/<PATH...> (Owner staging only)
      const fileMatch = pathname.match(/^\/f\/([^/]+)\/([^/]+)\/(.+)$/);
      if (fileMatch && request.method === "GET") {
        return handleFileProxy(
          env,
          ctx,
          decodeURIComponent(fileMatch[1]),
          decodeURIComponent(fileMatch[2]),
          fileMatch[3]
        );
      }

      return textResponse(
        "JKK ReaTools 전용 서버입니다. 인증된 라이선스 키가 필요합니다. (문의: junkikim.sound@gmail.com)",
        403
      );
    } catch (err) {
      console.error(JSON.stringify({ event: "unhandled_error", error: String(err) }));
      return jsonResponse({ ok: false, error: "Internal server error" }, 500);
    }
  },
};
