import test from "node:test"
import assert from "node:assert/strict"
import { generateKeyPairSync, createPublicKey, verify } from "node:crypto"
import { handle, buildPayload, cleanProject, makeJwt, resetJwtCache, b64url, LIMITS } from "../src/index.js"

class FakeKV {
  constructor() { this.map = new Map() }
  async get(key, type) { const v = this.map.get(key); return v === undefined ? null : type === "json" ? JSON.parse(v) : v }
  async put(key, value) { this.map.set(key, value) }
  async delete(key) { this.map.delete(key) }
}

function makeEnv() {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" })
  const pem = privateKey.export({ type: "pkcs8", format: "pem" })
  return { DEVICES: new FakeKV(), APNS_KEY: pem, APNS_KEY_ID: "KEY1234567", APNS_TEAM_ID: "TEAM123456", APNS_TOPIC: "com.iaportafolio.argos", REGISTRATION_TOKEN: "registro-secreto", _pub: createPublicKey(privateKey) }
}

const req = (method, path, { token, body } = {}) =>
  new Request(`https://relay.test${path}`, { method, headers: token ? { authorization: `Bearer ${token}`, "content-type": "application/json" } : {}, body: body === undefined ? undefined : JSON.stringify(body) })

const apnsToken = "a".repeat(64)

async function register(env) {
  const res = await handle(req("POST", "/v1/register", { token: "registro-secreto", body: { token: apnsToken, env: "sandbox" } }), env)
  assert.equal(res.status, 200)
  const { id, secret } = await res.json()
  return `${id}.${secret}`
}

test("el payload solo lleva proyecto y tipo, sin contenido", () => {
  const needs = buildPayload("needs", "pagos")
  assert.equal(needs.aps.alert.body, "pagos te necesita")
  assert.deepEqual(needs.aps.alert["loc-args"], ["pagos"])
  assert.equal(needs.aps["interruption-level"], "time-sensitive")
  assert.equal(buildPayload("done", "").aps.alert.body, "Un agente terminó")
  assert.equal(Object.keys(needs).join(), "aps", "nada fuera de aps")
  assert.equal(cleanProject("a\nb\u0000c  d"), "a b c d")
  assert.equal(cleanProject("x".repeat(500)).length, LIMITS.maxProject)
})

test("registrar exige el token de registro y valida el token de APNs", async () => {
  const env = makeEnv()
  assert.equal((await handle(req("POST", "/v1/register", { token: "otro", body: { token: apnsToken } }), env)).status, 401)
  assert.equal((await handle(req("POST", "/v1/register", { body: { token: apnsToken } }), env)).status, 401)
  assert.equal((await handle(req("POST", "/v1/register", { token: "registro-secreto", body: { token: "zz" } }), env)).status, 400)
  await register(env)
  // Solo se guarda el hash del secreto.
  const stored = [...env.DEVICES.map.values()].join()
  assert.ok(!stored.includes("secret\":\""))
})

test("avisar: autenticado, con límite, y manda a APNs sin nada más que proyecto y tipo", async () => {
  const env = makeEnv()
  const bearer = await register(env)
  const calls = []
  const fetchImpl = async (url, init) => { calls.push({ url, init }); return new Response("", { status: 200 }) }
  const ok = await handle(req("POST", "/v1/notify", { token: bearer, body: { kind: "needs", project: "pagos", prompt: "SECRETO" } }), env, fetchImpl)
  assert.equal(ok.status, 200)
  assert.equal(calls[0].url, `https://api.sandbox.push.apple.com/3/device/${apnsToken}`)
  assert.equal(calls[0].init.headers["apns-topic"], "com.iaportafolio.argos")
  assert.ok(!calls[0].init.body.includes("SECRETO"), "campos extra se ignoran")
  assert.equal((await handle(req("POST", "/v1/notify", { token: bearer.replace(/.$/, "x"), body: { kind: "needs" } }), env, fetchImpl)).status, 401)
  assert.equal((await handle(req("POST", "/v1/notify", { token: bearer, body: { kind: "otra" } }), env, fetchImpl)).status, 400)
  let last = 200
  for (let i = 0; i < LIMITS.perMinute * 3 && last !== 429; i++) {
    last = (await handle(req("POST", "/v1/notify", { token: bearer, body: { kind: "done" } }), env, fetchImpl)).status
  }
  assert.equal(last, 429)
})

test("un token que Apple rechaza (410) se olvida; borrar el dispositivo lo quita", async () => {
  const env = makeEnv()
  const bearer = await register(env)
  const gone = async () => new Response("", { status: 410 })
  assert.equal((await handle(req("POST", "/v1/notify", { token: bearer, body: { kind: "done" } }), env, gone)).status, 502)
  assert.equal((await handle(req("POST", "/v1/notify", { token: bearer, body: { kind: "done" } }), env, gone)).status, 401)
  // Un 400 que no es del token (p. ej. un payload mal formado) no borra el dispositivo.
  const other = await register(env)
  const bad = async () => new Response(JSON.stringify({ reason: "PayloadEmpty" }), { status: 400 })
  assert.equal((await handle(req("POST", "/v1/notify", { token: other, body: { kind: "done" } }), env, bad)).status, 502)
  assert.equal((await handle(req("POST", "/v1/notify", { token: other, body: { kind: "done" } }), env, bad)).status, 502)
  const badToken = async () => new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 })
  await handle(req("POST", "/v1/notify", { token: other, body: { kind: "done" } }), env, badToken)
  assert.equal((await handle(req("POST", "/v1/notify", { token: other, body: { kind: "done" } }), env, badToken)).status, 401)
  const second = await register(env)
  assert.equal((await handle(req("DELETE", "/v1/device", { token: second }), env)).status, 200)
  assert.equal((await handle(req("DELETE", "/v1/device", { token: second }), env)).status, 401)
})

test("el JWT de APNs es ES256 válido y se reutiliza", async () => {
  resetJwtCache()
  const env = makeEnv()
  const jwt = await makeJwt(env, 1_800_000_000)
  const [header, claims, signature] = jwt.split(".")
  assert.deepEqual(JSON.parse(Buffer.from(header, "base64url")), { alg: "ES256", kid: "KEY1234567" })
  assert.deepEqual(JSON.parse(Buffer.from(claims, "base64url")), { iss: "TEAM123456", iat: 1_800_000_000 })
  const good = verify("sha256", Buffer.from(`${header}.${claims}`), { key: env._pub, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url"))
  assert.ok(good)
  assert.equal(await makeJwt(env, 1_800_000_100), jwt)
  assert.notEqual(await makeJwt(env, 1_800_000_000 + 3600), jwt)
})

test("rutas desconocidas y cuerpos enormes", async () => {
  const env = makeEnv()
  assert.equal((await handle(req("GET", "/"), env)).status, 404)
  const big = await handle(req("POST", "/v1/register", { token: "registro-secreto", body: { token: apnsToken, pad: "x".repeat(5000) } }), env)
  assert.equal(big.status, 400)
  assert.ok(b64url(new Uint8Array([251, 255])).match(/^[A-Za-z0-9_-]+$/))
})
