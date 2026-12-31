import assert from 'node:assert/strict'
import {bluetooth} from '../web/core.mjs'
import {test} from 'node:test'

for(const scenario of ['success','gap','disconnect','alarm','invalid status','timeout','initial alarm','new failure','stale','reset','invalid counter','missing failures','fractional','negative','zero blocks']){
  test(scenario,async t=>{
    const device=new EventTarget(), data=new EventTarget()
    const status={board:'revb',ready:true,hv:true,raw:false,healthy:true,failed:2,stalled:false,blocks:4}
    let reads=0, started=false
    const initial={'initial alarm':{healthy:false},'invalid counter':{blocks:'4'},'zero blocks':{blocks:0},'missing failures':{failed:undefined}}
    const final={alarm:{healthy:false},'new failure':{failed:3},stale:{blocks:4},reset:{blocks:1},fractional:{blocks:5.5},negative:{failed:-1}}
    const stat={readValue:async()=>{
      const changes=reads++===0 ? initial[scenario] : {blocks:5,...final[scenario]}
      return new TextEncoder().encode(reads===2 && scenario==='invalid status'?'{}!':JSON.stringify({...status,...changes}))
    }}
    const service={getCharacteristic:async id=>id.startsWith('51b10002')?data:stat}
    let disconnected=false, clock=0
    const server={connect:async()=>server, getPrimaryService:async()=>service,disconnect:()=>{disconnected=true}}
    device.gatt=server
    Object.defineProperty(navigator,'bluetooth',{value:{requestDevice:async()=>device},configurable:true})
    t.after(()=>delete navigator.bluetooth)
    t.mock.method(performance,'now',()=>clock)
    t.mock.timers.enable({apis:['setTimeout']})
    data.startNotifications=async()=>{started=true}
    data.stopNotifications=async()=>{}
    function frame(n){
      const packet=new DataView(new ArrayBuffer(202))
      packet.setUint16(0,n,true)
      data.value=packet
      data.dispatchEvent(new Event('characteristicvaluechanged'))
    }
    const result=bluetooth()
    if(Object.hasOwn(initial,scenario)){
      await assert.rejects(result,/health check/)
      assert.equal(started,false)
      assert.equal(disconnected,true)
      return
    }
    await new Promise(resolve=>setImmediate(resolve))
    frame(123) // discarded during the settle window
    clock=1600
    if(scenario==='disconnect') device.dispatchEvent(new Event('gattserverdisconnected'))
    else if(scenario==='timeout')t.mock.timers.tick(25001)
    else if(scenario==='gap'){frame(1);frame(3)}
    else for(let i=65535;i<65535+41;i++) frame(i)
    if(scenario==='success'){assert.deepEqual(await result,new ArrayBuffer(8192));assert.equal(reads,2)}
    else await assert.rejects(result,({disconnect:/disconnected/,gap:/frame lost/,alarm:/health check/,'invalid status':/Incomplete/,timeout:/timed out/})[scenario] ?? /health check|no new health block/)
    assert.equal(disconnected,true)
  })
}
