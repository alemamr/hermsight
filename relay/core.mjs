// Passes locked alerts from a customer's own computer to Apple. It keeps nothing: the "address" a phone gets is its own
// push token, encrypted so only this relay can open it. The alert inside is encrypted with a key only the phone and the
// customer's computer have.
const enc = new TextEncoder(),
  dec = new TextDecoder()
const b64u = b => {
  let s = ''
  for (const x of new Uint8Array(b)) s += String.fromCharCode(x)
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}
const unb64u = s =>
  Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0))
const json = (status, o) =>
  new Response(JSON.stringify(o), {
    status,
    headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
  })
const MAX = 8192

async function sealKey(secret) {
  if (!secret || secret.length < 32) throw new Error('RELAY_SECRET must be at least 32 characters')
  const k = await crypto.subtle.importKey('raw', enc.encode(secret), 'HKDF', false, ['deriveKey'])
  return crypto.subtle.deriveKey(
    { name: 'HKDF', hash: 'SHA-256', salt: enc.encode('hermsight'), info: enc.encode('address-1') },
    k,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt', 'decrypt'],
  )
}
export async function makeAddress(env, device) {
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const c = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv },
      await sealKey(env.RELAY_SECRET),
      enc.encode(JSON.stringify(device)),
    ),
  )
  const out = new Uint8Array(13 + c.length)
  out[0] = 1
  out.set(iv, 1)
  out.set(c, 13)
  return b64u(out)
}
export async function openAddress(env, address) {
  try {
    const b = unb64u(address)
    if (b[0] !== 1) return null
    return JSON.parse(
      dec.decode(
        await crypto.subtle.decrypt(
          { name: 'AES-GCM', iv: b.slice(1, 13) },
          await sealKey(env.RELAY_SECRET),
          b.slice(13),
        ),
      ),
    )
  } catch {
    return null
  }
}

let jwt = null
export async function providerToken(env, now = Date.now()) {
  if (jwt && jwt.kid === env.APNS_KEY_ID && now - jwt.at < 40 * 60_000) return jwt.token
  const pem = env.APNS_KEY.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '')
  const key = await crypto.subtle.importKey(
    'pkcs8',
    Uint8Array.from(atob(pem), c => c.charCodeAt(0)),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  )
  const head =
    b64u(enc.encode(JSON.stringify({ alg: 'ES256', kid: env.APNS_KEY_ID }))) +
    '.' +
    b64u(enc.encode(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: Math.floor(now / 1000) })))
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(head))
  jwt = { at: now, kid: env.APNS_KEY_ID, token: head + '.' + b64u(sig) }
  return jwt.token
}
export function forgetToken() {
  jwt = null
}

async function body(req) {
  if (Number(req.headers.get('content-length') || 0) > MAX) return null
  const parts = []
  let size = 0
  for await (const p of req.body || []) {
    size += p.length
    if (size > MAX) return null
    parts.push(p)
  }
  const all = new Uint8Array(size)
  let at = 0
  for (const p of parts) {
    all.set(p, at)
    at += p.length
  }
  try {
    const t = dec.decode(all)
    const v = JSON.parse(t)
    return v && typeof v === 'object' && !Array.isArray(v) ? v : null
  } catch {
    return null
  }
}
async function hash(s) {
  return b64u(await crypto.subtle.digest('SHA-256', enc.encode(s))).slice(0, 22)
}
/// true when there is room. Without a limiter configured nothing is refused.
async function room(limiter, key) {
  return limiter ? (await limiter.limit({ key })).success : true
}

async function register(req, env) {
  if (!(await room(env.REGISTER_LIMIT, 'r' + (req.headers.get('cf-connecting-ip') || ''))))
    return json(429, { error: 'slow down' })
  const v = await body(req)
  if (!v || typeof v.token !== 'string' || !/^[0-9a-f]{64,200}$/.test(v.token))
    return json(400, { error: 'bad token' })
  const sandbox = v.env === 'sandbox'
  if (v.env !== 'production' && !(sandbox && env.ALLOW_SANDBOX === '1'))
    return json(400, { error: 'bad environment' })
  return json(200, {
    address: await makeAddress(env, {
      t: v.token,
      s: sandbox ? 1 : 0,
      n: Math.floor(Date.now() / 1000),
    }),
  })
}

async function push(req, env, send) {
  const v = await body(req)
  if (
    !v ||
    typeof v.to !== 'string' ||
    v.to.length > 600 ||
    typeof v.id !== 'string' ||
    !/^[A-Za-z0-9-]{8,64}$/.test(v.id)
  )
    return json(400, { error: 'bad request' })
  if (
    v.data !== undefined &&
    (typeof v.data !== 'string' || v.data.length > 3000 || !/^[A-Za-z0-9+/=_-]*$/.test(v.data))
  )
    return json(400, { error: 'bad data' })
  // What the phone needs to answer without unlocking anything: which buttons, and which request they answer.
  // Ids only, never what was asked; the words stay in the sealed part.
  const ID = /^[A-Za-z0-9_.:-]{1,200}$/
  if (
    (v.category !== undefined && !['approval', 'expired', 'chat', 'result'].includes(v.category)) ||
    (v.prompt !== undefined && (typeof v.prompt !== 'string' || !ID.test(v.prompt))) ||
    (v.session !== undefined && (typeof v.session !== 'string' || !ID.test(v.session))) ||
    (v.generation !== undefined && !Number.isInteger(v.generation))
  )
    return json(400, { error: 'bad ids' })
  const d = await openAddress(env, v.to)
  if (!d) return json(410, { error: 'unknown address' })
  if (!(await room(env.PUSH_LIMIT, 'p' + (await hash(d.t)))))
    return json(429, { error: 'too many alerts' })
  const ttl = Math.floor(Math.min(86400, Math.max(60, Number(v.ttl) || 86400)))
  const payload = JSON.stringify({
    // Shown only if the phone can't unlock the real alert.
    aps: {
      alert: { title: 'Hermes', body: 'Open Hermsight to see what’s new.' },
      // Quiet: an approval the Lock Screen card asks for. It only waits in Notification Center, as a backup.
      ...(v.quiet === true ? {} : { sound: 'default' }),
      'mutable-content': 1,
      'interruption-level': v.quiet === true ? 'passive' : v.urgent === true ? 'time-sensitive' : 'active',
      ...(v.category ? { category: v.category } : {}),
    },
    event: v.id,
    ...(v.prompt ? { prompt: v.prompt, generation: v.generation ?? 0 } : {}),
    ...(v.session ? { session: v.session } : {}),
    ...(v.data ? { e: v.data } : {}),
  })
  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await send(
      d.s ? 'api.sandbox.push.apple.com' : 'api.push.apple.com',
      d.t,
      {
        authorization: 'bearer ' + (await providerToken(env)),
        'apns-topic': env.APNS_TOPIC,
        'apns-push-type': 'alert',
        'apns-priority': '10',
        'apns-collapse-id': v.id,
        'apns-expiration': String(Math.floor(Date.now() / 1000) + ttl),
      },
      payload,
    )
    if (r.status === 200) return json(200, { ok: true })
    const why = r.reason || ''
    if (r.status === 403 && /ProviderToken/.test(why) && attempt === 0) {
      forgetToken()
      continue
    }
    if (
      r.status === 410 ||
      ['BadDeviceToken', 'DeviceTokenNotForTopic', 'Unregistered', 'ExpiredToken'].includes(why)
    )
      return json(410, { error: 'this app install no longer accepts alerts' })
    if (r.status === 429) return json(429, { error: 'too many alerts' })
    return json(503, {
      error: 'Apple answered ' + r.status + (why ? ' ' + String(why).slice(0, 60) : ''),
    })
  }
}

// The Lock Screen card's fields, as the app reads them. Anything else is refused, so the relay carries only what
// the card shows: a few plain words, counts, flags, times and ids.
const CARD = {
  status: 'string', step: 'number', finished: 'boolean', waiting: 'boolean', quiet: 'boolean', since: 'number',
  planDone: 'number', planTotal: 'number', planNow: 'string', ask: 'string', prompt: 'string', generation: 'number',
  // What the card asks, sealed by the computer for the phone: the relay can't read it.
  askLocked: 'string', answered: 'string', rev: 'number',
  until: 'number', // when Hermes stops waiting for the answer
}

async function live(req, env, send) {
  const v = await body(req)
  const s = v && v.state
  if (!v || typeof v.to !== 'string' || v.to.length > 600 || !['update', 'end', 'start'].includes(v.event))
    return json(400, { error: 'bad request' })
  // Starting a card from the computer (an approval waiting with no card up): what the card is about, as plain
  // fields, and the line the Lock Screen lights up with. Nothing else gets through.
  let start
  if (v.event === 'start') {
    const a = v.attributes,
      al = v.alert
    if (
      !a || typeof a.title !== 'string' || a.title.length > 80 || typeof a.sessionID !== 'string' ||
      !/^[A-Za-z0-9_.:-]{1,200}$/.test(a.sessionID) || !Number.isFinite(a.startedAt) ||
      !al || typeof al.title !== 'string' || al.title.length > 80 || typeof al.body !== 'string' || al.body.length > 160
    )
      return json(400, { error: 'bad card' })
    start = {
      'attributes-type': 'RunActivityAttributes',
      attributes: { title: a.title, sessionID: a.sessionID, startedAt: a.startedAt },
      alert: { title: al.title, body: al.body },
    }
  }
  if (!s || typeof s !== 'object' || Array.isArray(s) || JSON.stringify(s).length > 1500)
    return json(400, { error: 'bad card' })
  for (const [k, x] of Object.entries(s)) {
    if (CARD[k] !== typeof x || (typeof x === 'string' && x.length > (k === 'askLocked' ? 600 : 160)))
      return json(400, { error: 'bad card' })
  }
  for (const k of ['status', 'step', 'finished', 'waiting'])
    if (!(k in s)) return json(400, { error: 'bad card' })
  const d = await openAddress(env, v.to)
  if (!d) return json(410, { error: 'unknown address' })
  if (!(await room(env.PUSH_LIMIT, 'l' + (await hash(d.t))))) return json(429, { error: 'too many updates' })
  const now = Math.floor(Date.now() / 1000)
  const when = n => (Number.isFinite(n) && n > now - 60 && n < now + 86400 ? Math.floor(n) : undefined)
  const aps = { timestamp: Number.isFinite(v.ts) ? Math.floor(v.ts) : now, event: v.event, 'content-state': s, ...start }
  // With several cards, iOS puts the highest on top: one that needs an answer, then work, then what is over.
  aps['relevance-score'] = s.finished ? 0 : s.waiting ? 100 : 50
  if (when(v.stale)) aps['stale-date'] = when(v.stale)
  if (v.event === 'end' && when(v.dismiss)) aps['dismissal-date'] = when(v.dismiss)
  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await send(
      d.s ? 'api.sandbox.push.apple.com' : 'api.push.apple.com',
      d.t,
      {
        authorization: 'bearer ' + (await providerToken(env)),
        'apns-topic': env.APNS_TOPIC + '.push-type.liveactivity',
        'apns-push-type': 'liveactivity',
        // Each step at the lower priority, which iOS doesn't ration; an answer needed or the end at once.
        'apns-priority': v.urgent === true ? '10' : '5',
        'apns-expiration': String(now + 600),
      },
      JSON.stringify({ aps }),
    )
    if (r.status === 200) return json(200, { ok: true })
    const why = r.reason || ''
    if (r.status === 403 && /ProviderToken/.test(why) && attempt === 0) {
      forgetToken()
      continue
    }
    if (r.status === 410 || ['BadDeviceToken', 'DeviceTokenNotForTopic', 'Unregistered', 'ExpiredToken'].includes(why))
      return json(410, { error: 'this card is over' })
    if (r.status === 429) return json(429, { error: 'too many updates' })
    return json(503, { error: 'Apple answered ' + r.status + (why ? ' ' + String(why).slice(0, 60) : '') })
  }
}

// Answers to approvals, for a phone that can't reach its computer: each is sealed with the key only the phone and
// its computer have, kept under a box name only they can work out, for ten minutes at most, and handed over once.
const BOX = /^[0-9a-f]{32}$/
const ITEM = /^[A-Za-z0-9_-]{40,1200}$/

async function answer(req, env) {
  if (!env.ANSWERS) return json(503, { error: 'answers are not set up on this relay' })
  const v = await body(req)
  if (!v || typeof v.box !== 'string' || !BOX.test(v.box) || typeof v.item !== 'string' || !ITEM.test(v.item))
    return json(400, { error: 'bad answer' })
  if (!(await room(env.PUSH_LIMIT, 'a' + v.box))) return json(429, { error: 'too many answers' })
  const key = 'a:' + v.box + ':' + Date.now() + ':' + b64u(crypto.getRandomValues(new Uint8Array(6)))
  await env.ANSWERS.put(key, v.item, { expirationTtl: 600 })
  return json(200, { ok: true })
}

async function answers(req, env) {
  if (!env.ANSWERS) return json(503, { error: 'answers are not set up on this relay' })
  const v = await body(req)
  if (!v || typeof v.box !== 'string' || !BOX.test(v.box)) return json(400, { error: 'bad box' })
  const listed = await env.ANSWERS.list({ prefix: 'a:' + v.box + ':', limit: 20 })
  const items = []
  for (const k of listed.keys) {
    const item = await env.ANSWERS.get(k.name)
    if (item) items.push(item)
    await env.ANSWERS.delete(k.name)
  }
  return json(200, { items })
}

export async function handle(req, env, send) {
  try {
    const u = new URL(req.url)
    if (req.method === 'GET' && u.pathname === '/')
      return json(200, { service: 'hermsight-relay', version: 2 })
    if (req.method !== 'POST') return json(404, { error: 'not found' })
    if (u.pathname === '/v1/register') return await register(req, env)
    if (u.pathname === '/v1/push') return await push(req, env, send)
    if (u.pathname === '/v1/live') return await live(req, env, send)
    if (u.pathname === '/v1/answer') return await answer(req, env)
    if (u.pathname === '/v1/answers') return await answers(req, env)
    return json(404, { error: 'not found' })
  } catch {
    // Nothing is written down, not even that it failed. The computer that sent this tries again.
    return json(503, { error: 'temporarily unavailable' })
  }
}
