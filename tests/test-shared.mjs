import test from 'node:test'
import assert from 'node:assert/strict'
import {invitation,sharedDevice} from '../web/shared.mjs'

const origin='https://shared.example.org'
const code='ab'.repeat(32), token='cd'.repeat(32)
const link=origin+'/#'+code
function fixture(...statuses) {
  const values=new Map(), calls=[]
  const storage={
    setItem:(key,value)=>values.set(key,value),
    getItem:key=>values.get(key),
    removeItem:key=>values.delete(key)
  }
  const open=()=>sharedDevice({storage,origin,pause:async()=>{},send:async(url,options)=>{
    calls.push({url,...options})
    const status=statuses.shift()
    if(status instanceof Response)return status
    if(status===undefined)throw Error('offline')
    if(url.endsWith('/redeem'))return Response.json({token},{status})
    return new Response(new Uint8Array(8192),{status,headers:{'X-Source':'USB'}})
  }})
  return {open,calls,storage}
}

test('invitation must be canonical, HTTPS and same-origin',()=>{
  assert.equal(invitation(link,origin),code)
  for(const other of [link+'0',link.replace('shared.','other.'),link.replace('/#','/?x=1#'),link.replace('/#','/join#'),
    link.replace('https','http'), link.replace(code,token.toUpperCase()), link.replace('#','%23')])
    assert.equal(invitation(other,origin),null)
  assert.throws(()=>sharedDevice({origin:'http://shared.example.org'}))
})

test('single-use redemption persists for a second visit, with no cookies or redirects',async()=>{
  const {open,calls}=fixture(200,200)
  const client=open()
  assert.equal(client.connected(),false)
  await assert.rejects(client.draw())
  await assert.rejects(client.open('bad'))
  assert.equal(calls.length,0)
  await client.open(link)
  const next=open()
  assert.equal(next.connected(),true)
  assert.equal((await next.draw()).byteLength,8192)
  assert.equal(calls[0].url,origin+'/redeem')
  assert.deepEqual(JSON.parse(calls[0].body),{invite:code})
  assert.equal(calls[0].headers.Authorization,undefined)
  assert.equal(calls[1].url,origin+'/draw')
  assert.equal(calls[1].headers.Authorization,'Bearer '+token)
  assert.equal(calls[1].headers['X-Kybos'],'draw')
  assert.equal(calls[1].body,undefined)
  for(const request of calls){
    assert.equal(request.method,'POST')
    assert.equal(request.credentials,'omit')
    assert.equal(request.redirect,'error')
    assert.equal(request.mode,'same-origin')
    assert.equal(request.cache,'no-store')
    assert.equal(request.referrerPolicy,'no-referrer')
  }
  next.forget()
  assert.equal(client.connected(),false)
})

test('never consume an invitation without storage, never save an invalid credential',async()=>{
  const {open,calls,storage}=fixture(Response.json({token:'bad'}))
  const client=open()
  await assert.rejects(client.open(link))
  assert.equal(client.connected(),false)
  storage.setItem=()=>{throw Error('storage disabled')}
  await assert.rejects(client.open(link))
  assert.equal(calls.length,1)
})

test('only retry busy responses and stop after four attempts',async()=>{
  for(const status of [undefined,302,401,403,429,503,409]){
    const {open,calls}=fixture(200,status,status,status,status)
    const client=open()
    await client.open(link)
    await assert.rejects(client.draw())
    assert.equal(calls.length,status===409?5:2)
    assert.equal(client.connected(),![401,403].includes(status))
  }
  const {open}=fixture(200,409,200)
  const client=open()
  await client.open(link)
  assert.equal((await client.draw()).byteLength,8192)
})

test('reject the wrong source and incomplete or oversized batches',async()=>{
  for(const [length,source] of [[8192,'Replay'],[8191,'USB'],[8193,'USB']]){
    const {open}=fixture(200,new Response(new Uint8Array(length),{headers:{'X-Source':source}}))
    const client=open()
    await client.open(link)
    await assert.rejects(client.draw())
  }
})

test('no invitation or credential means no access and no network request',async()=>{
  const {open,calls}=fixture()
  assert.equal(await open().open(),false)
  assert.deepEqual(calls,[])
})

test('check saved access before using another single-use link, without a draw',async()=>{
  const {open,calls}=fixture(200,200)
  assert.equal(await open().open(link),true)
  assert.equal(await open().open(origin+'/#'+'ef'.repeat(32)),true)
  assert.deepEqual(calls.map(request=>request.url),[origin+'/redeem',origin+'/access'])
  assert.deepEqual(calls[1].headers,{'Authorization':'Bearer '+token,'X-Kybos':'access'})
  assert.equal(calls[1].body,undefined)
})

test('transient access failures do not remove a saved credential',async()=>{
  const {open}=fixture(200,503,undefined,200)
  await open().open(link)
  await assert.rejects(open().open())
  await assert.rejects(open().open())
  assert.equal(open().connected(),true)
  assert.equal(await open().open(),true)
})

test('revoked and expired links return to the invitation screen',async()=>{
  const {open,calls}=fixture(200,401,410)
  await open().open(link)
  await assert.rejects(open().open(),/revoked/)
  assert.equal(open().connected(),false)
  await assert.rejects(open().open(link),/expired/)
  assert.equal(open().connected(),false)
  assert.deepEqual(calls.map(request=>request.url),[origin+'/redeem',origin+'/access',origin+'/redeem'])
})

test('a new invitation replaces revoked access on the same visit',async()=>{
  const {open,calls}=fixture(200,401,200)
  await open().open(link)
  assert.equal(await open().open(origin+'/#'+'ef'.repeat(32)),true)
  assert.deepEqual(calls.map(request=>request.url),[origin+'/redeem',origin+'/access',origin+'/redeem'])
})
