'use strict';
/* Installation only. No product, auth or API response is cached by the service worker. */
(function(){
 const mode=window.matchMedia('(display-mode: standalone)');
 let pending=null,installed=false;
 const standalone=()=>mode.matches||navigator.standalone===true||installed;
 const ios=()=>/iPad|iPhone|iPod/.test(navigator.userAgent)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
 const android=()=>/Android/i.test(navigator.userAgent);
 function update(){
   let target=document.querySelector('.v5-auth'), settings=document.querySelector('#app > section');
   if(!target&&typeof signedIn==='function'&&signedIn()&&typeof view!=='undefined'&&view==='settings')target=settings;
   document.querySelectorAll('.rc-install').forEach(n=>{if(n.parentElement!==target||standalone())n.remove()});
   if(!target||standalone())return;
   if(target.classList.contains('v5-auth')&&typeof authPage!=='undefined'&&authPage!=='landing')return;
   if(target.querySelector('.rc-install'))return;
   const btn=document.createElement('button');btn.type='button';btn.className='rc-install';btn.textContent='휴대폰에 앱 설치';btn.addEventListener('click',install);target.append(btn);
 }
 function showGuide(){
   let dialog=document.getElementById('rc-install-guide');
   if(!dialog){
     dialog=document.createElement('dialog');dialog.id='rc-install-guide';dialog.className='rc-install-dialog';dialog.setAttribute('aria-labelledby','rc-install-title');
     dialog.innerHTML='<div class="rc-install-head"><img src="icon-192.png" width="54" height="54" alt=""><div><h2 id="rc-install-title">레인보우캐슬 설치</h2><p>홈 화면에서 바로 이용하세요.</p></div></div><div id="rc-install-steps"></div><button type="button" class="rc-install-close">확인</button>';
     dialog.querySelector('button').addEventListener('click',()=>dialog.close());document.body.append(dialog);
   }
   const lines=ios()?['Safari에서 이 사이트를 열어 주세요.','공유 버튼을 누르고 홈 화면에 추가를 선택하세요.','웹 앱으로 열기를 켠 뒤 추가를 누르세요.']:android()?['Chrome에서 열어 주세요.','오른쪽 위 메뉴(⋮)를 누르세요.','앱 설치 또는 홈 화면에 추가를 선택하세요.']:['Chrome 또는 Edge의 주소 표시줄에 있는 설치 아이콘을 찾으세요.','설치 아이콘이 없으면 브라우저 메뉴에서 앱 설치 또는 바로가기 만들기를 선택하세요.'];
   const steps=document.getElementById('rc-install-steps');steps.replaceChildren();const ol=document.createElement('ol');lines.forEach(line=>{const li=document.createElement('li');li.textContent=line;ol.append(li)});steps.append(ol);
   if(!dialog.open){if(typeof dialog.showModal==='function')dialog.showModal();else dialog.setAttribute('open','')}
 }
 async function install(){if(standalone())return;if(pending){const event=pending;pending=null;try{await event.prompt();const result=await event.userChoice;if(result.outcome==='accepted'){installed=true;update()}else showGuide()}catch(_){showGuide()}}else showGuide()}
 window.addEventListener('beforeinstallprompt',e=>{e.preventDefault();pending=e;update()});
 window.addEventListener('appinstalled',()=>{pending=null;installed=true;update()});
 mode.addEventListener?.('change',update);
 const prevLogin=loginScreen; loginScreen=function(){const r=prevLogin.apply(this,arguments);update();return r};
 const prevRender=render; render=function(){const r=prevRender.apply(this,arguments);update();return r};
 update();
 if('serviceWorker' in navigator&&window.isSecureContext){navigator.serviceWorker.register('./sw.js',{scope:'./'}).catch(e=>console.warn('앱 설치 지원 초기화 실패',e.message))}
})();
