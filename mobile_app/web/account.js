// Set the public Google web client ID at deployment. Never use a service role key.
(()=>{
'use strict';
const clientId='';
function loadApp(userId,legacy=false){
 if(!userId)throw Error("Sign-in required");
 {
  const prefix=legacy?'':'account:'+userId+':';
  window.legacyWorkspace=legacy;
  const read=window.smartRead,save=window.smartSave;
  window.smartRead=k=>read(prefix+k);
  window.smartSave=(k,v)=>save(prefix+k,v);
  window.accountPrefix='account:'+userId+':';
 }
 const lock=document.createElement('script');
 lock.src='lock.js';
 lock.onload=()=>{
   const app=document.createElement('script');
   app.src='flutter_bootstrap.js';document.body.append(app);
 };
 document.body.append(lock);
}
async function accountLogin(){
 const root=document.createElement('main');
 root.innerHTML=`<style>
 body{margin:0;background:#faf7f3}
 main{box-sizing:border-box;font:16px system-ui;color:#26251f;margin:auto;max-width:430px;padding:12vh 24px 24px}
 main b,main output{color:#af3908}main h1{font-size:34px;margin:36px 0 6px}
 main p{color:#655f58;line-height:1.5}
 main button,main input{display:block;font:inherit;border:1px solid #d8cfc6;background:white;border-radius:14px;width:100%;padding:16px;margin:14px 0;box-sizing:border-box}
 main button{cursor:pointer;font-weight:600}
 main #google,main button[type=submit]{background:#b9400a;color:white}
 </style><b>◆ SmartExtract</b><h1>Sign in</h1><p>Verify your Google account to access your billing workspace.</p>
 <div id="google"></div>
 <p>Your bills stay in this browser.</p>
 <output role="alert"></output>`;
 document.body.append(root);
 const google=root.querySelector('#google'),message=root.querySelector('output');
 if(!clientId){
  google.disabled=true;
  message.textContent='Google sign-in is not configured. Contact the app owner.';
  return;
 }
 const nonce=crypto.randomUUID();
 async function start(jwt){
  const payload=await verify(jwt,nonce);
  const user={id:'google-'+payload.sub,email:payload.email};
  window.verifiedEmail=user.email;
  window.googleName=payload.name||'';
  const open=legacy=>{root.remove();loadApp(user.id,legacy);};
  const owner=window.smartRead('se_linked_account');
  if(owner)return open(owner===user.id);
  const prior=['se_records_v1','se_draft_v1','se_business_v1','se_lock_v1'].some(k=>window.smartRead(k));
  if(!prior||window.smartRead('account:'+user.id+':se_business_v1'))return open(false);
  google.remove();
  root.querySelector('h1').textContent='Existing workspace';
  root.querySelector('p').textContent='Use the existing bills on this browser with '+user.email+'? Your current app lock still applies. Nothing is uploaded.';
  const link=document.createElement('button'),fresh=document.createElement('button');
  link.textContent='Link existing workspace';fresh.textContent='Start a separate workspace';
  link.onclick=()=>{
   if(window.smartRead('se_linked_account'))return location.reload();
   window.linkAfterUnlock=()=>{
    const current=window.smartRead('se_linked_account');
    if((current&&current!==user.id)||!window.smartSave('se_linked_account',user.id))throw Error('Unable to link workspace');
   };
   open(true);
  };
  fresh.onclick=()=>open(false);
  root.append(link,fresh);
 }
 const sdk=document.createElement('script');
 sdk.src='https://accounts.google.com/gsi/client';
 sdk.onerror=()=>{message.textContent='Google sign-in could not load. Open this site in Chrome and check your connection.';};
 sdk.onload=()=>{
  const id=window.google.accounts.id;
  id.initialize({client_id:clientId,nonce,auto_select:false,callback:async response=>{
   message.textContent='Checking your Google account…';
   try{await start(response.credential);message.textContent='';}
   catch{message.textContent='Google verification failed. Reload in Chrome and try again.';}
  }});
  id.renderButton(google,{type:'standard',theme:'outline',size:'large',text:'continue_with',shape:'pill'});
 };
 document.body.append(sdk);
}
async function verify(jwt,nonce){
 const decode=v=>Uint8Array.from(atob(v.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
 const json=v=>JSON.parse(new TextDecoder().decode(decode(v)));
 const parts=jwt.split('.');
 if(parts.length!==3)throw Error();
 const [header,body,signature]=parts,h=json(header);
 if(h.alg!=='RS256'||!h.kid)throw Error();
 const r=await fetch('https://www.googleapis.com/oauth2/v3/certs',{signal:AbortSignal.timeout(12000)});
 if(!r.ok)throw Error();
 const jwk=(await r.json()).keys.find(k=>k.kid===h.kid&&k.kty==='RSA'&&k.use==='sig');
 if(!jwk)throw Error();
 const alg='RSASSA-PKCS1-v1_5';
 const key=await crypto.subtle.importKey('jwk',jwk,{name:alg,hash:'SHA-256'},false,['verify']);
 if(!await crypto.subtle.verify(alg,key,decode(signature),new TextEncoder().encode(header+'.'+body)))throw Error();
 const p=json(body);
 if(!['accounts.google.com','https://accounts.google.com'].includes(p.iss)||p.aud!==clientId||
    !Number.isFinite(p.exp)||p.exp<=Date.now()/1000||p.nonce!==nonce||
    !p.email||p.email_verified!==true||!p.sub)throw Error();
 return p;
}
return accountLogin();
})();
