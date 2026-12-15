// Actual Chrome capture of the compiled candidate. No signed-in profile is used.
import {createServer} from 'node:http';
import {spawn} from 'node:child_process';
import {existsSync,mkdirSync,readFileSync,writeFileSync,statSync} from 'node:fs';
import {resolve,extname} from 'node:path';
const root=process.cwd(), web=resolve(root,'apps/cloud/build/web'), out=resolve(root,'.cache/apple-ci');
mkdirSync(resolve(root,'.cache/c'),{recursive:true});mkdirSync(out,{recursive:true});
const mime={'.html':'text/html','.js':'text/javascript','.json':'application/json','.wasm':'application/wasm','.png':'image/png','.svg':'image/svg+xml','.ttf':'font/ttf','.woff2':'font/woff2'};
const server=createServer((req,res)=>{let path;try{path=resolve(web,'.'+decodeURIComponent(new URL(req.url,'http://127.0.0.1').pathname));}catch{res.writeHead(400).end();return;}if(!path.startsWith(web+'/')&&path!==web){res.writeHead(403).end();return;}if(!existsSync(path)||!statSync(path).isFile())path=web+'/index.html';res.setHeader('Content-Type',mime[extname(path)]||'application/octet-stream');res.end(readFileSync(path));});
await new Promise(r=>server.listen(18867,'127.0.0.1',r));
const chrome=spawn(process.env.CHROME_EXECUTABLE||'google-chrome',['--headless=new','--no-sandbox','--disable-dev-shm-usage','--remote-debugging-port=18866','--user-data-dir='+resolve(root,'.cache/c/profile'),'about:blank'],{env:{...process.env,TMPDIR:resolve(root,'.cache/c')},stdio:'ignore'});
const delay=ms=>new Promise(r=>setTimeout(r,ms));
let socket;const pending=new Map();let id=0;const errors=[],blocked=[],publicReads=[];
try{
 let pages;for(let i=0;i<80;i++){try{pages=await(await fetch('http://127.0.0.1:18866/json/list')).json();break;}catch{await delay(250);}}
 if(!pages)throw Error('Chrome did not expose DevTools');
 socket=new WebSocket(pages.find(p=>p.type==='page').webSocketDebuggerUrl);
 await new Promise((r,j)=>{socket.addEventListener('open',r,{once:true});socket.addEventListener('error',j,{once:true});});
 function send(method,params={}){return new Promise((resolve,reject)=>{const call=++id;pending.set(call,{resolve,reject});socket.send(JSON.stringify({id:call,method,params}));});}
 socket.addEventListener('message',async event=>{const m=JSON.parse(event.data);if(m.id){const p=pending.get(m.id);if(p){pending.delete(m.id);m.error?p.reject(Error(m.error.message)):p.resolve(m.result);}return;}if(m.method==='Runtime.exceptionThrown')errors.push(m.params.exceptionDetails.text);if(m.method==='Fetch.requestPaused'){const r=m.params.request,u=new URL(r.url);const local=u.origin==='http://127.0.0.1:18867';if(local){await send('Fetch.continueRequest',{requestId:m.params.requestId});}else if(r.method==='GET'&&u.protocol==='https:'&&['api.asodya.com','api.github.com'].includes(u.host)&&!u.username&&!u.password){try{const response=await fetch(r.url,{redirect:'manual',signal:AbortSignal.timeout(20000),headers:{Accept:r.headers.Accept||'application/json'}});const chunks=[];let size=0;for await(const chunk of response.body){size+=chunk.length;if(size>8*1024*1024)throw Error('Public response exceeds bound');chunks.push(Buffer.from(chunk));}publicReads.push({host:u.host,path:u.pathname,status:response.status});await send('Fetch.fulfillRequest',{requestId:m.params.requestId,responseCode:response.status,responseHeaders:[{name:'Content-Type',value:response.headers.get('content-type')||'application/json'},{name:'Access-Control-Allow-Origin',value:'http://127.0.0.1:18867'},{name:'Access-Control-Allow-Credentials',value:'true'}],body:Buffer.concat(chunks).toString('base64')});}catch{await send('Fetch.fulfillRequest',{requestId:m.params.requestId,responseCode:503,body:Buffer.from('{}').toString('base64')});}}else{blocked.push({method:r.method,host:u.host});await send('Fetch.failRequest',{requestId:m.params.requestId,errorReason:'BlockedByClient'});}}});
 await send('Page.enable');await send('Runtime.enable');await send('Fetch.enable',{patterns:[{urlPattern:'*',requestStage:'Request'}]});
 const evaluate=async expression=>(await send('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true})).result?.value;
 let scriptId;const cases=[];
 for(const [page,path] of [['overview','/v1/home'],['features','/v1/home/features'],['download','/v1/home/download']])for(const locale of ['en','pt-BR','th'])for(const theme of ['light','dark'])for(const [form,width,height] of [['desktop',1440,900],['tablet',800,1100],['phone',390,844]]){
  if(scriptId)await send('Page.removeScriptToEvaluateOnNewDocument',{identifier:scriptId});
  ({identifier:scriptId}=await send('Page.addScriptToEvaluateOnNewDocument',{source:`localStorage.setItem('flutter.annotations.locale',JSON.stringify(${JSON.stringify(locale)}));localStorage.setItem('flutter.annotations.theme',JSON.stringify(${JSON.stringify(theme)}));`}));
  await send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false});
  await send('Emulation.setEmulatedMedia',{features:[{name:'prefers-color-scheme',value:theme}]});
  await send('Page.navigate',{url:'http://127.0.0.1:18867'+path});
  let ready=false;for(let i=0;i<60;i++){await delay(300);ready=await evaluate("document.querySelector('flt-semantics-placeholder')?.click(); !!document.querySelector('flutter-view') && document.querySelectorAll('flt-semantics').length > 5");if(ready)break;}
  if(!ready)throw Error('Flutter first frame/semantics missing');
  await delay(2500);
  const labels=await evaluate("Array.from(document.querySelectorAll('flt-semantics')).map(e=>e.getAttribute('aria-label')||e.innerText||'').filter(Boolean)");
  if(page==='download'){
   const heading={'en':'Download','pt-BR':'Baixar','th':'ดาวน์โหลด'}[locale];
   if(!labels.some(x=>x.includes(heading)))throw Error('Localized download heading missing: '+locale);
   if(!labels.some(x=>x.includes('macOS 14+')))throw Error('Mac minimum missing');

  }
  const outside=await evaluate(`Array.from(document.querySelectorAll('[role=button]')).map(e=>({label:e.getAttribute('aria-label')||'',r:e.getBoundingClientRect()})).filter(x=>x.r.width>2&&x.r.y>=0&&x.r.y<64&&(x.r.x < -1||x.r.right > innerWidth+1)).map(x=>x.label)`);
  if(outside.length)throw Error('Header control outside viewport');
  const name=[page,locale,theme,form].join('-');
  const shot=await send('Page.captureScreenshot',{format:'png',captureBeyondViewport:false});writeFileSync(out+'/'+name+'.png',Buffer.from(shot.data,'base64'));
  cases.push({name,viewport:[width,height],locale,theme,labels});
  writeFileSync(out+'/web-receipt.json',JSON.stringify({source:process.env.GITHUB_SHA||'local',scope:'Actual compiled candidate in fresh Chrome; anonymous public GET proxy for localhost CORS; no credentials forwarded; all remote mutations blocked; not authenticated acceptance',cases,errors,blocked,publicReads},null,2));
  console.log('Captured',name);
  if(page==='download'){
   let found=labels.some(x=>x.includes('15.1'));
   for(let i=0;!found&&i<7;i++){
    await send('Input.dispatchMouseEvent',{type:'mouseWheel',x:width/2,y:height-100,deltaX:0,deltaY:500});await delay(450);
    found=await evaluate("Array.from(document.querySelectorAll('flt-semantics')).some(e=>(e.getAttribute('aria-label')||e.innerText||'').includes('15.1'))");
   }
   if(!found)throw Error('iOS provisioning/minimum missing after scroll');
   const lower=await send('Page.captureScreenshot',{format:'png',captureBeyondViewport:false});writeFileSync(out+'/'+name+'-apple-platforms.png',Buffer.from(lower.data,'base64'));
  }

 }
 if(errors.length)throw Error('Runtime exceptions: '+errors.join('; '));
}finally{socket?.close();chrome.kill('SIGTERM');await new Promise(r=>server.close(r));}
