import assert from 'node:assert/strict'
import {field,collector,destination} from '../web/core.mjs'
const bytes=new ArrayBuffer(8192)
assert.equal(field(bytes,'dense').count,2048)
assert.equal(field(bytes,'sparse').count,0)
assert.equal(field(bytes,'power').count,2048)
assert.deepEqual(field(bytes,'single').target,field(bytes,'dense').points[0])
// One sample per sector per round. Move two samples out of sector 0.
const uniform=new ArrayBuffer(8192), view=new DataView(uniform)
for(let i=0;i<2048;i++){
  view.setUint16(4*i,Math.floor(i%128/16)*8192,true)
  view.setUint16(4*i+2,i%16*4096,true)
}
view.setUint16(2,4096,true)
view.setUint16(514,4096,true)
assert.equal(field(uniform,'power').count,18) // 18 vs 14, dense wins
view.setUint16(514,8192,true)
assert.equal(field(uniform,'power').count,14) // 17 vs 14
assert.deepEqual(field(uniform,'power').target,field(uniform,'sparse').target)
assert.throws(()=>field(bytes.slice(2),'dense'))
assert.ok(destination(0,179.999,500,[1,Math.PI/2])[1]<-179)
assert.ok(destination(0,0,500,[1,0])[0]>0)
const frame=n=>{const f=new DataView(new ArrayBuffer(4098));f.setUint16(0,n,true);return f}
let add=collector()
add(frame(65535))
assert.deepEqual(add(frame(0)),bytes)
add=collector()
add(frame(1))
assert.throws(()=>add(frame(3)))
