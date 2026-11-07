'use strict';
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const {stripTypeScriptTypes}=require('node:module');
const root=path.resolve(__dirname,'..'),log=path.join(root,'logs/reader-load-scheduling.log');
fs.mkdirSync(path.dirname(log),{recursive:true});
fs.writeFileSync(log,'TraceID=reader-load-tests 请求到达：生产调度、共享取消、缓存租约；HTTP/ImageKit为受控假件\n');
const read=p=>fs.readFileSync(path.join(root,p),'utf8').replace(/^import .*;\r?\n/gm,'').replace(/\bexport /g,'');
const tick=()=>new Promise(r=>setImmediate(r));
function env(){
 const requests=[],released=[],cancelled=[],decoded=[],disk=new Map();
 const ctx=vm.createContext({Map,Set,Promise,ArrayBuffer,Uint8Array,
  Log:{audit:(t,s,m)=>fs.appendFileSync(log,`TraceID=${t} [${s}] ${m}\n`),warn:()=>{}},
  CookieJar:{header:()=>''},imageCacheKey:c=>c,
  ImageTransforms:{cancel:t=>cancelled.push(t),apply:async b=>b},
  CacheManager:{imageStore:()=>({
    getAsync:async key=>disk.get(key),
    putAsync:async(key,bytes)=>{disk.set(key,bytes)}
  })},
  HttpClient:{getBytes:(url,headers,trace,signal)=>new Promise((resolve,reject)=>{
    const sub=signal?.subscribe(()=>reject(Error('IMAGE_REQUEST_CANCELLED')));
    requests.push({url,resolve:()=>{signal?.unsubscribe(sub);resolve({ok:true,bytes:new ArrayBuffer(4)})}});
  })},
  image:{createImageSource:()=>({
    getImageInfo:async()=>({size:{width:4000,height:6000}}),
    createPixelMap:async options=>{
      const size=options?.desiredSize??{width:4000,height:6000};
      decoded.push(size);
      return {size,getPixelBytesNumber:()=>40*1024*1024,release:async()=>released.push(1)};
    },release:async()=>{}})}
 });
 const code=['RequestCancellation','ImageLoadQueue','ImageLoader'].map(n=>read(`entry/src/main/ets/network/${n}.ets`)).join('\n');
 vm.runInContext(stripTypeScriptTypes(code,{mode:'transform'})+'\nglobalThis.Q=ImageLoadQueue;globalThis.L=ImageLoader;',ctx);
 return{...ctx,requests,released,cancelled,decoded,disk};
}
const cfg=url=>({url,method:'GET',headers:new Map(),modifyImage:''});
let count=0;
async function test(name,fn){await fn();count++;fs.appendFileSync(log,`TraceID=reader-load-tests 响应返回 PASS ${name}\n`);}
(async()=>{
 await test('hundreds of retired rows never enter hooks; focus admitted first; cap remains four',async()=>{
  const e=env(),all=Array.from({length:100},(_,i)=>e.Q.enqueue('row'+i,false));
  const promises=all.map(t=>t.ready.catch(()=>{}));
  all.slice(0,99).forEach(t=>e.Q.cancel(t));e.Q.reprioritize(all[99],true);
  await tick();assert.equal(e.Q.active,1);assert.equal(e.Q.waiting.length,0);
  assert.equal(all.filter(t=>t.running).length,1);e.Q.finish(all[99]);await Promise.all(promises);
  const batch=Array.from({length:10},(_,i)=>e.Q.enqueue('limit'+i,i===9));
  const waits=batch.map(t=>t.ready.catch(()=>{}));await tick();
  assert.equal(e.Q.active,4);assert.equal(batch[9].running,true);
  batch.forEach(t=>{e.Q.cancel(t);e.Q.finish(t)});await Promise.all(waits);assert.equal(e.Q.active,0);
 });
 await test('offscreen queued tickets reject before occupied slots complete',async()=>{
  const e=env(),active=Array.from({length:4},(_,i)=>e.Q.enqueue('active'+i,false));
  await tick();const old=e.Q.enqueue('offscreen',false),rejected=assert.rejects(old.ready,/CANCELLED/);
  e.Q.cancel(old);await rejected;assert.equal(e.Q.active,4);e.Q.finish(old);assert.equal(e.Q.active,4);
  active.forEach(t=>e.Q.finish(t));await tick();assert.equal(e.Q.active,0);
 });
 await test('one shared consumer leaving never aborts the remaining consumer',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('shared'),'A'),b=e.L.acquireRequest(cfg('shared'),'B');
  const rejection=assert.rejects(a,/CANCELLED/);await tick();e.L.cancelOwned('A');await rejection;
  assert.equal(e.cancelled.length,0);assert.equal(e.requests.length,1);
  e.requests[0].resolve();const lease=await b;lease.release();assert.equal(e.released.length,0);
  e.L.clearMemory();await tick();assert.equal(e.released.length,1);
 });
 await test('last consumer cancellation destroys transfer; replacement request survives old cleanup',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('same'),'old'),rejection=assert.rejects(a,/CANCELLED/);
  await tick();e.L.cancelOwned('old');const b=e.L.acquireRequest(cfg('same'),'new');
  await rejection;await tick();assert.equal(e.requests.length,2);
  e.requests[1].resolve();const lease=await b;lease.release();assert.equal(e.L.active,0);
 });
 await test('64MiB cache releases idle pixels but never a visible lease; clear waits for last lease',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('one'),'one');await tick();e.requests[0].resolve();const l1=await a;l1.release();
  const b=e.L.acquireRequest(cfg('two'),'two');await tick();e.requests[1].resolve();const l2=await b;
  await tick();assert.equal(e.released.length,1);assert.equal(e.L.leaseBytes,40*1024*1024);
  e.L.clearMemory();assert.equal(e.released.length,1);l2.release();l2.release();await tick();assert.equal(e.released.length,2);
 });
 await test('queued shared transfer retires immediately without downloading',async()=>{
  const e=env(),active=Array.from({length:4},(_,i)=>e.L.acquireRequest(cfg('active'+i),'active'+i));
  await tick();const queued=e.L.acquireRequest(cfg('queued'),'queued'),rejected=assert.rejects(queued,/CANCELLED/);
  await tick();e.L.cancelOwned('queued');await rejected;assert.equal(e.L.waiting.length,0);
  e.requests.forEach(r=>r.resolve());(await Promise.all(active)).forEach(l=>l.release());assert.equal(e.requests.length,4);
 });
 await test('multi-image decode uses the requested physical width and preserves aspect ratio',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('large'),'small',()=>true,false,true,528);
  await tick();e.requests[0].resolve();const lease=await a;
  assert.deepEqual(JSON.parse(JSON.stringify(e.decoded)),[{width:528,height:792}]);
  assert.equal(lease.pixelMap.size.width,528);assert.equal(e.disk.size,1);lease.release();
 });
 await test('small and full reader maps never share decoded pixels but reuse the same disk bytes',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('variants'),'small',()=>true,false,false,528);
  await tick();e.requests[0].resolve();const small=await a;
  const full=await e.L.acquireRequest(cfg('variants'),'full',()=>true,false,false,2632);
  assert.notStrictEqual(small.pixelMap,full.pixelMap);
  assert.equal(full.pixelMap.size.width,2632);
  assert.equal(e.requests.length,1,'size changes decode cached bytes without another HTTP request');
  assert.equal(e.disk.size,1,'decoded variants never create separate disk payloads');
  small.release();full.release();
 });
 await test('images smaller than the decode cap retain their native dimensions',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('native'),'native',()=>true,false,false,8000);
  await tick();e.requests[0].resolve();const lease=await a;
  assert.deepEqual(JSON.parse(JSON.stringify(e.decoded)),[{width:4000,height:6000}]);lease.release();
 });
 await test('same-size consumers still share one map and one producer',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('sized'),'A',()=>true,false,false,528),
    b=e.L.acquireRequest(cfg('sized'),'B',()=>true,false,false,528);
  await tick();assert.equal(e.requests.length,1);e.requests[0].resolve();
  const [one,two]=await Promise.all([a,b]);assert.strictEqual(one.pixelMap,two.pixelMap);
  assert.equal(e.decoded.length,1);one.release();two.release();
 });
 await test('vertical multi-image spreads constrain decoder height as well as width',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('vertical'),'vertical',()=>true,false,false,2632,1133);
  await tick();e.requests[0].resolve();const lease=await a;
  assert.deepEqual(JSON.parse(JSON.stringify(e.decoded)),[{width:755,height:1133}]);lease.release();
 });
 await test('different cell heights never borrow the smaller decoded map',async()=>{
  const e=env(),a=e.L.acquireRequest(cfg('heights'),'small',()=>true,false,false,2632,600);
  await tick();e.requests[0].resolve();const small=await a;
  const larger=await e.L.acquireRequest(cfg('heights'),'large',()=>true,false,false,2632,1200);
  assert.equal(small.pixelMap.size.height,600);assert.equal(larger.pixelMap.size.height,1200);
  assert.notStrictEqual(small.pixelMap,larger.pixelMap);assert.equal(e.requests.length,1);
  small.release();larger.release();
 });
 console.log(`PASS ${count} reader scheduling/cancellation/memory cases; deterministic production-method tests`);
})().catch(e=>{fs.appendFileSync(log,`TraceID=reader-load-tests 异常 ${e.stack}\n`);console.error(e);process.exitCode=1});
