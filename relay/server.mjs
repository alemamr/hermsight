// The same relay for any ordinary host (Fly, Render, a small Linux server): node server.mjs. Put HTTPS in front of it.
import { createServer } from 'node:http'
import { connect } from 'node:http2'
import { readFileSync } from 'node:fs'
import { handle } from './core.mjs'

export function http2Sender(url = host => `https://${host}`) {
  const open = new Map()
  const session = host => {
    let s = open.get(host)
    if (s && !s.closed && !s.destroyed) return s
    s = connect(url(host))
    s.on('error', () => open.delete(host))
    s.on('goaway', () => open.delete(host))
    s.on('close', () => {
      if (open.get(host) === s) open.delete(host)
    })
    s.setTimeout(10 * 60_000, () => s.close())
    open.set(host, s)
    return s
  }
  const send = (host, token, headers, body) =>
    new Promise((ok, no) => {
      const r = session(host).request({
        ':method': 'POST',
        ':path': `/3/device/${token}`,
        ...headers,
      })
      let status = 0,
        text = ''
      r.setTimeout(10_000, () => {
        r.close()
        no(new Error('timeout'))
      })
      r.on('response', h => {
        status = h[':status']
      })
      r.setEncoding('utf8')
      r.on('data', d => {
        text += d
      })
      r.on('end', () => {
        let reason = ''
        try {
          reason = JSON.parse(text).reason || ''
        } catch {}
        ok({ status, reason })
      })
      r.on('error', no)
      r.end(body)
    })
  send.close = () => {
    for (const s of open.values()) s.destroy()
    open.clear()
  }
  return send
}

export function limiter(max, seconds) {
  const seen = new Map()
  return {
    async limit({ key }) {
      const now = Date.now(),
        l = (seen.get(key) || []).filter(t => now - t < seconds * 1000)
      if (seen.size > 50_000) for (const k of [...seen.keys()].slice(0, 5_000)) seen.delete(k) // the oldest
      if (l.length >= max) {
        return { success: false }
      }
      l.push(now)
      seen.delete(key)
      seen.set(key, l)
      return { success: true }
    },
  }
}

// A caller can write anything in this header, so it counts only behind your own proxy, and only the part the proxy added.
const caller = (q, env) =>
  (env.TRUST_PROXY === '1' && q.headers['x-forwarded-for']?.split(',').pop().trim()) ||
  q.socket.remoteAddress ||
  ''

export function serve(env, send, port = 8787, host = '127.0.0.1') {
  const s = createServer((q, r) => {
    const parts = []
    let size = 0
    q.on('data', d => {
      size += d.length
      if (size > 16_384) {
        r.writeHead(413).end()
        q.destroy()
      } else parts.push(d)
    })
    q.on('error', () => {})
    r.on('error', () => {})
    q.on('end', async () => {
      try {
        const req = new Request(`http://relay${q.url}`, {
          method: q.method,
          headers: { 'content-type': 'application/json', 'cf-connecting-ip': caller(q, env) },
          body: q.method === 'POST' ? Buffer.concat(parts) : undefined,
        })
        const out = await handle(req, env, send)
        r.writeHead(out.status, Object.fromEntries(out.headers)).end(await out.text())
      } catch {
        if (!r.headersSent) r.writeHead(400)
        r.end()
      } // a malformed request must not stop the others
    })
  })
  return new Promise(ok => s.listen(port, host, () => ok(s)))
}

if (
  process.argv[1] &&
  import.meta.url.endsWith(process.argv[1].split('/').pop()) &&
  process.env.RELAY_SECRET
) {
  const env = {
    ...process.env,
    APNS_KEY: process.env.APNS_KEY || readFileSync(process.env.APNS_KEY_FILE, 'utf8'),
    REGISTER_LIMIT: limiter(20, 60),
    PUSH_LIMIT: limiter(60, 60),
  }
  await serve(env, http2Sender(), Number(process.env.PORT || 8787), process.env.HOST || '0.0.0.0')
  console.log('hermsight-relay is listening')
}
