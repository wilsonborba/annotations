// Actual compiled candidate in fresh Chrome. Only anonymous public GETs leave the fixture.
import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, writeFileSync, statSync } from 'node:fs';
import { resolve, extname } from 'node:path';

const root = process.cwd();
const web = resolve(root, 'apps/cloud/build/web');
const out = resolve(root, '.cache/apple-ci');
const runtime = process.env.ANNOTATIONS_CHROME_RUNTIME || resolve(root, '.cache/c');
mkdirSync(runtime, { recursive: true });
mkdirSync(out, { recursive: true });
const reads = [], cache = new Map(), errors = [], cases = [], platformNavigation = [];
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const mime = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png', '.svg': 'image/svg+xml', '.ttf': 'font/ttf', '.woff2': 'font/woff2' };

async function publicRead(url, method = 'GET') {
  const cacheKey = method + ':' + url.href;
  if (!cache.has(cacheKey)) {
    cache.set(cacheKey, (async () => {
      const response = await fetch(url, { method, redirect: 'manual', signal: AbortSignal.timeout(20000), headers: { Accept: 'application/json' } });
      const chunks = []; let size = 0;
      for await (const chunk of response.body || []) {
        size += chunk.length;
        if (size > 8 * 1024 * 1024) throw Error('Public response exceeds bound');
        chunks.push(Buffer.from(chunk));
      }
      reads.push({ host: url.host, path: url.pathname, status: response.status, capturedAt: new Date().toISOString() });
      return { status: response.status, type: response.headers.get('content-type') || 'application/json', headers: method==='HEAD' ? Object.fromEntries(['content-length','x-content-sha256','etag'].map(k=>[k,response.headers.get(k)]).filter(x=>x[1]!==null)) : {}, bytes: Buffer.concat(chunks) };
    })());
  }
  return cache.get(cacheKey);
}
const server = createServer(async (req, res) => {
  try {
    if (!['GET', 'HEAD'].includes(req.method)) { res.writeHead(405).end(); return; }
    const parsed = new URL(req.url, 'http://127.0.0.1:18867');
    if (parsed.pathname === '/__public_read') {
      const remote = new URL(parsed.searchParams.get('url'));
      if (remote.protocol !== 'https:' || !['api.asodya.com', 'api.github.com'].includes(remote.host) || remote.username || remote.password) { res.writeHead(403).end(); return; }
      const result = await publicRead(remote, req.method);
      res.writeHead(result.status, { 'Content-Type': result.type, ...result.headers }); res.end(result.bytes); return;
    }
    let path = resolve(web, '.' + decodeURIComponent(parsed.pathname));
    if (path !== web && !path.startsWith(web + '/')) { res.writeHead(403).end(); return; }
    if (!existsSync(path) || !statSync(path).isFile()) path = web + '/index.html';
    res.setHeader('Content-Type', mime[extname(path)] || 'application/octet-stream');
    res.end(readFileSync(path));
  } catch { res.writeHead(503, { 'Content-Type': 'application/json' }).end('{}'); }
});
await new Promise(resolve => server.listen(18867, '127.0.0.1', resolve));
const chrome = spawn(process.env.CHROME_EXECUTABLE || 'google-chrome', ['--headless=new', '--no-sandbox', '--disable-dev-shm-usage', '--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--disable-features=PaintHolding', '--remote-debugging-port=18866', '--user-data-dir=' + resolve(runtime, 'profile'), 'about:blank'], { env: { ...process.env, TMPDIR: runtime }, stdio: 'ignore' });
let socket, id = 0;
const pending = new Map();
function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const current = ++id;
    const timer = setTimeout(() => { pending.delete(current); reject(Error('CDP timeout: ' + method)); }, 30000);
    pending.set(current, { resolve, reject, timer });
    socket.send(JSON.stringify({ id: current, method, params }));
  });
}
async function evaluate(expression) {
  return (await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })).result?.value;
}
async function screenshot(name) {
  const result = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
  writeFileSync(out + '/' + name + '.png', Buffer.from(result.data, 'base64'));
}
async function selectPlatform(label, expected, name) {
  await send('Input.dispatchMouseEvent', { type: 'mouseWheel', x: 200, y: 250, deltaX: 0, deltaY: -10000 });
  await delay(400);
  const point = await evaluate(`Array.from(document.querySelectorAll('[role=button]')).map(e=>({label:e.getAttribute('aria-label')||e.innerText||'',r:e.getBoundingClientRect()})).filter(x=>x.label.includes(${JSON.stringify(label)})&&x.r.width>2&&x.r.y>=0&&x.r.y<innerHeight).map(x=>({x:x.r.x+x.r.width/2,y:x.r.y+x.r.height/2}))[0]`);
  if (!point) throw Error('Platform selector not visible: ' + label);
  await send('Input.dispatchMouseEvent', {type:'mousePressed',button:'left',clickCount:1,...point});
  await send('Input.dispatchMouseEvent', {type:'mouseReleased',button:'left',clickCount:1,...point});
  await delay(700);
  const query = await evaluate("new URL(location.href).searchParams.get('platform')");
  if (query !== expected) throw Error('Platform navigation did not reach ' + expected);
  await screenshot(name);
  platformNavigation.push({name,platform:expected,method:'actual pointer',query});
}
const fetchProxy = `const originalFetch = window.fetch.bind(window);
window.blockedRemoteMutations=[];
window.fetch = (input,options) => {
  const url = new URL(typeof input==='string'?input:input.url,location.href);
  if(url.origin===location.origin) return originalFetch(input,options);
  const method=options?.method||input.method||'GET';
  if(!['GET','HEAD'].includes(method)||url.protocol!=='https:'||!['api.asodya.com','api.github.com'].includes(url.host)) {
    window.blockedRemoteMutations.push({method,host:url.host});
    return Promise.resolve(new Response('{}',{status:403,headers:{'Content-Type':'application/json'}}));
  }
  return originalFetch('/__public_read?url='+encodeURIComponent(url.href),{method,credentials:'omit'});
};`;
try {
  let pages;
  for (let attempt = 0; attempt < 80; attempt++) {
    try { pages = await (await fetch('http://127.0.0.1:18866/json/list')).json(); break; } catch { await delay(250); }
  }
  if (!pages) throw Error('Chrome DevTools unavailable');
  socket = new WebSocket(pages.find(page => page.type === 'page').webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.addEventListener('open', resolve, { once: true }); socket.addEventListener('error', reject, { once: true }); });
  socket.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id) {
      const request = pending.get(message.id);
      if (request) {
        pending.delete(message.id); clearTimeout(request.timer);
        message.error ? request.reject(Error(message.error.message)) : request.resolve(message.result);
      }
    } else if (message.method === 'Runtime.exceptionThrown') errors.push(message.params.exceptionDetails.text);
  });
  await send('Page.enable'); await send('Runtime.enable'); await send('Network.enable');
  await send('Network.setBlockedURLs', { urls: ['*://*/apps/api/v1/telemetry/*'] });
  let scriptId;
  const fullPages = [['overview', '/v1/home'], ['features', '/v1/home/features'], ['how', '/v1/home/how-it-works'], ['engineering', '/v1/home/engineering'], ['download', '/v1/home/download']];
  const focused = process.env.ANNOTATIONS_WEB_CAPTURE_FOCUSED === 'true';
  const selectedPages = focused ? fullPages.filter(([page]) => ['overview', 'download'].includes(page)) : fullPages;
  for (const [page, path] of selectedPages)
    for (const locale of ['en', 'pt-BR', 'th']) for (const theme of ['light', 'dark'])
      for (const [form, width, height] of [['desktop', 1440, 900], ['tablet', 800, 1100], ['phone', 390, 844]]) {
        if (scriptId) await send('Page.removeScriptToEvaluateOnNewDocument', { identifier: scriptId });
        ({ identifier: scriptId } = await send('Page.addScriptToEvaluateOnNewDocument', { source: fetchProxy + `localStorage.setItem('flutter.annotations.locale',JSON.stringify(${JSON.stringify(locale)}));localStorage.setItem('flutter.annotations.theme',JSON.stringify(${JSON.stringify(theme)}));` }));
        await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
        await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: theme }] });
        await send('Page.navigate', { url: 'http://127.0.0.1:18867' + path });
        console.log('Navigated',page,locale,theme,form);
        let ready = false;
        for (let i = 0; i < 60; i++) {
          await delay(300);
          ready = await evaluate("!!document.querySelector('flutter-view')");
          if (ready) break;
        }
        if (!ready) throw Error('Flutter view missing');
        await delay(12000);
        await evaluate("setTimeout(()=>document.querySelector('flt-semantics-placeholder')?.click(),0); true");
        for (let i = 0; i < 60; i++) {
          await delay(300);
          ready = await evaluate("document.querySelectorAll('flt-semantics').length > 5");
          if (ready) break;
        }
        if (!ready) throw Error('Flutter semantics missing');
        await delay(500);
        const labels = await evaluate("Array.from(document.querySelectorAll('flt-semantics')).map(e=>e.getAttribute('aria-label')||e.innerText||'').filter(Boolean)");
        if (page === 'download') {
          const heading = { en: 'Download', 'pt-BR': 'Baixar', th: 'ดาวน์โหลด' }[locale];
          if (!labels.some(label => label.includes(heading))) throw Error('Localized heading missing');
          if (!labels.some(label => label.includes('macOS 14+'))) throw Error('Mac minimum missing');
        }
        const outside = await evaluate("Array.from(document.querySelectorAll('[role=button]')).map(e=>({label:e.getAttribute('aria-label')||'',r:e.getBoundingClientRect()})).filter(x=>x.r.width>2&&x.r.y>=0&&x.r.y<64&&(x.r.x < -1||x.r.right > innerWidth+1)).map(x=>x.label)");
        if (outside.length) throw Error('Header control outside viewport');
        const name = [page, locale, theme, form].join('-');
        await screenshot(name);
        cases.push({ name, viewport: [width, height], locale, theme, labels, blockedRemoteMutations: await evaluate('window.blockedRemoteMutations') });
        if (page === 'download') {
          if (!labels.some(label=>label.includes('iPad (iPadOS 13+)')) || !labels.some(label=>label.includes('iPhone (iOS 13+)'))) throw Error('Distinct Apple systems missing');
          await selectPlatform('iPad (iPadOS 13+)', 'ipados', name + '-apple-platforms');
          await selectPlatform('iPhone (iOS 13+)', 'ios', name + '-iphone-installation');
          if (locale === 'en' && theme === 'light') {
            await send('Page.reload'); await delay(12500);
            await evaluate("setTimeout(()=>document.querySelector('flt-semantics-placeholder')?.click(),0); true"); await delay(500);
            if (await evaluate("new URL(location.href).searchParams.get('platform')") !== 'ios') throw Error('Direct platform refresh lost selection');
            await screenshot(name + '-iphone-direct');
            platformNavigation.push({name:name+'-iphone-direct',platform:'ios',method:'browser refresh',query:'ios'});
          }
        }
        writeFileSync(out + '/web-receipt.json', JSON.stringify({ source: process.env.GITHUB_SHA || 'local', matrix: focused ? 'focused-overview-download' : 'full-five-section', scope: 'Actual compiled candidate, fresh Chrome; anonymous public GET proxy; no credentials; remote mutations blocked; not authenticated acceptance', cases, platformNavigation, errors, publicReads: reads }, null, 2));
        console.log('Captured', name);
      }
  if (errors.length) throw Error('Runtime exceptions: ' + errors.join('; '));
} finally {
  socket?.close(); chrome.kill('SIGTERM');
  for (const request of pending.values()) clearTimeout(request.timer);
  server.closeAllConnections(); await new Promise(resolve => server.close(resolve));
}
