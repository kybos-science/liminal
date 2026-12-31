// Invitations and credentials never select the server. Only the current HTTPS origin is trusted.
const valid = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)
const key = 'liminal.shared.v1'
const busy = 'The shared Kybos is busy. Try again shortly.'
const invalid = 'Unexpected server response. No point was generated.'
const wait = attempt => new Promise(resolve => setTimeout(resolve, 950 * 2 ** attempt + Math.random() * 350))

export function invitation(link, origin) {
  const prefix = origin + '/#'
  const code = link.startsWith(prefix) ? link.slice(prefix.length) : ''
  return origin.startsWith('https://') && valid(code) ? code : null
}

async function body(response) {
  const reader = response.body?.getReader()
  if (!reader) throw Error(invalid)
  const buffer = new Uint8Array(8192)
  let length = 0
  while (true) {
    const {value, done} = await reader.read()
    if (done) return buffer.slice(0, length)
    if (value.length > buffer.length - length) {
      await reader.cancel()
      throw Error(invalid)
    }
    buffer.set(value, length)
    length += value.length
  }
}

export function sharedDevice({storage, origin, send = fetch, pause = wait}) {
  if (!origin.startsWith('https://')) throw Error('Sharing requires HTTPS.')
  const read = () => storage.getItem(key)
  const connected = () => valid(read())
  const forget = () => storage.removeItem(key)
  async function post(path, options) {
    try {
      const response = await send(origin + path, {
        method: 'POST', mode: 'same-origin', redirect: 'error', credentials: 'omit',
        cache: 'no-store', referrerPolicy: 'no-referrer', signal: AbortSignal.timeout(35000), ...options
      })
      return {status: response.status, source: response.headers.get('X-Source'),
              bytes: response.status === 200 ? await body(response) : null}
    } catch {
      throw Error('Could not read the shared server response. Check your connection.')
    }
  }

  async function accept(code) {
    if (!valid(code)) throw Error('Check the invitation link.')
    // Check access to storage before consuming a single-use invitation.
    try {
      storage.setItem(key + '.check', '1')
      storage.removeItem(key + '.check')
    } catch { throw Error('Allow site storage before accepting an invitation.') }
    const {status, bytes} = await post('/redeem', {
      headers: {'Content-Type': 'application/json'}, body: JSON.stringify({invite: code})
    })
    if ([400,401,403,404,409,410].includes(status)) throw Error('This link is invalid, expired or already used. Ask for a new invitation.')
    if (status === 429) throw Error(busy)
    if (status !== 200) throw Error('The shared server is unavailable.')
    let token
    try { token = JSON.parse(new TextDecoder().decode(bytes)).token }
    catch { throw Error(invalid) }
    if (!valid(token)) throw Error(invalid)
    try { storage.setItem(key, token) }
    catch { throw Error('Access was issued but could not be saved. Ask your host to revoke it and send a new invitation.') }
  }

  // Returning browsers must prove access without consuming bytes or a new invitation.
  async function open(link) {
    const token = read()
    if (valid(token)) {
      const {status} = await post('/access', {
        headers: {'Authorization': 'Bearer ' + token, 'X-Kybos': 'access'}
      })
      if (token !== read()) throw Error('Access changed in another tab. Reload the page.')
      if (status === 200) return true
      if (status !== 401) throw Error('Could not check access. Your access is saved. Reload to try again.')
      forget()
      if (!link) throw Error('Access was revoked. Ask your host for a new invitation.')
    }
    if (!link) return false
    const code = invitation(link, origin)
    if (!code) throw Error('This link is incomplete. Open the full invitation from your host.')
    await accept(code)
    return connected()
  }

  async function draw() {
    const token = read()
    if (!valid(token)) throw Error('Accept an invitation first.')
    for (let attempt = 0; ; attempt++) {
      if (token !== read()) throw Error('Access changed in another tab.')
      const {status, source, bytes} = await post('/draw', {
        headers: {'Authorization': 'Bearer ' + token, 'X-Kybos': 'draw'}
      })
      switch (status) {
        case 200:
          if (source !== 'USB' || bytes.length !== 8192) throw Error(invalid)
          return bytes.buffer
        case 401: case 403:
          if (read() === token) forget()
          throw Error('Access was revoked. Ask your host for a new invitation.')
        case 409:
          // Retry only when the server refused allocation before reading hardware.
          if (attempt === 3) throw Error(busy)
          await pause(attempt)
          break
        case 429: throw Error('Draw limit reached. Wait at least 10 seconds before trying again.')
        case 503: throw Error('The shared Kybos is unavailable. Try again later.')
        default: throw Error(invalid)
      }
    }
  }
  return {connected, forget, open, draw, changed: name => name === key}
}
