// Relay mínimo de avisos push de Argos (Cloudflare Worker).
//
// Qué guarda: por dispositivo, su token de APNs y el HASH de un secreto. Nada más: ni
// proyectos, ni servidores, ni contenido de Claude.
// Qué recibe de un servidor del usuario: {kind: "needs"|"done", project?: "nombre"} con el
// secreto del dispositivo. Qué envía a Apple: «<proyecto> te necesita» / «<proyecto>
// terminó» (o un texto genérico si no hay nombre). Nada del contenido de la conversación.
//
// Endpoints:
//   POST   /v1/register   {token, env}            (Authorization: Bearer <REGISTRATION_TOKEN>)
//   POST   /v1/notify     {kind, project?}        (Authorization: Bearer <id>.<secreto>)
//   DELETE /v1/device                              (Authorization: Bearer <id>.<secreto>)
//
// Secretos del Worker: APNS_KEY (contenido del .p8), APNS_KEY_ID, APNS_TEAM_ID,
// REGISTRATION_TOKEN. Variable: APNS_TOPIC. KV: DEVICES.

export const LIMITS = { perMinute: 20, maxProject: 60, maxBody: 2048, maxDevices: 50 }

const encoder = new TextEncoder()
const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } })

export function b64url(bytes) {
  let text = ""
  for (const byte of new Uint8Array(bytes)) text += String.fromCharCode(byte)
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

export async function sha256(text) {
  return b64url(await crypto.subtle.digest("SHA-256", encoder.encode(text)))
}

export function randomToken(bytes = 24) {
  return b64url(crypto.getRandomValues(new Uint8Array(bytes)))
}

/** Comparación en tiempo constante de dos cadenas ya hasheadas. */
export function safeEqual(a, b) {
  if (a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}

export function bearer(request) {
  const header = request.headers.get("authorization") || ""
  return header.startsWith("Bearer ") ? header.slice(7).trim() : ""
}

/** Nombre de proyecto apto para mostrar: una línea, sin controles, acotado. */
export function cleanProject(raw) {
  if (typeof raw !== "string") return ""
  return raw.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim().slice(0, LIMITS.maxProject)
}

/** Carga útil de APNs: solo «proyecto X te necesita / terminó», sin contenido sensible. */
export function buildPayload(kind, project) {
  const name = cleanProject(project)
  const needs = kind === "needs"
  const key = needs ? (name ? "PUSH_NEEDS_PROJECT" : "PUSH_NEEDS") : name ? "PUSH_DONE_PROJECT" : "PUSH_DONE"
  const fallback = needs
    ? name ? `${name} te necesita` : "Un agente te necesita"
    : name ? `${name} terminó` : "Un agente terminó"
  return {
    aps: {
      alert: { "loc-key": key, "loc-args": name ? [name] : [], body: fallback },
      sound: "default",
      "thread-id": name || "argos",
      "interruption-level": needs ? "time-sensitive" : "active",
    },
  }
}

// --- APNs (JWT ES256 con WebCrypto) ---

let cachedJwt = { value: "", issuedAt: 0, keyId: "" }

export async function importApnsKey(pem) {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")
  const raw = Uint8Array.from(atob(body), (c) => c.charCodeAt(0))
  return crypto.subtle.importKey("pkcs8", raw, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"])
}

export async function makeJwt(env, now = Math.floor(Date.now() / 1000)) {
  if (cachedJwt.value && cachedJwt.keyId === env.APNS_KEY_ID && now - cachedJwt.issuedAt < 50 * 60) return cachedJwt.value
  const header = b64url(encoder.encode(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID })))
  const claims = b64url(encoder.encode(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: now })))
  const key = await importApnsKey(env.APNS_KEY)
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(`${header}.${claims}`))
  cachedJwt = { value: `${header}.${claims}.${b64url(signature)}`, issuedAt: now, keyId: env.APNS_KEY_ID }
  return cachedJwt.value
}

export function resetJwtCache() {
  cachedJwt = { value: "", issuedAt: 0, keyId: "" }
}

export async function sendToApns(env, device, payload, fetchImpl = fetch) {
  const host = device.env === "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com"
  const response = await fetchImpl(`https://${host}/3/device/${device.token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${await makeJwt(env)}`,
      "apns-topic": env.APNS_TOPIC,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    },
    body: JSON.stringify(payload),
  })
  if (response.status === 200) return { status: 200, reason: "" }
  let reason = ""
  try { reason = (await response.json()).reason || "" } catch {}
  return { status: response.status, reason }
}

// --- Dispositivos ---

async function authenticate(request, env) {
  const [id, secret] = bearer(request).split(".")
  if (!id || !secret || !/^[A-Za-z0-9_-]{8,64}$/.test(id)) return null
  const stored = await env.DEVICES.get(`dev:${id}`, "json")
  if (!stored || !safeEqual(stored.secretHash, await sha256(secret))) return null
  return { id, device: stored }
}

/** Contador por dispositivo y minuto (KV: aproximado, suficiente para frenar abusos). */
async function underLimit(env, id, now = Date.now()) {
  const key = `rate:${id}:${Math.floor(now / 60000)}`
  const count = parseInt((await env.DEVICES.get(key)) || "0", 10)
  if (count >= LIMITS.perMinute) return false
  await env.DEVICES.put(key, String(count + 1), { expirationTtl: 120 })
  return true
}

async function readJson(request) {
  const text = await request.text()
  if (text.length > LIMITS.maxBody) throw new Error("grande")
  return JSON.parse(text || "{}")
}

export async function handle(request, env, fetchImpl = fetch) {
  const url = new URL(request.url)
  try {
    if (request.method === "POST" && url.pathname === "/v1/register") {
      const given = await sha256(bearer(request))
      if (!env.REGISTRATION_TOKEN || !safeEqual(given, await sha256(env.REGISTRATION_TOKEN))) return json({ error: "no autorizado" }, 401)
      const body = await readJson(request)
      if (typeof body.token !== "string" || !/^[0-9a-fA-F]{32,200}$/.test(body.token)) return json({ error: "token" }, 400)
      const id = randomToken(9)
      const secret = randomToken(24)
      const device = { token: body.token.toLowerCase(), env: body.env === "sandbox" ? "sandbox" : "production", secretHash: await sha256(secret), created: Date.now() }
      await env.DEVICES.put(`dev:${id}`, JSON.stringify(device))
      return json({ id, secret })
    }
    if (request.method === "POST" && url.pathname === "/v1/notify") {
      const auth = await authenticate(request, env)
      if (!auth) return json({ error: "no autorizado" }, 401)
      if (!(await underLimit(env, auth.id))) return json({ error: "demasiados avisos" }, 429)
      const body = await readJson(request)
      if (body.kind !== "needs" && body.kind !== "done") return json({ error: "kind" }, 400)
      const { status, reason } = await sendToApns(env, auth.device, buildPayload(body.kind, body.project), fetchImpl)
      // Token caducado o app desinstalada: se olvida el dispositivo.
      if (status === 410 || (status === 400 && reason === "BadDeviceToken")) await env.DEVICES.delete(`dev:${auth.id}`)
      return json({ ok: status === 200, status }, status === 200 ? 200 : 502)
    }
    if (request.method === "DELETE" && url.pathname === "/v1/device") {
      const auth = await authenticate(request, env)
      if (!auth) return json({ error: "no autorizado" }, 401)
      await env.DEVICES.delete(`dev:${auth.id}`)
      return json({ ok: true })
    }
    return json({ error: "no existe" }, 404)
  } catch {
    return json({ error: "petición no válida" }, 400)
  }
}

export default { fetch: (request, env) => handle(request, env) }
