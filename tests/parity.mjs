import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {field,destination} from '../web/core.mjs'
const data=readFileSync(new URL('../ios/Liminal/Replay.bin',import.meta.url))
assert.deepEqual(data,readFileSync(new URL('../web/replay.bin',import.meta.url)))
const batch=data.buffer.slice(data.byteOffset,data.byteOffset+data.byteLength)
for(const [mode,count,lat,lon] of [
  ['power',26,41.38187357572401,2.1662628028403788],
  ['dense',26,41.38187357572401,2.1662628028403788],
  ['sparse',8,41.37792854338594,2.1658686237009306],
  ['single',undefined,41.37607644391544,2.172190793456366]
]) {
  const spot=field(batch,mode)
  assert.equal(spot.count,count)
  const [a,b]=destination(41.38,2.17,500,spot.target)
  assert.ok(Math.abs(lat-a)<1e-10 && Math.abs(lon-b)<1e-10)
}
console.log('Web results match the four iPhone replay targets.')
