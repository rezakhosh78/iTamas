/**
 * iTamas Remote Relay — Cloudflare Worker (v1.1.4)
 * Zero-Import Single-File Dual-Mode Relay (Durable Object OR Copy-Paste Worker.js + KV)
 *
 * Works in TWO zero-terminal ways on the Cloudflare Free Plan:
 *   1) 1-Click "Deploy to Cloudflare" / GitHub Import (Recommended for Voice Calls + SMS):
 *      Automatically binds the free SQLite Durable Object (`RELAY_ROOM`) with WebSocket
 *      Hibernation so two-way voice audio and SMS work reliably across any ISP/datacenter.
 *   2) Direct Dashboard Copy-Paste (`worker.js` + KV Namespace, zero GitHub / zero CLI):
 *      Paste this exact file into Cloudflare Dashboard -> Edit Code and bind any KV
 *      namespace (e.g., `ITAMAS_KV`). Automatically switches to Direct Isolate + KV mode.
 *
 * End-to-End Privacy:
 *   All voice frames (G.711 mu-law), SMS, metrics, and commands are AES-256-GCM
 *   encrypted on Android and iPhone before leaving either phone.
 */

const OFFLINE_ALERT_COOLDOWN_MS = 10_000;
const PENDING_EVENT_TTL_MS = 45_000;
const ROOM_PATTERN = /^[A-Za-z0-9_-]{4,64}$/;
const KV_PRESENCE_TTL_SEC = 90;
const KV_MAILBOX_TTL_SEC = 60;
const KV_POLL_INTERVAL_MS = 2_500;

/** Auto-detect any bound Cloudflare KV namespace (ITAMAS_KV, KV, or custom name). */
function findKvNamespace(env) {
  if (!env) return null;
  if (env.ITAMAS_KV && typeof env.ITAMAS_KV.get === "function" && typeof env.ITAMAS_KV.put === "function") {
    return env.ITAMAS_KV;
  }
  if (env.KV && typeof env.KV.get === "function" && typeof env.KV.put === "function") {
    return env.KV;
  }
  for (const key of Object.keys(env)) {
    const val = env[key];
    if (val && typeof val === "object" && typeof val.get === "function" && typeof val.put === "function" && typeof val.delete === "function") {
      return val;
    }
  }
  return null;
}

function getLocalRooms() {
  if (!globalThis.__ITAMAS_LOCAL_ROOMS) {
    globalThis.__ITAMAS_LOCAL_ROOMS = new Map();
  }
  return globalThis.__ITAMAS_LOCAL_ROOMS;
}

function getLocalRoom(roomId) {
  const rooms = getLocalRooms();
  let room = rooms.get(roomId);
  if (!room) {
    room = {
      android: null,
      ios: null,
      barkConfig: null,
      pendingEvent: null,
      lastAlertAt: new Map(),
    };
    rooms.set(roomId, room);
  }
  return room;
}

async function sendBarkAlert(effectiveBark, hint) {
  const cleaned = (effectiveBark || "").trim().replace(/\/+$/, "");
  if (!cleaned) return;
  const isCall = hint === "incoming_call";
  const title = isCall ? "iTamas · تماس ورودی جدید" : "iTamas · پیامک جدید";
  const body = isCall
    ? "یک تماس ورودی روی گوشی اندروید دارید. برای پاسخ، iTamas را باز کنید."
    : "یک پیامک جدید روی گوشی اندروید دریافت شد. برای مشاهده، iTamas را باز کنید.";

  try {
    await fetch(cleaned, {
      method: "POST",
      headers: { "Content-Type": "application/json; charset=utf-8" },
      body: JSON.stringify({
        title,
        body,
        group: "iTamas",
        level: isCall ? "timeSensitive" : "active",
        sound: isCall ? "ringtone" : "minuet",
      }),
    });
  } catch (_) {}
}

function parseWakeHint(rawText) {
  try {
    const obj = JSON.parse(rawText);
    if (obj && typeof obj.wake_hint === "string") return obj.wake_hint;
  } catch (_) {}
  return "";
}

function buildStatusPageHtml(info) {
  const isDO = info.mode === "durable_object";
  const isKV = info.mode === "worker_kv";
  const modeLabelFa = isDO
    ? "حالت کامل (Durable Object) — بهترین حالت برای تماس صوتی و پیامک"
    : isKV
      ? "حالت کپی‌پیست (Worker.js + KV) — فعال"
      : "حالت حافظه موقت (Worker Memory) — پیشنهاد: KV یا نصب ۱-کلیک را متصل کنید";
  const badgeBg = isDO ? "#16a34a" : isKV ? "#2563eb" : "#d97706";
  return `<!doctype html>
<html lang="fa" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>iTamas Remote Relay — Cloudflare Worker</title>
<style>
  body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0b1220;color:#e5e7eb;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;padding:20px}
  .card{max-width:520px;width:100%;background:#111b2e;border:1px solid #1f2e4d;border-radius:20px;padding:24px;box-shadow:0 20px 50px rgba(0,0,0,.4)}
  .badge{display:inline-block;padding:6px 12px;border-radius:999px;font-size:13px;font-weight:700;background:${badgeBg};color:#fff;margin-bottom:14px}
  h1{margin:0 0 8px;font-size:20px}
  p{margin:8px 0;color:#9ca3af;line-height:1.7;font-size:14px}
  .box{margin-top:14px;background:#0a101d;border:1px solid #1f2e4d;border-radius:12px;padding:12px;font-size:13px;line-height:1.8}
  code{direction:ltr;display:inline-block;background:#17233b;padding:2px 6px;border-radius:6px;color:#93c5fd}
</style>
</head>
<body>
  <div class="card">
    <div class="badge">آنلاین و آماده اتصال ✓</div>
    <h1>سرور ریموت iTamas روی Cloudflare Worker</h1>
    <p>${modeLabelFa}</p>
    <div class="box">
      <div><strong>نسخه:</strong> <code>${info.version}</code></div>
      <div><strong>موتور فعال:</strong> <code>${info.mode}</code></div>
      <div><strong>Durable Object:</strong> <code>${info.durable_object_bound ? "متصل" : "غیرفعال"}</code></div>
      <div><strong>Workers KV:</strong> <code>${info.kv_bound ? "متصل" : "غیرفعال"}</code></div>
      <div><strong>توکن امنیتی (AUTH_TOKEN):</strong> <code>${info.auth_token_enabled ? "فعال" : "خاموش"}</code></div>
    </div>
    <p style="margin-top:14px">همین آدرس را در بخش <strong>تنظیمات ← سرور از راه دور (Remote Server) ← ورکر کلادفلر</strong> گوشی اندروید وارد کنید و بارکد QR را در آیفون اسکن نمایید.</p>
  </div>
</body>
</html>`;
}

// =============================================================================
// ENGINE A: Durable Object Room (SQLite + WebSocket Hibernation — Free Plan)
// =============================================================================
export class RelayRoom {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    if (typeof this.ctx.setWebSocketAutoResponse === "function" && typeof WebSocketRequestResponsePair === "function") {
      this.ctx.setWebSocketAutoResponse(
        new WebSocketRequestResponsePair('{"relay_ping":true}', '{"relay_pong":true}')
      );
    }
  }

  getOpenSockets(role, excludeWs = null) {
    return this.ctx
      .getWebSockets(role)
      .filter((s) => s !== excludeWs && s.readyState === 1);
  }

  async notifyPresence(roomId, excludeWs = null) {
    const androidSockets = this.getOpenSockets("android", excludeWs);
    const iosSockets = this.getOpenSockets("ios", excludeWs);
    const androidOnline = androidSockets.length > 0;
    const iosOnline = iosSockets.length > 0;

    const msg = JSON.stringify({
      relay_event: "peer_status",
      android_online: androidOnline,
      ios_online: iosOnline,
      ts: Date.now(),
    });

    for (const s of androidSockets) {
      try { s.send(msg); } catch (_) {}
    }
    for (const s of iosSockets) {
      try { s.send(msg); } catch (_) {}
    }

    if (iosOnline) {
      try {
        const pending = await this.ctx.storage.get("pending_event");
        if (pending) {
          await this.ctx.storage.delete("pending_event");
          if (Date.now() < pending.expiresAt && typeof pending.text === "string") {
            for (const s of iosSockets) {
              try { s.send(pending.text); } catch (_) {}
            }
          }
        }
      } catch (_) {}
    }
  }

  async notifyIosOfflineWake(roomId, rawText) {
    const hint = parseWakeHint(rawText);
    if (!hint) return;

    if (hint === "incoming_call" || hint === "incoming_sms") {
      try {
        await this.ctx.storage.put("pending_event", {
          text: rawText,
          expiresAt: Date.now() + PENDING_EVENT_TTL_MS,
        });
      } catch (_) {}
    }

    let effectiveBark = "";
    try {
      const cfg = await this.ctx.storage.get("bark_config");
      if (cfg) {
        effectiveBark = cfg.enabled ? cfg.url : "";
      } else {
        effectiveBark = (this.env.BARK_URL || "").trim();
      }
    } catch (_) {
      effectiveBark = (this.env.BARK_URL || "").trim();
    }
    if (!effectiveBark) return;

    const cooldownKey = `last_alert_${hint}`;
    const now = Date.now();
    try {
      const prev = (await this.ctx.storage.get(cooldownKey)) || 0;
      if (now - prev < OFFLINE_ALERT_COOLDOWN_MS) return;
      await this.ctx.storage.put(cooldownKey, now);
    } catch (_) {}

    await sendBarkAlert(effectiveBark, hint);
  }

  async fetch(request) {
    const upgradeHeader = (request.headers.get("Upgrade") || "").toLowerCase();
    if (upgradeHeader !== "websocket") {
      return new Response("Expected Upgrade: websocket", { status: 426 });
    }

    const url = new URL(request.url);
    const room = (url.searchParams.get("room") || "").trim();
    const role = (url.searchParams.get("role") || "").trim().toLowerCase();
    if (!ROOM_PATTERN.test(room) || (role !== "android" && role !== "ios")) {
      return new Response("Invalid room or role", { status: 400 });
    }

    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);

    for (const existing of this.ctx.getWebSockets(role)) {
      try {
        existing.close(4000, "Replaced by newer connection");
      } catch (_) {}
    }

    this.ctx.acceptWebSocket(server, [role]);
    server.serializeAttachment({ room, role, joinedAt: Date.now() });

    await this.notifyPresence(room, null);
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws, message) {
    const tags = this.ctx.getTags(ws);
    const att = ws.deserializeAttachment() || {};
    const role = tags[0] || att.role;
    const roomId = att.room || "default";
    if (role !== "android" && role !== "ios") return;

    const partnerRole = role === "android" ? "ios" : "android";

    if (typeof message !== "string") {
      const partners = this.getOpenSockets(partnerRole);
      for (const partner of partners) {
        try { partner.send(message); } catch (_) {}
      }
      return;
    }

    if (message === '{"relay_ping":true}' || message === "ping") {
      try { ws.send(JSON.stringify({ relay_pong: true, ts: Date.now() })); } catch (_) {}
      return;
    }

    if (message.startsWith('{"relay_config":')) {
      try {
        const cfg = JSON.parse(message).relay_config;
        if (cfg && typeof cfg.bark_url === "string") {
          const cleaned = cfg.bark_url.trim().replace(/\/+$/, "");
          const enabled = cfg.bark_enabled !== false && /^https?:\/\/.{4,256}$/i.test(cleaned);
          await this.ctx.storage.put("bark_config", { enabled, url: cleaned });
        }
      } catch (_) {}
      return;
    }

    const partners = this.getOpenSockets(partnerRole);
    if (partners.length > 0) {
      for (const partner of partners) {
        try { partner.send(message); } catch (_) {}
      }
    } else {
      try {
        ws.send(JSON.stringify({
          relay_event: "peer_offline",
          target: partnerRole,
          ts: Date.now(),
        }));
      } catch (_) {}
      if (role === "android") {
        await this.notifyIosOfflineWake(roomId, message);
      }
    }
  }

  async webSocketClose(ws, code, reason) {
    try { ws.close(code || 1000, reason || ""); } catch (_) {}
    const att = ws.deserializeAttachment() || {};
    await this.notifyPresence(att.room || "default", ws);
  }

  async webSocketError(ws) {
    try { ws.close(1011, "WebSocket error"); } catch (_) {}
    const att = ws.deserializeAttachment() || {};
    await this.notifyPresence(att.room || "default", ws);
  }
}

// =============================================================================
// ENGINE B: Direct Copy-Paste Worker.js + KV Mode (Zero CLI / Zero GitHub)
// =============================================================================
async function handleDirectWebSocket(roomId, role, env, kv) {
  const pair = new WebSocketPair();
  const [client, server] = Object.values(pair);
  server.accept();

  const partnerRole = role === "android" ? "ios" : "android";
  const room = getLocalRoom(roomId);
  const prev = room[role];
  if (prev && prev !== server) {
    try { prev.close(4000, "Replaced by newer connection"); } catch (_) {}
  }
  room[role] = server;

  const presenceKeySelf = `p:${roomId}:${role}`;
  const presenceKeyPartner = `p:${roomId}:${partnerRole}`;
  const mailboxKeySelf = `m:${roomId}:${role}`;
  const mailboxKeyPartner = `m:${roomId}:${partnerRole}`;
  const barkKey = `b:${roomId}`;
  const pendingKey = `w:${roomId}`;
  const seenMsgIds = new Set();
  let closed = false;
  let lastKvPresenceWrite = 0;

  async function writePresence(force = false) {
    if (!kv || closed) return;
    const now = Date.now();
    if (!force && now - lastKvPresenceWrite < 45_000) return;
    lastKvPresenceWrite = now;
    try {
      await kv.put(presenceKeySelf, String(now), { expirationTtl: KV_PRESENCE_TTL_SEC });
    } catch (_) {}
  }

  async function isPartnerOnline() {
    const localPartner = room[partnerRole];
    if (localPartner && localPartner.readyState === 1) return true;
    if (!kv) return false;
    try {
      const tsStr = await kv.get(presenceKeyPartner);
      if (!tsStr) return false;
      const ts = Number(tsStr);
      return Number.isFinite(ts) && (Date.now() - ts) < (KV_PRESENCE_TTL_SEC * 1000);
    } catch (_) {
      return false;
    }
  }

  async function emitPresence() {
    const localAndroid = !!(room.android && room.android.readyState === 1);
    const localIos = !!(room.ios && room.ios.readyState === 1);
    let androidOnline = localAndroid;
    let iosOnline = localIos;
    if (!androidOnline && role === "ios") androidOnline = await isPartnerOnline();
    if (!iosOnline && role === "android") iosOnline = await isPartnerOnline();

    const msg = JSON.stringify({
      relay_event: "peer_status",
      android_online: androidOnline,
      ios_online: iosOnline,
      ts: Date.now(),
    });
    if (room.android && room.android.readyState === 1) {
      try { room.android.send(msg); } catch (_) {}
    }
    if (room.ios && room.ios.readyState === 1) {
      try { room.ios.send(msg); } catch (_) {}
    }

    if (role === "ios") {
      if (room.pendingEvent && Date.now() < room.pendingEvent.expiresAt) {
        const txt = room.pendingEvent.text;
        room.pendingEvent = null;
        try { server.send(txt); } catch (_) {}
      } else if (kv) {
        try {
          const raw = await kv.get(pendingKey);
          if (raw) {
            await kv.delete(pendingKey);
            const obj = JSON.parse(raw);
            if (obj && Date.now() < obj.expiresAt && typeof obj.text === "string") {
              try { server.send(obj.text); } catch (_) {}
            }
          }
        } catch (_) {}
      }
    }
  }

  await writePresence(true);
  await emitPresence();

  // Cross-isolate KV mailbox reader (only touches KV reads when partner isn't in same isolate)
  let pollTimer = null;
  if (kv) {
    pollTimer = setInterval(async () => {
      if (closed || server.readyState !== 1) return;
      await writePresence(false);
      const localPartner = room[partnerRole];
      if (localPartner && localPartner.readyState === 1) return;
      try {
        const raw = await kv.get(mailboxKeySelf);
        if (!raw) return;
        const packet = JSON.parse(raw);
        if (!packet || !Array.isArray(packet.items)) return;
        for (const item of packet.items) {
          if (!item || !item.id || seenMsgIds.has(item.id)) continue;
          seenMsgIds.add(item.id);
          if (seenMsgIds.size > 100) {
            const first = seenMsgIds.values().next().value;
            seenMsgIds.delete(first);
          }
          if (typeof item.text === "string") {
            try { server.send(item.text); } catch (_) {}
          }
        }
      } catch (_) {}
    }, KV_POLL_INTERVAL_MS);
  }

  server.addEventListener("message", async (event) => {
    const data = event.data;
    const localPartner = room[partnerRole];

    // Binary voice audio frames (fast in-memory path)
    if (typeof data !== "string") {
      if (localPartner && localPartner.readyState === 1) {
        try { localPartner.send(data); } catch (_) {}
      }
      return;
    }

    if (data === '{"relay_ping":true}' || data === "ping") {
      try { server.send(JSON.stringify({ relay_pong: true, ts: Date.now() })); } catch (_) {}
      return;
    }

    if (data.startsWith('{"relay_config":')) {
      try {
        const cfg = JSON.parse(data).relay_config;
        if (cfg && typeof cfg.bark_url === "string") {
          const cleaned = cfg.bark_url.trim().replace(/\/+$/, "");
          const enabled = cfg.bark_enabled !== false && /^https?:\/\/.{4,256}$/i.test(cleaned);
          room.barkConfig = { enabled, url: cleaned };
          if (kv) {
            await kv.put(barkKey, JSON.stringify(room.barkConfig));
          }
        }
      } catch (_) {}
      return;
    }

    // Fast path: partner connected in the same Worker isolate
    if (localPartner && localPartner.readyState === 1) {
      try { localPartner.send(data); } catch (_) {}
      return;
    }

    // Cross-isolate KV fallback for SMS/signaling/commands when partner is online elsewhere
    const partnerUp = await isPartnerOnline();
    if (partnerUp && kv) {
      try {
        let items = [];
        const existingRaw = await kv.get(mailboxKeyPartner);
        if (existingRaw) {
          const parsed = JSON.parse(existingRaw);
          if (parsed && Array.isArray(parsed.items)) {
            const cutoff = Date.now() - 30_000;
            items = parsed.items.filter((x) => x && x.ts > cutoff).slice(-9);
          }
        }
        items.push({ id: `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`, ts: Date.now(), text: data });
        await kv.put(mailboxKeyPartner, JSON.stringify({ items }), { expirationTtl: KV_MAILBOX_TTL_SEC });
        return;
      } catch (_) {}
    }

    // Partner offline -> notify sender + trigger Bark wake alert if applicable
    try {
      server.send(JSON.stringify({
        relay_event: "peer_offline",
        target: partnerRole,
        ts: Date.now(),
      }));
    } catch (_) {}

    if (role === "android") {
      const hint = parseWakeHint(data);
      if (hint) {
        const pendingObj = { text: data, expiresAt: Date.now() + PENDING_EVENT_TTL_MS };
        if (hint === "incoming_call" || hint === "incoming_sms") {
          room.pendingEvent = pendingObj;
          if (kv) {
            try { await kv.put(pendingKey, JSON.stringify(pendingObj), { expirationTtl: 60 }); } catch (_) {}
          }
        }
        let effectiveBark = "";
        if (room.barkConfig) {
          effectiveBark = room.barkConfig.enabled ? room.barkConfig.url : "";
        } else if (kv) {
          try {
            const rawCfg = await kv.get(barkKey);
            if (rawCfg) {
              const parsed = JSON.parse(rawCfg);
              effectiveBark = parsed && parsed.enabled ? parsed.url : "";
            }
          } catch (_) {}
        }
        if (!effectiveBark) effectiveBark = (env.BARK_URL || "").trim();
        const now = Date.now();
        const prevAlert = room.lastAlertAt.get(hint) || 0;
        if (effectiveBark && now - prevAlert >= OFFLINE_ALERT_COOLDOWN_MS) {
          room.lastAlertAt.set(hint, now);
          await sendBarkAlert(effectiveBark, hint);
        }
      }
    }
  });

  const cleanup = async () => {
    if (closed) return;
    closed = true;
    if (pollTimer) clearInterval(pollTimer);
    if (room[role] === server) room[role] = null;
    if (kv) {
      try { await kv.delete(presenceKeySelf); } catch (_) {}
    }
    if (!room.android && !room.ios) {
      getLocalRooms().delete(roomId);
    } else {
      await emitPresence();
    }
  };

  server.addEventListener("close", cleanup);
  server.addEventListener("error", cleanup);

  return new Response(null, { status: 101, webSocket: client });
}

// =============================================================================
// Worker Entry Point
// =============================================================================
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const upgradeHeader = (request.headers.get("Upgrade") || "").toLowerCase();
    const hasDO = !!(env && env.RELAY_ROOM && typeof env.RELAY_ROOM.idFromName === "function");
    const kv = findKvNamespace(env);
    const mode = hasDO ? "durable_object" : (kv ? "worker_kv" : "worker_memory");

    if (upgradeHeader !== "websocket") {
      if (url.pathname === "/" || url.pathname === "/health") {
        const info = {
          ok: true,
          service: "iTamas Remote Relay (Cloudflare Worker)",
          version: "1.1.4",
          mode,
          durable_object_bound: hasDO,
          kv_bound: !!kv,
          auth_token_enabled: !!((env && env.AUTH_TOKEN) || "").trim(),
          ts: Date.now(),
        };
        const wantsJson =
          url.pathname === "/health" ||
          (request.headers.get("Accept") || "").includes("application/json");
        if (wantsJson) {
          return new Response(JSON.stringify(info), {
            status: 200,
            headers: {
              "Content-Type": "application/json; charset=utf-8",
              "Cache-Control": "no-store",
            },
          });
        }
        return new Response(buildStatusPageHtml(info), {
          status: 200,
          headers: {
            "Content-Type": "text/html; charset=utf-8",
            "Cache-Control": "no-store",
          },
        });
      }
      return new Response('{"ok":false,"error":"not_found"}', {
        status: 404,
        headers: { "Content-Type": "application/json; charset=utf-8" },
      });
    }

    const expectedToken = ((env && env.AUTH_TOKEN) || "").trim();
    if (expectedToken) {
      const provided = (
        url.searchParams.get("token") ||
        request.headers.get("x-itamas-token") ||
        ""
      ).trim();
      if (provided !== expectedToken) {
        return new Response("Unauthorized", { status: 401 });
      }
    }

    const rawRoom = (url.searchParams.get("room") || "").trim();
    const role = (url.searchParams.get("role") || "").trim().toLowerCase();
    if (!ROOM_PATTERN.test(rawRoom) || (role !== "android" && role !== "ios")) {
      return new Response("Bad Request: missing or invalid room/role", { status: 400 });
    }

    // Engine A: Durable Object (1-Click Deploy / GitHub Import)
    if (hasDO) {
      const id = env.RELAY_ROOM.idFromName(rawRoom);
      const stub = env.RELAY_ROOM.get(id);
      return stub.fetch(request);
    }

    // Engine B: Direct Copy-Paste Worker.js + KV Mode
    return handleDirectWebSocket(rawRoom, role, env || {}, kv);
  },
};
