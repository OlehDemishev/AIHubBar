// The shared bot's Worker (docs/specs/SPEC-telegram.md §7): routes the requests to the one `Hub` Durable Object, which
// keeps the Macs' WebSockets with the Hibernation API. The logic lives in `hub.js`.
//
//   POST /telegram        Telegram's webhook (secret header checked)
//   POST /v1/devices      a Mac registers: {name} → {device_id, device_key}
//   GET  /v1/connect      a Mac's WebSocket (Authorization: Bearer <device_key>)
//   POST /admin/setup     once after a deploy (Authorization: Bearer <ADMIN_SECRET>)
//   GET  /app             the Mini App (§10); POST /v1/app its calls ({initData, action, params})

import { DurableObject } from "cloudflare:workers";
import { HubCore, sha256, timingSafeEqual } from "./hub.js";
import APP_HTML from "./app.html";

/** Bodies past these are refused: Telegram's updates are small, a Mac's and the Mini App's smaller. */
const MAX_UPDATE_BYTES = 1024 * 1024;
const MAX_BODY_BYTES = 64 * 1024;

/** A secret header compared in constant time (as digests, so the length doesn't show either); a missing one fails. */
async function sameSecret(given, secret) {
  if (!secret || !given) return false;
  return timingSafeEqual(await sha256(given), await sha256(secret));
}

/** The body as JSON, or null when it is too large or not JSON. */
async function readJSON(request, limit) {
  if (Number(request.headers.get("Content-Length") || 0) > limit) return null;
  const body = await request.text().catch(() => "");
  if (body.length > limit) return null;
  try { return JSON.parse(body); } catch { return null; }
}

/** The Mini App's CSP names its one inline script by hash, so no other inline script runs. */
let appCSP;
async function contentPolicy() {
  appCSP ??= (async () => {
    const script = APP_HTML.match(/<script>([\s\S]*?)<\/script>/)?.[1] ?? "";
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(script));
    const hash = btoa(String.fromCharCode(...new Uint8Array(digest)));
    return `default-src 'none'; script-src 'sha256-${hash}' https://telegram.org; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors https://web.telegram.org https://*.telegram.org`;
  })();
  return appCSP;
}

/** Personal data: never kept by a cache, never sniffed. */
const PRIVATE = { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" };

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const hub = env.HUB.get(env.HUB.idFromName("hub"));
    if (url.pathname === "/telegram" && request.method === "POST") {
      if (!(await sameSecret(request.headers.get("X-Telegram-Bot-Api-Secret-Token"), env.WEBHOOK_SECRET))) {
        return new Response("forbidden", { status: 403 });
      }
      return hub.fetch(request);
    }
    if (url.pathname === "/admin/setup" && request.method === "POST") {
      if (!(await sameSecret(request.headers.get("Authorization"), env.ADMIN_SECRET && `Bearer ${env.ADMIN_SECRET}`))) {
        return new Response("forbidden", { status: 403 });
      }
      return hub.fetch(request);
    }
    if (url.pathname === "/app" && request.method === "GET") {
      return new Response(APP_HTML, {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "no-cache",
          // Telegram's web clients show the Mini App in a frame; its apps in a web view of their own.
          "Content-Security-Policy": await contentPolicy(),
          "X-Content-Type-Options": "nosniff",
          "Referrer-Policy": "no-referrer",
        },
      });
    }
    if ((url.pathname === "/v1/devices" && request.method === "POST") || url.pathname === "/v1/connect"
        || (url.pathname === "/v1/app" && request.method === "POST")) {
      return hub.fetch(request);
    }
    return new Response("AI Hub Bar Telegram relay", { status: url.pathname === "/" ? 200 : 404 });
  },
};

export class Hub extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    // Keep-alive pings from the Macs are answered without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
    this.core = new HubCore({
      storage: ctx.storage,
      telegram: async (method, params) => {
        try {
          const response = await fetch(`https://api.telegram.org/bot${env.BOT_TOKEN}/${method}`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(params),
          });
          const body = await response.json().catch(() => null);
          if (!response.ok) console.log(`Telegram ${method}: HTTP ${response.status}`);
          return { status: response.status, body };
        } catch {
          console.log(`Telegram ${method}: failed`);
          return { status: 0, body: null };
        }
      },
      sockets: {
        send: (deviceId, message) => {
          const sockets = ctx.getWebSockets(deviceId);
          for (const socket of sockets) {
            try { socket.send(JSON.stringify(message)); } catch { /* closing */ }
          }
          return sockets.length > 0;
        },
      },
      random: (n) => crypto.getRandomValues(new Uint8Array(n)),
      botToken: env.BOT_TOKEN,
      siteURL: env.SITE_URL || "https://github.com/OlehDemishev/AIHubBar",
    });
  }

  async fetch(request) {
    // The hourly sweep of what ran out (HubCore.sweep): set once, and again by each alarm.
    if (!(await this.ctx.storage.getAlarm())) await this.ctx.storage.setAlarm(Date.now() + 60 * 60 * 1000);
    const url = new URL(request.url);
    switch (url.pathname) {
      case "/telegram": {
        const update = await readJSON(request, MAX_UPDATE_BYTES);
        if (update) await this.core.onUpdate(update);
        return new Response("ok");
      }
      case "/v1/devices": {
        const body = await readJSON(request, MAX_BODY_BYTES);
        if (!body) return new Response("bad request", { status: 400 });
        const device = await this.core.register(body.name, request.headers.get("CF-Connecting-IP") || "");
        if (!device) return new Response("too many", { status: 429, headers: { "Retry-After": "3600" } });
        return Response.json(device, { headers: PRIVATE });
      }
      case "/v1/connect": {
        if (request.headers.get("Upgrade") !== "websocket") return new Response("expected a WebSocket", { status: 426 });
        const deviceId = await this.core.authenticate(request.headers.get("Authorization"));
        if (!deviceId) return new Response("unknown device", { status: 401 });
        const [client, server] = Object.values(new WebSocketPair());
        // One socket per Mac: a reconnect replaces the old one.
        for (const old of this.ctx.getWebSockets(deviceId)) old.close(1000, "replaced");
        this.ctx.acceptWebSocket(server, [deviceId]);
        for (const message of await this.core.onConnect(deviceId)) server.send(JSON.stringify(message));
        return new Response(null, { status: 101, webSocket: client });
      }
      case "/v1/app": {
        const body = await readJSON(request, MAX_BODY_BYTES);
        if (!body) return Response.json({ error: "bad request" }, { status: 400, headers: PRIVATE });
        const result = await this.core.app(body.initData, body.action, body.params);
        return Response.json(result.body, { status: result.status, headers: PRIVATE });
      }
      case "/admin/setup":
        return Response.json(await this.core.setup(`${url.origin}/telegram`, this.env.WEBHOOK_SECRET, `${url.origin}/app`));
      default:
        return new Response("not found", { status: 404 });
    }
  }

  async alarm() {
    await this.core.sweep();
    await this.ctx.storage.setAlarm(Date.now() + 60 * 60 * 1000);
  }

  async webSocketMessage(socket, data) {
    const [deviceId] = this.ctx.getTags(socket);
    let message;
    try { message = JSON.parse(typeof data === "string" ? data : new TextDecoder().decode(data)); } catch { return; }
    for (const reply of await this.core.onMessage(deviceId, message)) socket.send(JSON.stringify(reply));
  }

  async webSocketClose(socket, code) {
    try { socket.close(code, "bye"); } catch { /* already closed */ }
  }
}
