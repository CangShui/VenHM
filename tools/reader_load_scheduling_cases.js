'use strict';
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const {stripTypeScriptTypes}=require('node:module');
const root=path.resolve(__dirname,'..'),log=path.join(root,'logs/reader-load-scheduling.log');
fs.mkdirSync(path.dirname(log),{recursive:true});
fs.writeFileSync(log,'TraceID=reader-load-tests 请求到达：生产调度、共享取消、缓存租约；HTTP/ImageKit为受控假件\n');
const read=p=>fs.readFileSync(path.join(root,p),'utf8').replace(/^import .*;\r?\n/gm,'').replace(/\bexport /g,'');
const tick=()=>new Promise(r=>setImmediate(r));
function env(){
 const requests=[],pipeline=[],released=[],cancelled=[],decoded=[],disk=new Map();
 let cookie='';
 let pipelineBytes=new ArrayBuffer(4);
 const ctx=vm.createContext({Map,Set,Promise,ArrayBuffer,Uint8Array,
  Log:{audit:(t,s,m)=>fs.appendFileSync(log,`TraceID=${t} [${s}] ${m}\n`),warn:()=>{}},
  CookieJar:{header:()=>cookie},imageCacheKey:(u,h,ck,tr)=>`${u}|${ck}|${tr}`,
  ImageTransforms:{cancel:t=>cancelled.push(t),apply:async b=>b},
  ImagePipeline:{fetch:async config=>{pipeline.push(config.url);return pipelineBytes}},
  fs:{OpenMode:{READ_ONLY:0},openSync:()=>({fd:1}),closeSync:()=>{}},
  CacheManager:{imageStore:()=>({
    has:key=>disk.has(key),
    touch:()=>{},
    getAsync:async key=>disk.get(key),
    putAsync:async(key,bytes)=>{disk.set(key,bytes)}
  })},
  HttpClient:{getBytes:(url,headers,trace,signal,progress)=>new Promise((resolve,reject)=>{
    const sub=signal?.subscribe(()=>reject(Error('IMAGE_REQUEST_CANCELLED')));
    requests.push({url,progress,resolve:(bytes=new ArrayBuffer(4))=>{signal?.unsubscribe(sub);resolve({ok:true,bytes})}});
  })},
  image:{createImageSource:()=>({
    getImageInfo:async()=>({size:{width:4000,height:6000}}),
    createPixelMap:async options=>{
      const size=options?.desiredSize??{width:4000,height:6000};
      decoded.push(size);
      return {size,getImageInfo:async()=>({size}),getPixelBytesNumber:()=>40*1024*1024,release:async()=>released.push(1)};
    },release:async()=>{}})}
 });
 const code=['RequestCancellation','ImageLoadQueue','ImageLoader'].map(n=>read(`entry/src/main/ets/network/${n}.ets`)).join('\n');
 vm.runInContext(stripTypeScriptTypes(code,{mode:'transform'})+'\nglobalThis.Q=ImageLoadQueue;globalThis.L=ImageLoader;globalThis.logicalId=logicalImageIdentity;',ctx);
 return{...ctx,requests,pipeline,released,cancelled,decoded,disk,setCookie:v=>{cookie=v},setPipelineBytes:v=>{pipelineBytes=v}};
}
const cfg=url=>({url,method:'GET',headers:new Map(),modifyImage:''});
let count=0;
async function test(name,fn){await fn();count++;fs.appendFileSync(log,`TraceID=reader-load-tests 响应返回 PASS ${name}\n`);}
(async()=>{
 await test('GIF bytes follow the same online, disk, memory and local paths without a second HTTP request',async()=>{
  const e=env(),gif=Uint8Array.from([71,73,70,56,57,97,1,0]).buffer;
  const start=e.L.acquireRequest(cfg('no-gif-extension'), 'gif-http',()=>true,false,true,600,0,'logical-gif');
  await tick();e.requests[0].resolve(gif);const online=await start;
  assert.equal(online.gif.bytes,gif);assert.equal(online.width,600);online.release();
  const mem=e.L.acquireMemoryLogical('logical-gif','gif-mem',600,0);
  assert.equal(mem.gif.bytes,gif);mem.release();
  e.L.onMemoryPressure();
  const disk=await e.L.acquireDiskLogical('logical-gif','gif-disk',()=>true,600);
  assert.equal(disk.gif.bytes,gif);disk.release();assert.equal(e.requests.length,1);
  e.setPipelineBytes(gif);
  const dynamic=await e.L.acquireRequest({...cfg('dynamic'),onLoadFailed:'fixture'},'gif-dynamic',()=>true,false,true,600,0,'logical-dyn');
  assert.equal(dynamic.gif.bytes,gif);dynamic.release();
  const local=await e.L.acquireRequest(cfg('file:///sandbox/chapter/PAGE.GIF'),'gif-local');
  assert.equal(local.gif.path,'/sandbox/chapter/PAGE.GIF');assert.equal(local.gif.bytes,undefined);local.release();
  const staticImage=await e.L.acquireRequest(cfg('file:///sandbox/chapter/PAGE.png'),'image-local');
  assert.equal(staticImage.gif,undefined);staticImage.release();
 });
 await test('export pin keeps the displayed page alive across widget retirement and cache clear',async()=>{
  const e=env(),pending=e.L.acquireRequest(cfg('album-page'),'view');await tick();
  e.requests[0].resolve();const view=await pending,album=view.retain();
  view.release();e.L.clearMemory();assert.equal(e.released.length,0);
  assert.equal(view.retain(),undefined);album.release();album.release();assert.equal(e.released.length,1);
 });
 await test('joining in flight replays the measured percentage and cancellation detaches just that view',async()=>{
  const e=env(),a=[],b=[];const acquire=(id,cb)=>e.L.acquireRequest(cfg('same'),id,()=>true,false,true,0,0,'page',cb);
  const first=acquire('a',(p,s)=>a.push([p,s]));await tick();e.requests[0].progress(24,8192);
  const second=acquire('b',(p,s)=>b.push([p,s]));assert.deepEqual(b,[[24,8192]]);
  const rejected=assert.rejects(first,/CANCELLED/);e.L.cancelOwned('a');await rejected;
  e.requests[0].progress(85,4096);assert.deepEqual(a,[[0,0],[24,8192]]);assert.deepEqual(b,[[24,8192],[85,4096]]);
  e.requests[0].resolve();(await second).release();assert.equal(e.requests.length,1);
 });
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
 await test('reader active budget retains 200MiB of pages for back-scroll and trims on reader exit',async()=>{
  const e=env();e.L.setReaderActive(true);
  const leases=[];
  for(let i=0;i<5;i++){
   const p=e.L.acquireRequest(cfg('page'+i),'t'+i,()=>true,false,false,1000,0,'id'+i);
   await tick();e.requests[i].resolve();leases.push(await p);
  }
  leases.slice(0,4).forEach(l=>l.release());
  assert.equal(e.released.length,0,'200MiB fits inside the 256MiB active-reader budget without eviction');
  const instant=e.L.acquireMemoryLogical('id0','back-scroll',1000,0);
  assert.ok(instant,'scrolling back hits memory synchronously with zero queue or network work');
  assert.equal(instant.width,1000);assert.equal(instant.height,1500);
  instant.release();
  e.L.setReaderActive(false);
  assert.equal(e.released.length,4,'leaving the reader trims idle bitmaps back to the 64MiB baseline');
  assert.equal(e.L.leaseBytes,40*1024*1024,'the visible lease remains alive');
  leases[4].release();
 });
 await test('disk-cached back-scroll bypasses saturated HTTP slots and source hooks',async()=>{
  const e=env(),first=e.L.acquireRequest(cfg('p1'),'first',()=>true,false,false,1000,0,'logical-p1');
  await tick();e.requests[0].resolve();const l1=await first;l1.release();
  e.L.onMemoryPressure();
  assert.equal(e.released.length,1,'memory pressure evicted the idle bitmap');
  assert.equal(e.L.acquireMemoryLogical('logical-p1','miss',1000,0),undefined);
  assert.equal(e.L.hasDiskLogical('logical-p1'),true);
  // Saturate all 4 HTTP producer slots with slow unresolved network requests.
  const slow=Array.from({length:4},(_,i)=>e.L.acquireRequest(cfg('slow'+i),'s'+i));
  await tick();assert.equal(e.requests.length,5);
  const fromDisk=await e.L.acquireDiskLogical('logical-p1','disk-fast',()=>true,1000,0);
  assert.ok(fromDisk,'local disk decode completes immediately without waiting on stalled HTTP slots');
  assert.equal(e.requests.length,5,'no extra HTTP transfer issued');
  fromDisk.release();
  e.requests.slice(1).forEach(r=>r.resolve());(await Promise.all(slow)).forEach(l=>l.release());
 });
 await test('dynamic onLoadFailed/onResponse pages cache in memory and disk for back-scroll while isolating cookie changes',async()=>{
  const e=env();e.setCookie('session=A');
  const dyn={url:'https://cdn-temp-1.invalid/img',method:'GET',headers:new Map(),modifyImage:'',onLoadFailed:()=>({url:'https://cdn-temp-2.invalid/img'})};
  const first=await e.L.acquireRequest(dyn,'dyn1',()=>true,false,true,1000,0,'eh:comic:ep:0');
  assert.equal(e.pipeline.length,1);
  first.release();
  assert.equal(e.released.length,0,'dynamic reader page stays in leaseCache after scrolling off-screen');
  const memHit=e.L.acquireMemoryLogical('eh:comic:ep:0','dyn-mem',1000,0);
  assert.strictEqual(memHit.pixelMap,first.pixelMap);
  assert.equal(e.pipeline.length,1,'back-scroll reuses decoded bitmap without re-fetching');
  memHit.release();
  e.L.onMemoryPressure();
  assert.equal(e.released.length,1);
  const diskHit=await e.L.acquireDiskLogical('eh:comic:ep:0','dyn-disk',()=>true,1000,0);
  assert.ok(diskHit,'after memory eviction, dynamic page decodes from persisted disk bytes');
  assert.equal(e.pipeline.length,1,'still zero network pipeline re-runs');
  diskHit.release();
  e.setCookie('session=B');
  assert.equal(e.L.acquireMemoryLogical('eh:comic:ep:0','cookie-changed',1000,0),undefined);
  assert.equal(e.L.hasDiskLogical('eh:comic:ep:0'),false,'account cookie change invalidates logical shortcut');
 });
 console.log(`PASS ${count} reader scheduling/cancellation/memory cases; deterministic production-method tests`);
})().catch(e=>{fs.appendFileSync(log,`TraceID=reader-load-tests 异常 ${e.stack}\n`);console.error(e);process.exitCode=1});
