#!/usr/bin/env node
/**
 * iTamas Remote Relay Server (v1.1.4)
 * Zero-dependency Node.js RFC 6455 WebSocket + HTTP Health Relay.
 *
 * Bridges an Android host ("android") and an iPhone client ("ios") inside a shared room.
 * All application payloads are AES-256-GCM end-to-end encrypted by the devices before
 * leaving either phone — this relay only forwards opaque frames between paired peers
 * and never stores calls, SMS messages, or keys on disk.
 *
 * Usage:
 *   PORT=8787 node server.js
 *   PORT=8787 AUTH_TOKEN=optional-server-secret node server.js
 */

'use strict';

const http = require('http');
const https = require('https');
const crypto = require('crypto');
const { URL } = require('url');

const PORT = parseInt(process.env.PORT || '8787', 10);
const HOST = process.env.HOST || '0.0.0.0';
const AUTH_TOKEN = (process.env.AUTH_TOKEN || '').trim();
const BARK_URL = (process.env.BARK_URL || '').trim(); // e.g. https://api.day.app/YOUR_KEY
const OFFLINE_ALERT_COOLDOWN_MS = 10_000;
const PENDING_CALL_TTL_MS = 45_000;
const lastOfflineAlertByRoom = new Map();
const roomBarkConfig = new Map(); // roomId -> { enabled: boolean, url: string }
const pendingRoomEvents = new Map(); // roomId -> { text: string, expiresAt: number }

const MAX_FRAME_BYTES = 2 * 1024 * 1024; // 2 MB safety cap
const PING_INTERVAL_MS = 20_000;
const STALE_TIMEOUT_MS = 65_000;

// rooms: Map<roomId, { android: Peer|null, ios: Peer|null, createdAt: number }>
const rooms = new Map();
let totalConnections = 0;
let totalForwardedFrames = 0;

function nowIso() {
  return new Date().toISOString();
}

function log(msg) {
  console.log(`[${nowIso()}] ${msg}`);
}

/** Encode a single unmasked server->client RFC 6455 WebSocket frame. */
function encodeWsFrame(opcode, payloadBuf) {
  const payload = Buffer.isBuffer(payloadBuf) ? payloadBuf : Buffer.from(payloadBuf || '');
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.allocUnsafe(2);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.allocUnsafe(4);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.allocUnsafe(10);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = 127;
    header.writeUInt32BE(0, 2);
    header.writeUInt32BE(len, 6);
  }
  return Buffer.concat([header, payload]);
}

class Peer {
  constructor(socket, roomId, role) {
    this.socket = socket;
    this.roomId = roomId;
    this.role = role; // 'android' | 'ios'
    this.buffer = Buffer.alloc(0);
    this.fragments = [];
    this.fragmentOpcode = 0;
    this.closed = false;
    this.lastSeen = Date.now();
  }

  sendText(str) {
    if (this.closed || this.socket.destroyed) return false;
    try {
      this.socket.write(encodeWsFrame(0x1, Buffer.from(str, 'utf8')));
      return true;
    } catch (_) {
      this.close();
      return false;
    }
  }

  sendBinary(buf) {
    if (this.closed || this.socket.destroyed) return false;
    try {
      this.socket.write(encodeWsFrame(0x2, buf));
      return true;
    } catch (_) {
      this.close();
      return false;
    }
  }

  sendPing() {
    if (this.closed || this.socket.destroyed) return;
    try {
      this.socket.write(encodeWsFrame(0x9, Buffer.from('hb')));
    } catch (_) {
      this.close();
    }
  }

  sendPong(payload) {
    if (this.closed || this.socket.destroyed) return;
    try {
      this.socket.write(encodeWsFrame(0xA, payload));
    } catch (_) {
      this.close();
    }
  }

  close(code = 1000, reason = '') {
    if (this.closed) return;
    this.closed = true;
    try {
      const rBuf = Buffer.from(reason, 'utf8');
      const body = Buffer.allocUnsafe(2 + rBuf.length);
      body.writeUInt16BE(code, 0);
      rBuf.copy(body, 2);
      this.socket.write(encodeWsFrame(0x8, body));
    } catch (_) {}
    try {
      this.socket.destroy();
    } catch (_) {}
  }
}

function getPeerPartner(peer) {
  const room = rooms.get(peer.roomId);
  if (!room) return null;
  return peer.role === 'android' ? room.ios : room.android;
}

function notifyPresence(roomId) {
  const room = rooms.get(roomId);
  if (!room) return;
  const androidOnline = !!(room.android && !room.android.closed);
  const iosOnline = !!(room.ios && !room.ios.closed);
  const msg = JSON.stringify({
    relay_event: 'peer_status',
    android_online: androidOnline,
    ios_online: iosOnline,
    ts: Date.now(),
  });
  if (androidOnline) room.android.sendText(msg);
  if (iosOnline) {
    room.ios.sendText(msg);
    const pending = pendingRoomEvents.get(roomId);
    if (pending) {
      pendingRoomEvents.delete(roomId);
      if (Date.now() < pending.expiresAt) {
        room.ios.sendText(pending.text);
      }
    }
  }
}

function sendHttpsPost(targetUrl, headers, bodyStr) {
  try {
    const parsed = new URL(targetUrl);
    const mod = parsed.protocol === 'https:' ? https : http;
    const req = mod.request(
      {
        hostname: parsed.hostname,
        port: parsed.port || (parsed.protocol === 'https:' ? 443 : 80),
        path: parsed.pathname + parsed.search,
        method: 'POST',
        headers: Object.assign({ 'Content-Length': Buffer.byteLength(bodyStr) }, headers),
        timeout: 6000,
      },
      (res) => { res.resume(); }
    );
    req.on('error', () => {});
    req.write(bodyStr);
    req.end();
  } catch (_) {}
}

function notifyIosOfflineWake(roomId, rawText) {
  let hint = '';
  try {
    const obj = JSON.parse(rawText);
    if (obj && typeof obj.wake_hint === 'string') hint = obj.wake_hint;
  } catch (_) {}
  if (!hint) return; // Only alert/cache on real call/SMS events, never on background metrics

  // Cache incoming call/SMS event for 45s so when user taps Bark notification and iTamas cold-starts,
  // RelayServer delivers the ringing call event immediately upon WebSocket handshake!
  if (hint === 'incoming_call' || hint === 'incoming_sms') {
    pendingRoomEvents.set(roomId, {
      text: rawText,
      expiresAt: Date.now() + PENDING_CALL_TTL_MS,
    });
  }

  const cfg = roomBarkConfig.get(roomId);
  let effectiveBark = '';
  if (cfg) {
    effectiveBark = cfg.enabled ? cfg.url : '';
  } else {
    effectiveBark = BARK_URL;
  }
  effectiveBark = (effectiveBark || '').replace(/\/+$/, '');
  if (!effectiveBark) return;

  const now = Date.now();
  const prev = lastOfflineAlertByRoom.get(roomId + ':' + hint) || 0;
  if (now - prev < OFFLINE_ALERT_COOLDOWN_MS) return;
  lastOfflineAlertByRoom.set(roomId + ':' + hint, now);

  const isCall = hint === 'incoming_call';
  const title = isCall ? 'iTamas · تماس ورودی جدید' : 'iTamas · پیامک جدید';
  const body = isCall
    ? 'یک تماس ورودی روی گوشی اندروید دارید. برای پاسخ، iTamas را باز کنید.'
    : 'یک پیامک جدید روی گوشی اندروید دریافت شد. برای مشاهده، iTamas را باز کنید.';

  const payload = JSON.stringify({
    title,
    body,
    group: 'iTamas',
    level: isCall ? 'timeSensitive' : 'active',
    sound: isCall ? 'ringtone' : 'minuet',
  });
  sendHttpsPost(
    effectiveBark,
    { 'Content-Type': 'application/json; charset=utf-8' },
    payload
  );
}

function cleanupPeer(peer) {
  const room = rooms.get(peer.roomId);
  if (room && room[peer.role] === peer) {
    room[peer.role] = null;
    log(`Peer left: room=${peer.roomId} role=${peer.role}`);
    if (!room.android && !room.ios) {
      rooms.delete(peer.roomId);
    } else {
      notifyPresence(peer.roomId);
    }
  }
}

function handleMessage(peer, opcode, payload) {
  peer.lastSeen = Date.now();
  if (opcode === 0x1) {
    const text = payload.toString('utf8');
    // Allow app-level JSON ping/pong without touching partner
    if (text === '{"relay_ping":true}' || text === 'ping') {
      peer.sendText(JSON.stringify({ relay_pong: true, ts: Date.now() }));
      return;
    }
    if (text.startsWith('{"relay_config":')) {
      try {
        const cfg = JSON.parse(text).relay_config;
        if (cfg && typeof cfg.bark_url === 'string') {
          const cleaned = cfg.bark_url.trim().replace(/\/+$/, '');
          const enabled = cfg.bark_enabled !== false && /^https?:\/\/.{4,256}$/i.test(cleaned);
          roomBarkConfig.set(peer.roomId, { enabled, url: cleaned });
          log(`Updated Bark wake config for room=${peer.roomId} enabled=${enabled}`);
        }
      } catch (_) {}
      return;
    }

    const partner = getPeerPartner(peer);
    if (partner && !partner.closed) {
      partner.sendText(text);
      totalForwardedFrames += 1;
    } else {
      peer.sendText(JSON.stringify({
        relay_event: 'peer_offline',
        target: peer.role === 'android' ? 'ios' : 'android',
        ts: Date.now(),
      }));
      if (peer.role === 'android') {
        notifyIosOfflineWake(peer.roomId, text);
      }
    }
  } else if (opcode === 0x2) {
    const partner = getPeerPartner(peer);
    if (partner && !partner.closed) {
      partner.sendBinary(payload);
      totalForwardedFrames += 1;
    }
  }
}

function processBuffer(peer) {
  while (peer.buffer.length >= 2 && !peer.closed) {
    const b0 = peer.buffer[0];
    const b1 = peer.buffer[1];
    const fin = (b0 & 0x80) !== 0;
    const opcode = b0 & 0x0f;
    const masked = (b1 & 0x80) !== 0;
    let payloadLen = b1 & 0x7f;
    let offset = 2;

    if (payloadLen === 126) {
      if (peer.buffer.length < 4) return;
      payloadLen = peer.buffer.readUInt16BE(2);
      offset = 4;
    } else if (payloadLen === 127) {
      if (peer.buffer.length < 10) return;
      const hi = peer.buffer.readUInt32BE(2);
      const lo = peer.buffer.readUInt32BE(6);
      payloadLen = hi * 0x100000000 + lo;
      offset = 10;
    }

    if (payloadLen > MAX_FRAME_BYTES) {
      peer.close(1009, 'Frame too large');
      return;
    }

    const maskLen = masked ? 4 : 0;
    const frameTotal = offset + maskLen + payloadLen;
    if (peer.buffer.length < frameTotal) return;

    let payload = Buffer.allocUnsafe(payloadLen);
    if (masked) {
      const mask = peer.buffer.subarray(offset, offset + 4);
      const raw = peer.buffer.subarray(offset + 4, frameTotal);
      for (let i = 0; i < payloadLen; i++) {
        payload[i] = raw[i] ^ mask[i & 3];
      }
    } else {
      peer.buffer.copy(payload, 0, offset, frameTotal);
    }

    peer.buffer = peer.buffer.subarray(frameTotal);

    if (opcode === 0x8) {
      peer.close(1000, 'bye');
      return;
    } else if (opcode === 0x9) {
      peer.lastSeen = Date.now();
      peer.sendPong(payload);
    } else if (opcode === 0xA) {
      peer.lastSeen = Date.now();
    } else if (opcode === 0x0) {
      peer.fragments.push(payload);
      if (fin) {
        const merged = Buffer.concat(peer.fragments);
        const op = peer.fragmentOpcode;
        peer.fragments = [];
        peer.fragmentOpcode = 0;
        handleMessage(peer, op, merged);
      }
    } else if (opcode === 0x1 || opcode === 0x2) {
      if (fin) {
        handleMessage(peer, opcode, payload);
      } else {
        peer.fragmentOpcode = opcode;
        peer.fragments = [payload];
      }
    }
  }
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  if (url.pathname === '/health' || url.pathname === '/') {
    const body = JSON.stringify({
      ok: true,
      service: 'iTamas Remote Relay',
      version: '1.1.4',
      active_rooms: rooms.size,
      total_connections: totalConnections,
      forwarded_frames: totalForwardedFrames,
      uptime_seconds: Math.floor(process.uptime()),
    });
    res.writeHead(200, {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    });
    res.end(body);
    return;
  }
  res.writeHead(404, { 'Content-Type': 'application/json' });
  res.end('{"ok":false,"error":"not_found"}');
});

server.on('upgrade', (req, socket) => {
  try {
    const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
    const wsKey = req.headers['sec-websocket-key'];
    const upgrade = String(req.headers.upgrade || '').toLowerCase();
    if (!wsKey || upgrade !== 'websocket') {
      socket.write('HTTP/1.1 400 Bad Request\r\n\r\n');
      socket.destroy();
      return;
    }

    if (AUTH_TOKEN) {
      const provided = (url.searchParams.get('token') || req.headers['x-itamas-token'] || '').trim();
      if (provided !== AUTH_TOKEN) {
        socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
        socket.destroy();
        return;
      }
    }

    const rawRoom = (url.searchParams.get('room') || '').trim();
    const role = (url.searchParams.get('role') || '').trim().toLowerCase();
    if (!/^[A-Za-z0-9_-]{4,64}$/.test(rawRoom) || (role !== 'android' && role !== 'ios')) {
      socket.write('HTTP/1.1 400 Bad Request\r\n\r\n');
      socket.destroy();
      return;
    }

    const acceptKey = crypto
      .createHash('sha1')
      .update(wsKey + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
      .digest('base64');

    socket.setNoDelay(true);
    socket.setKeepAlive(true, 15_000);
    socket.write(
      'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${acceptKey}\r\n\r\n`
    );

    totalConnections += 1;
    let room = rooms.get(rawRoom);
    if (!room) {
      room = { android: null, ios: null, createdAt: Date.now() };
      rooms.set(rawRoom, room);
    }

    // Replace stale peer occupying the same role in the room
    const oldPeer = room[role];
    if (oldPeer && !oldPeer.closed) {
      oldPeer.close(4000, 'Replaced by newer connection');
    }

    const peer = new Peer(socket, rawRoom, role);
    room[role] = peer;
    log(`Peer joined: room=${rawRoom} role=${role} (rooms=${rooms.size})`);
    notifyPresence(rawRoom);

    socket.on('data', (chunk) => {
      peer.buffer = Buffer.concat([peer.buffer, chunk]);
      processBuffer(peer);
    });
    socket.on('close', () => cleanupPeer(peer));
    socket.on('error', () => {
      peer.close();
      cleanupPeer(peer);
    });
  } catch (err) {
    log(`Upgrade error: ${err.message}`);
    try { socket.destroy(); } catch (_) {}
  }
});

// Keepalive ping & stale socket reaper
setInterval(() => {
  const now = Date.now();
  for (const room of rooms.values()) {
    for (const role of ['android', 'ios']) {
      const peer = room[role];
      if (!peer) continue;
      if (now - peer.lastSeen > STALE_TIMEOUT_MS) {
        peer.close(4001, 'Idle timeout');
        cleanupPeer(peer);
      } else {
        peer.sendPing();
      }
    }
  }
}, PING_INTERVAL_MS).unref();

server.listen(PORT, HOST, () => {
  log(`iTamas Remote Relay Server v1.1.4 listening on http://${HOST}:${PORT} (ws://<host>:${PORT}/ws?room=<ROOM>&role=android|ios)`);
});
