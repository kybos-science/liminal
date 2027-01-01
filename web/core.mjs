export function field(bytes, mode) {
  if (bytes.byteLength !== 8192) throw Error('Incomplete draw')
  const view = new DataView(bytes), counts = Array(128).fill(0), points = []
  for (let i=0; i<8192; i+=4) {
    const u=(view.getUint16(i,true)+.5)/65536, v=(view.getUint16(i+2,true)+.5)/65536
    counts[Math.floor(u*8)*16+Math.floor(v*16)]++
    points.push([Math.sqrt(u),v*2*Math.PI])
  }
  if (mode==='single') return {points, target:points[0]}
  // Break ties by the order of angle in the first sample.
  const start = Math.floor(points[0][1]*64/Math.PI)
  const high=Math.max(...counts), low=Math.min(...counts)
  const dense=mode==='dense' || (mode==='power' && high-16>=16-low)
  const extreme=dense ? high : low
  let cell=start
  while(counts[cell]!==extreme) cell=(cell+1)%128
  return {points, count:extreme, target:[Math.sqrt((Math.floor(cell/16)+.5)/8),(cell%16+.5)*Math.PI/8]}
}

export function destination(lat,lon,meters,[fraction,angle]) {
  const rad=Math.PI/180, distance=fraction*meters/6371000, p=lat*rad
  const q=Math.asin(Math.sin(p)*Math.cos(distance)+Math.cos(p)*Math.sin(distance)*Math.cos(angle))
  const delta=Math.atan2(Math.sin(angle)*Math.sin(distance)*Math.cos(p),Math.cos(distance)-Math.sin(p)*Math.sin(q))
  return [q/rad,(lon+delta/rad+540)%360-180]
}

export function collector() {
  const bytes=new Uint8Array(8192)
  let seq, offset=0
  return frame=>{
    if(frame.byteLength<3) throw Error('Short frame')
    const n=frame.getUint16(0,true)
    if(seq!==undefined && n!==seq) throw Error('BLE frame lost. Try again.')
    seq=(n+1)%65536
    const size=Math.min(frame.byteLength-2,bytes.length-offset)
    bytes.set(new Uint8Array(frame.buffer,frame.byteOffset+2,size),offset)
    offset+=size
    if(offset===bytes.length) return bytes.buffer
  }
}

function validateStatus(value, previous) {
  const counter=n=>Number.isInteger(n) && n>=0 && n<=0xffffffff
  let s
  try { s=JSON.parse(new TextDecoder().decode(value)) }
  catch { throw Error('Incomplete QREG-2000 status. Reconnect and try again.') }
  if(!(s?.board==='revb' && s.ready===true && s.healthy===true && s.hv===true &&
       s.raw===false && s.stalled===false && counter(s.failed) && counter(s.blocks) && s.blocks>0))
    throw Error('QREG-2000 is warming up or failed a health check. Draw discarded.')
  if(previous && (s.failed!==previous.failed || s.blocks<=previous.blocks))
    throw Error('QREG-2000 reported a failure or no new health block. Draw discarded.')
  return s
}

export async function bluetooth(progress=()=>{}) {
  if(!navigator.bluetooth) throw Error('Use Chrome on Android over HTTPS or localhost.')
  const uuid=n=>'51b1000'+n+'-8e4e-4b8a-9e0b-2a1d3c6f9d42'
  const device=await navigator.bluetooth.requestDevice({
    filters:[{name:'Kybos QREG'}], optionalServices:[uuid(1)]
  })
  let timer, disconnected, data, onFrame
  const stop = new Promise((_,reject)=>{
    disconnected=()=>reject(Error('QREG-2000 disconnected. Draw discarded.'))
    device.addEventListener('gattserverdisconnected',disconnected)
    timer=setTimeout(()=>reject(Error('Bluetooth timed out. Check the board and retry.')),25000)
  })
  // Guard discovery and the status read as well as the stream.
  const wait=operation=>Promise.race([operation,stop])
  try {
    progress('Connecting to QREG-2000…')
    const server=await wait(device.gatt.connect())
    const service=await wait(server.getPrimaryService(uuid(1)))
    data=await wait(service.getCharacteristic(uuid(2)))
    const stat=await wait(service.getCharacteristic(uuid(4)))
    progress('Checking board readiness…')
    const before=validateStatus(await wait(stat.readValue()))
    const add=collector()
    await wait(data.startNotifications())
    const after=performance.now()+1500
    progress('Letting the stream settle…')
    const result=await wait(new Promise((resolve,reject)=>{
      let received=0
      onFrame=e=>{
        if(performance.now()<after) return
        try {
          const batch=add(e.target.value)
          received+=e.target.value.byteLength-2
          progress('Reading '+Math.min(8192,received).toLocaleString('en')+' / 8,192 bytes…')
          if(batch) resolve(batch)
        } catch(error){ reject(error) }
      }
      data.addEventListener('characteristicvaluechanged',onFrame)
    }))
    data.removeEventListener('characteristicvaluechanged',onFrame)
    await wait(data.stopNotifications())
    progress('Checking board health…')
    validateStatus(await wait(stat.readValue()),before)
    return result
  } finally {
    clearTimeout(timer)
    device.removeEventListener('gattserverdisconnected',disconnected)
    if(onFrame) data.removeEventListener('characteristicvaluechanged',onFrame)
    device.gatt.disconnect()
  }
}
