'use strict';
// Network-first, no persistent caching: never store auth, product photos or inventory.
self.addEventListener('install', event => event.waitUntil(self.skipWaiting()));
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
self.addEventListener('fetch', event => {
  const req=event.request;
  if(req.method!=='GET'||req.mode!=='navigate'||new URL(req.url).origin!==self.location.origin)return;
  event.respondWith(fetch(req).catch(()=>new Response('<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>레인보우캐슬</title><style>body{margin:0;padding:32px;font:16px system-ui;background:#f5f5f7;color:#222;display:grid;min-height:90vh;place-content:center;text-align:center}button{margin:12px;border:0;background:#222;color:white;border-radius:12px;padding:15px;font:inherit}</style><h1>인터넷 연결이 필요해요</h1><p>연결을 확인하고 다시 시도해 주세요.<br>상품 및 재고 정보는 연결 후 확인할 수 있어요.</p><button onclick="location.reload()">다시 열기</button></html>',{status:503,headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store'}})));
});
