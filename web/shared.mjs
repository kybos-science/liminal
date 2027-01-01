// Invitations and credentials never select the server. Only the current HTTPS origin is trusted.
const valid = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)
const key = 'liminal.shared.v1'
const guestKey = 'liminal.guest.v1'
// A temporary daily quota token. All bytes for the point cloud come from USB.
function guestToken(storage, now) {
  const day = Math.floor(now / 86400000)
  try {
    const saved = JSON.parse(storage.getItem(guestKey) || 'null')
    if (saved?.day === day && valid(saved.token)) return saved.token
    const bytes = crypto.getRandomValues(new Uint8Array(32))
    const token = Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('')
    storage.setItem(guestKey, JSON.stringify({day,token}))
    return token
  } catch { throw Error('Allow site storage to use free draws.') }
}
function busyMessage(delay, invite = false) {
  const seconds = Number(delay)
  const wait = Number.isSafeInteger(seconds) && seconds > 0
    ? 'in ' + seconds + (seconds === 1 ? ' second.' : ' seconds.')
    : 'shortly.'
  return 'Remote is busy. ' + (invite ? 'Reopen your invitation ' : 'Try again ') + wait
}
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

export function sharedDevice({storage, origin, send = fetch, pause = wait, now = Date.now}) {
  if (!origin.startsWith('https://')) throw Error('Sharing requires HTTPS.')
  const read = () => storage.getItem(key)
  const connected = () => valid(read())
  const forget = () => storage.removeItem(key)
  async function post(path, options) {
    try {
      const response = await send(origin + path, {
        method: 'POST', mode: 'same-origin', redirect: 'error', credentials: 'omit',
        cache: 'no-store', referrerPolicy: 'no-referrer', signal: AbortSignal.timeout(path === '/draw' ? 55000 : 35000), ...options
      })
      return {status: response.status, source: response.headers.get('X-Source'),
              quota: response.headers.get('X-Liminal-Quota') === '1', retryAfter: response.headers.get('Retry-After'),
              bytes: response.status === 200 ? await body(response) : null}
    } catch {
      throw Error('Could not read the remote server response. Check your connection.')
    }
  }

  async function accept(code) {
    if (!valid(code)) throw Error('Check the invitation link.')
    // Check access to storage before consuming a single-use invitation.
    try {
      storage.setItem(key + '.check', '1')
      storage.removeItem(key + '.check')
    } catch { throw Error('Allow site storage before accepting an invitation.') }
    const {status, bytes, retryAfter} = await post('/redeem', {
      headers: {'Content-Type': 'application/json'}, body: JSON.stringify({invite: code})
    })
    if ([400,410].includes(status)) throw Error('This link is invalid, expired or already used. Ask for a new invitation.')
    if (status === 409 || status === 429) throw Error(busyMessage(retryAfter, true))
    if (status !== 200) throw Error('Remote is unavailable.')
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
      const {status, retryAfter} = await post('/access', {
        headers: {'Authorization': 'Bearer ' + token, 'X-Kybos': 'access'}
      })
      if (token !== read()) throw Error('Access changed in another tab. Reload the page.')
      if (status === 200) return true
      if (status === 409 || status === 429) throw Error(busyMessage(retryAfter) + ' Your access is saved.')
      if (status !== 401) throw Error('Could not check access. Your access is saved. Reload to try again.')
      forget()
      if (!link) throw Error('Invited access was revoked. Start a new draw to use your free allowance.')
    }
    if (!link) return false
    const code = invitation(link, origin)
    if (!code) throw Error('This link is incomplete. Open the full invitation from your host.')
    await accept(code)
    return connected()
  }

  async function draw() {
    const original = read()
    const guest = !valid(original)
    for (let attempt = 0; ; attempt++) {
      if (original !== read()) throw Error('Access changed in another tab.')
      const token = guest ? guestToken(storage, now()) : original
      const headers = {'Authorization': 'Bearer ' + token, 'X-Kybos': 'draw'}
      if (guest) headers['X-Liminal-Guest'] = '1'
      const {status, source, bytes, quota, retryAfter} = await post('/draw', {headers})
      switch (status) {
        case 200:
          if (source !== 'USB' || bytes.length !== 8192) throw Error(invalid)
          return bytes.buffer
        case 403: throw Error('Remote is unavailable. Try again later.')
        case 401:
          if (guest) throw Error('Remote is unavailable. Try again later.')
          if (read() === token) forget()
          throw Error('Invited access was revoked. Start a new draw to use your free allowance.')
        case 409:
          // Retry only when the server refused allocation before reading hardware.
          if (retryAfter || attempt === 3) throw Error(busyMessage(retryAfter))
          await pause(attempt)
          break
        case 429:
          if (!quota) throw Error(busyMessage(retryAfter))
          throw Error(guest ? 'You’ve used today’s 2 free draws. Try again after midnight UTC or connect a QREG-2000.' : 'Draw limit reached for this invitation. Try again later.')
        case 503: throw Error('Remote is unavailable. Try again later.')
        default: throw Error(invalid)
      }
    }
  }
  return {connected, forget, open, draw, changed: name => name === key}
}
