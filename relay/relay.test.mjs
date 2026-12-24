import test from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http2'
import { connect } from 'node:net'
import { generateKeyPairSync, createVerify, verify } from 'node:crypto'
import { handle, makeAddress, openAddress, providerToken, forgetToken } from './core.mjs'
import { http2Sender, limiter, serve } from './server.mjs'

const pair = generateKeyPairSync('ec', { namedCurve: 'P-256' })
const env = () => ({
  RELAY_SECRET: 'x'.repeat(40),
  APNS_KEY: pair.privateKey.export({ type: 'pkcs8', format: 'pem' }),
  APNS_KEY_ID: 'KEY1234567',
  APNS_TEAM_ID: 'TEAM123456',
  APNS_TOPIC: 'app.hermsight.ios',
  ALLOW_SANDBOX: '1',
})
const token = 'ab'.repeat(32)
const post = (p, b) =>
  new Request('https://relay' + p, {
    method: 'POST',
    body: typeof b === 'string' ? b : JSON.stringify(b),
  })
const id = 'evt-12345678'
const okSend =
  calls =>
  async (...a) => {
    calls.push(a)
    return { status: 200 }
  }

test('registers, and the address says nothing', async () => {
  const e = env(),
    r = await handle(post('/v1/register', { token, env: 'production' }), e)
  const { address } = await r.json()
  assert.equal(r.status, 200)
  assert.ok(
    !address.includes(token) &&
      !Buffer.from(address, 'base64url').toString('latin1').includes(token),
  )
  assert.equal((await openAddress(e, address)).t, token)
  assert.notEqual(
    address,
    (await (await handle(post('/v1/register', { token, env: 'production' }), e)).json()).address,
    'never the same twice',
  )
  assert.equal(await openAddress({ RELAY_SECRET: 'y'.repeat(40) }, address), null)
  // One changed bit. Swapping the last letters for fixed ones leaves one address in a few hundred as it was.
  const changed = Buffer.from(address, 'base64url')
  changed[changed.length - 1] ^= 1
  assert.equal(await openAddress(e, changed.toString('base64url')), null)
})
test('refuses nonsense', async () => {
  for (const b of [
    '',
    '[]',
    'null',
    '{',
    { token: 'zz', env: 'production' },
    { token, env: 'moon' },
    { token: token + '/../x', env: 'production' },
    { token },
  ])
    assert.equal((await handle(post('/v1/register', b), env())).status, 400, JSON.stringify(b))
  assert.equal(
    (await handle(post('/v1/register', { token, env: 'sandbox' }), { ...env(), ALLOW_SANDBOX: '' }))
      .status,
    400,
  )
  assert.equal((await handle(post('/v1/register', 'x'.repeat(9000)), env())).status, 400)
  const to = await makeAddress(env(), { t: token, s: 0 })
  for (const b of [
    {},
    { to },
    { to, id: 'short' },
    { to, id: 'bad id here!' },
    { to, id, data: 'x'.repeat(3001) },
    { to, id, data: '<script>' },
    { to: 'x'.repeat(700), id },
  ])
    assert.equal(
      (await handle(post('/v1/push', b), env(), okSend([]))).status,
      400,
      JSON.stringify(b).slice(0, 60),
    )
  assert.equal(
    (await handle(post('/v1/push', { to: 'nonsense', id }), env(), okSend([]))).status,
    410,
  )
  assert.equal((await handle(new Request('https://relay/v1/push'), env())).status, 404)
  assert.equal((await handle(post('/other', {}), env())).status, 404)
  assert.equal((await handle(new Request('https://relay/'), env())).status, 200)
})
test('passes the locked alert on, unread', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  assert.equal(
    (
      await handle(
        post('/v1/push', {
          to,
          id,
          data: 'QUJD',
          urgent: true,
          ttl: 600,
          title: 'SECRET',
          sound: 'x',
        }),
        e,
        okSend(calls),
      )
    ).status,
    200,
  )
  const [host, t, h, p] = calls[0],
    v = JSON.parse(p)
  assert.equal(host, 'api.push.apple.com')
  assert.equal(t, token)
  assert.equal(h['apns-topic'], 'app.hermsight.ios')
  assert.equal(h['apns-collapse-id'], id)
  assert.equal(h['apns-priority'], '10')
  assert.ok(Math.abs(Number(h['apns-expiration']) - Date.now() / 1000 - 600) < 5)
  assert.equal(v.e, 'QUJD')
  assert.equal(v.aps['mutable-content'], 1)
  assert.equal(v.aps['interruption-level'], 'time-sensitive')
  assert.ok(!p.includes('SECRET'))
  await handle(
    post('/v1/push', { to: await makeAddress(e, { t: token, s: 1 }), id, data: 'x'.repeat(3000) }),
    e,
    okSend(calls),
  )
  assert.equal(calls[1][0], 'api.sandbox.push.apple.com')
  assert.ok(Buffer.byteLength(calls[1][3]) <= 4096, 'Apple allows 4096 bytes')
})
test('signs the way Apple expects', async () => {
  forgetToken()
  const e = env(),
    t = await providerToken(e),
    [h, c, s] = t.split('.')
  assert.deepEqual(JSON.parse(Buffer.from(h, 'base64url')), { alg: 'ES256', kid: 'KEY1234567' })
  assert.equal(JSON.parse(Buffer.from(c, 'base64url')).iss, 'TEAM123456')
  assert.ok(
    verify(
      'sha256',
      Buffer.from(h + '.' + c),
      { key: pair.publicKey, dsaEncoding: 'ieee-p1363' },
      Buffer.from(s, 'base64url'),
    ),
  )
  assert.equal(await providerToken(e), t, 'reused, as Apple asks')
  assert.notEqual(await providerToken(e, Date.now() + 41 * 60_000), t)
})
test('what each answer from Apple becomes', async () => {
  const e = env(),
    to = await makeAddress(e, { t: token, s: 0 }),
    go = async (...answers) => {
      let n = 0
      const r = await handle(post('/v1/push', { to, id }), e, async () => {
        const a = answers[Math.min(n++, answers.length - 1)]
        if (a instanceof Error) throw a
        return a
      })
      return [r.status, n]
    }
  assert.deepEqual(await go({ status: 410, reason: 'Unregistered' }), [410, 1])
  assert.deepEqual(await go({ status: 400, reason: 'BadDeviceToken' }), [410, 1])
  assert.deepEqual(
    await go({ status: 403, reason: 'ExpiredProviderToken' }, { status: 200 }),
    [200, 2],
    'a stale signature is renewed, once',
  )
  assert.deepEqual(await go({ status: 403, reason: 'InvalidProviderToken' }), [503, 2])
  assert.deepEqual(await go({ status: 500 }), [503, 1])
  assert.deepEqual(await go({ status: 429 }), [429, 1])
  assert.deepEqual(await go(new Error('network')), [503, 1])
})
test('limits', async () => {
  const e = { ...env(), PUSH_LIMIT: limiter(3, 60), REGISTER_LIMIT: limiter(2, 60) },
    to = await makeAddress(e, { t: token, s: 0 }),
    out = []
  for (let i = 0; i < 5; i++)
    out.push(
      (
        await handle(
          post('/v1/push', { to: i % 2 ? to : await makeAddress(e, { t: token, s: 0 }), id }),
          e,
          okSend([]),
        )
      ).status,
    )
  assert.deepEqual(
    out,
    [200, 200, 200, 429, 429],
    'a fresh address for the same phone does not get round it',
  )
  assert.deepEqual(
    await Promise.all(
      [1, 2, 3].map(
        async () => (await handle(post('/v1/register', { token, env: 'production' }), e)).status,
      ),
    ),
    [200, 200, 429],
  )
})
test('the whole way over HTTP/2, and again after Apple hangs up', async () => {
  const got = [],
    apple = createServer()
  apple.on('stream', (s, h) => {
    let b = ''
    s.on('data', d => {
      b += d
    })
    s.on('end', () => {
      got.push([h[':path'], h['apns-topic'], JSON.parse(b)])
      s.respond({ ':status': 200 })
      s.end()
    })
  })
  const sessions = []
  apple.on('session', s => sessions.push(s))
  await new Promise(r => apple.listen(0, '127.0.0.1', r))
  const send = http2Sender(() => `http://127.0.0.1:${apple.address().port}`),
    s = await serve(env(), send, 0),
    base = `http://127.0.0.1:${s.address().port}`
  const j = (p, b) => fetch(base + p, { method: 'POST', body: JSON.stringify(b) })
  const { address } = await (await j('/v1/register', { token, env: 'production' })).json()
  assert.equal((await j('/v1/push', { to: address, id, data: 'QUJD' })).status, 200)
  assert.equal(got[0][0], '/3/device/' + token)
  sessions.forEach(x => x.destroy())
  await new Promise(r => setTimeout(r, 100))
  assert.equal((await j('/v1/push', { to: address, id, data: 'QUJD' })).status, 200)
  assert.equal(got.length, 2)
  assert.equal(
    (
      await fetch(base + '/v1/push', { method: 'POST', body: 'x'.repeat(20000) }).catch(() => ({
        status: 413,
      }))
    ).status,
    413,
  )
  send.close()
  s.close()
  apple.close()
})
test('strange requests cannot stop it or dodge the limits', async () => {
  const s = await serve({ ...env(), REGISTER_LIMIT: limiter(2, 60) }, okSend([]), 0),
    port = s.address().port
  const raw = t =>
    new Promise(ok => {
      const c = connect(port, '127.0.0.1', () => c.end(t))
      let o = ''
      c.on('data', d => {
        o += d
      })
      c.on('close', () => ok(o))
      c.on('error', () => ok(o))
    })
  for (const t of [
    'GET * HTTP/1.1\r\nHost: x\r\n\r\n',
    'GET //[ HTTP/1.1\r\nHost: x\r\n\r\n',
    'GET @:99999 HTTP/1.1\r\nHost: x\r\n\r\n',
    'TRACE / HTTP/1.1\r\nHost: x\r\n\r\n',
    'POST /v1/push HTTP/1.1\r\nHost: x\r\nContent-Length: 50\r\n\r\n{',
    'nonsense\r\n\r\n',
  ])
    await raw(t)
  assert.equal((await fetch(`http://127.0.0.1:${port}/`)).status, 200, 'still there')
  const codes = []
  for (const ip of ['1.1.1.1', '2.2.2.2', '3.3.3.3'])
    codes.push(
      (
        await fetch(`http://127.0.0.1:${port}/v1/register`, {
          method: 'POST',
          headers: { 'x-forwarded-for': ip },
          body: JSON.stringify({ token, env: 'production' }),
        })
      ).status,
    )
  assert.deepEqual(codes, [200, 200, 429], 'a made-up address is not believed')
  s.close()
})

test('passes a Lock Screen card update on as Apple expects, and nothing else', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  const now = Math.floor(Date.now() / 1000)
  const state = { status: 'Waiting for the page', step: 3, finished: false, waiting: false, since: now, planDone: 1, planTotal: 4 }
  const r = await handle(post('/v1/live', { to, event: 'update', state, ts: now, stale: now + 180 }), e, okSend(calls))
  assert.equal(r.status, 200)
  const [host, t, h, p] = calls[0],
    v = JSON.parse(p)
  assert.equal(host, 'api.push.apple.com')
  assert.equal(t, token)
  assert.equal(h['apns-topic'], 'app.hermsight.ios.push-type.liveactivity')
  assert.equal(h['apns-push-type'], 'liveactivity')
  assert.equal(h['apns-priority'], '5')
  assert.deepEqual(v.aps['content-state'], state)
  assert.equal(v.aps.event, 'update')
  assert.equal(v.aps['stale-date'], now + 180)
  assert.equal(v.aps.timestamp, now)
  const end = await handle(
    post('/v1/live', { to, event: 'end', state: { ...state, finished: true, status: 'Done' }, urgent: true, dismiss: now + 120 }),
    e,
    okSend(calls),
  )
  assert.equal(end.status, 200)
  assert.equal(calls[1][2]['apns-priority'], '10')
  assert.equal(JSON.parse(calls[1][3]).aps['dismissal-date'], now + 120)
  // A card that waits for an answer must not lie under one that is over.
  const asks = []
  await handle(post('/v1/live', { to, event: 'update', state: { ...state, finished: false, waiting: true } }), e, okSend(asks))
  await handle(post('/v1/live', { to, event: 'update', state: { ...state, finished: false, waiting: false } }), e, okSend(asks))
  assert.deepEqual([asks[0], asks[1], calls[1]].map(c => JSON.parse(c[3]).aps['relevance-score']), [100, 50, 0])
  for (const bad of [
    { ...state, command: 'rm -rf ~' },
    { ...state, status: 'x'.repeat(200) },
    { status: 'x', step: 1 },
    { ...state, step: '3' },
  ])
    assert.equal((await handle(post('/v1/live', { to, event: 'update', state: bad }), e, okSend(calls))).status, 400)
  assert.equal((await handle(post('/v1/live', { to, event: 'start', state }), e, okSend(calls))).status, 400)
  assert.equal(calls.length, 2, 'nothing refused was sent')
})

test('an approval carries its buttons and the ids to answer it in clear, never its words', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  const r = await handle(
    post('/v1/push', {
      to, id, data: 'QUJD', urgent: true, category: 'approval',
      prompt: '0d207b996f104a7f916c72fbbca41b8a', generation: 1, session: 'local-7bfe483c',
    }),
    e,
    okSend(calls),
  )
  assert.equal(r.status, 200)
  const v = JSON.parse(calls[0][3])
  assert.equal(v.aps.category, 'approval')
  assert.equal(v.prompt, '0d207b996f104a7f916c72fbbca41b8a')
  assert.equal(v.generation, 1)
  assert.equal(v.session, 'local-7bfe483c')
  assert.equal(v.e, 'QUJD')
  for (const bad of [{ category: 'evil' }, { prompt: 'rm -rf ~' }, { generation: '1' }, { session: 'a b' }])
    assert.equal((await handle(post('/v1/push', { to, id, ...bad }), e, okSend(calls))).status, 400)
})

test('an answer waits sealed under its box, is handed over once, and nothing else gets in', async () => {
  const store = new Map()
  const kv = {
    put: async (k, v) => store.set(k, v),
    get: async k => store.get(k) ?? null,
    delete: async k => store.delete(k),
    list: async ({ prefix }) => ({ keys: [...store.keys()].filter(k => k.startsWith(prefix)).map(name => ({ name })) }),
  }
  const e = { ...env(), ANSWERS: kv }
  const box = 'ab'.repeat(16),
    item = 'Q'.repeat(80)
  assert.equal((await handle(post('/v1/answer', { box, item }), e, okSend([]))).status, 200)
  const first = await (await handle(post('/v1/answers', { box }), e, okSend([]))).json()
  assert.deepEqual(first.items, [item])
  const again = await (await handle(post('/v1/answers', { box }), e, okSend([]))).json()
  assert.deepEqual(again.items, [], 'handed over once')
  assert.equal((await handle(post('/v1/answer', { box: 'x', item }), e, okSend([]))).status, 400)
  assert.equal((await handle(post('/v1/answer', { box, item: 'not sealed!' }), e, okSend([]))).status, 400)
  assert.equal((await handle(post('/v1/answers', { box }), env(), okSend([]))).status, 503, 'without the store it says so')
})

test('a card can be started from the computer, with only the fields a card has', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  const now = Math.floor(Date.now() / 1000)
  const state = { status: 'Waiting for you', step: 0, finished: false, waiting: true, prompt: 'p1', generation: 1 }
  const r = await handle(
    post('/v1/live', {
      to, event: 'start', state, urgent: true, stale: now + 600,
      attributes: { title: 'Hermes', sessionID: 'local-7bfe', startedAt: 788000000 },
      alert: { title: 'Approval needed', body: 'Hermes wants to run something.' },
    }),
    e,
    okSend(calls),
  )
  assert.equal(r.status, 200)
  const v = JSON.parse(calls[0][3])
  assert.equal(v.aps.event, 'start')
  assert.equal(v.aps['attributes-type'], 'RunActivityAttributes')
  assert.deepEqual(v.aps.attributes, { title: 'Hermes', sessionID: 'local-7bfe', startedAt: 788000000 })
  assert.equal(v.aps.alert.title, 'Approval needed')
  assert.equal(calls[0][2]['apns-priority'], '10')
  const bad = await handle(
    post('/v1/live', { to, event: 'start', state, attributes: { title: 'x', sessionID: 'a b', startedAt: 1 }, alert: { title: 'a', body: 'b' } }),
    e, okSend(calls))
  assert.equal(bad.status, 400)
})

test('a card carries the sealed words of what it asks, and what was decided', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  const sealed = 'A'.repeat(379)
  const state = { status: 'Allowed', step: 1, finished: false, waiting: false, askLocked: sealed, answered: 'allowed', until: 1800000000 }
  const r = await handle(post('/v1/live', { to, event: 'update', state }), e, okSend(calls))
  assert.equal(r.status, 200)
  const v = JSON.parse(calls[0][3])
  assert.equal(v.aps['content-state'].askLocked, sealed)
  assert.equal(v.aps['content-state'].answered, 'allowed')
})

test('an approval the card asks for comes as a quiet alert, with no sound', async () => {
  const e = env(),
    calls = [],
    to = await makeAddress(e, { t: token, s: 0 })
  const r = await handle(post('/v1/push', { to, id: 'abcdef123456', quiet: true, prompt: 'p1', generation: 1 }), e, okSend(calls))
  assert.equal(r.status, 200)
  const aps = JSON.parse(calls[0][3]).aps
  assert.equal(aps['interruption-level'], 'passive')
  assert.equal(aps.sound, undefined)
  assert.equal(aps.category, undefined)
})
