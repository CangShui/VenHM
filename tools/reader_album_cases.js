'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const {stripTypeScriptTypes} = require('node:module');
const root = path.join(__dirname, '..');
const source = fs.readFileSync(path.join(root, 'entry/src/main/ets/features/ReaderAlbum.ets'), 'utf8')
  .replace(/^import .*;\r?\n/gm, '').replace('export class', 'class');
const log = path.join(root, 'logs/reader-album-cases.log');
fs.mkdirSync(path.dirname(log), {recursive:true});
fs.writeFileSync(log, '');

async function check(mode) {
  const calls = [];
  const record = step => { calls.push(step); fs.appendFileSync(log, `TraceID=album-${mode} ${step}\n`); };
  const pixel = {};
  const ctx = vm.createContext({
    AppContext:{cacheDir:'/cache',context:{}}, fileUri:{getUriFromPath:p=>'file://'+p},
    image:{createImagePacker:()=>({
      packToFile:async(p,fd,config)=>{assert.equal(p,pixel);assert.equal(fd,1);assert.equal(config.format,'image/png');
        record('编码当前页');if(mode==='encoder-error') throw Error('encoder')},
      release:async()=>record('关闭编码器')})},
    fs:{OpenMode:{CREATE:1,WRITE_ONLY:2,TRUNC:4},open:async p=>({fd:p.startsWith('/cache/')?1:2}),
      close:async f=>record('关闭文件'+f.fd),accessSync:()=>true,unlink:async()=>record('删除临时图'),
      copyFile:async(p,fd)=>{assert.match(p,/\/cache\/.*-p24\.png$/);assert.equal(fd,2);record('写入授权相册地址');
        if(mode==='write-error')throw Error('write')}},
    photoAccessHelper:{PhotoType:{IMAGE:1},getPhotoAccessHelper:()=>({
      showAssetsCreationDialog:async(uris,config)=>{assert.match(uris[0],/^file:\/\/\/cache\//);
        assert.equal(config[0].fileNameExtension,'png');record('询问用户');return mode==='cancel'?[]:['file://media/test']}})}
  });
  const album = vm.runInContext(stripTypeScriptTypes(source,{mode:'transform'})+'\nReaderAlbum',ctx);
  const save = album.save({pixelMap:pixel,release:()=>record('归还图片')},24,()=>mode!=='left');
  if(mode.endsWith('error')) await assert.rejects(save);
  else assert.equal(await save,mode==='success');
  assert.equal(calls.filter(x=>x==='归还图片').length,1);
  assert.equal(calls.at(-1),'删除临时图');
  assert.equal(calls.includes('询问用户'),mode!=='encoder-error'&&mode!=='left');
  assert.equal(calls.includes('写入授权相册地址'),mode==='success'||mode==='write-error');
  if(calls.includes('写入授权相册地址')) assert.ok(calls.includes('关闭文件2'));
}
(async()=>{for(const m of ['success','cancel','left','encoder-error','write-error'])await check(m);
  console.log('PASS 5 reader album export cases (mock photo dialog and filesystem)');})().catch(e=>{console.error(e);process.exitCode=1});
