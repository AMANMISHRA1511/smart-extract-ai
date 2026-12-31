// Set these two public values at deployment. Never use a service role key.
(()=>{
'use strict';
const authUrl='', publishableKey='';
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
 <button id="google">Continue with Google</button>
 <p>SmartExtract shares Google sign-in with ShudhStyle. Bills stay in this browser.</p>
 <output role="alert"></output>`;
 document.body.append(root);
 const google=root.querySelector('#google'),message=root.querySelector('output');
 if(!authUrl||!publishableKey){
  google.disabled=true;
  message.textContent='Google sign-in is not configured. Contact the app owner.';
  return;
 }
 const base=authUrl+'/auth/v1/',redirect=location.origin+'/';
 const b64=bytes=>btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
 async function post(path,data){
  const r=await fetch(base+path,{method:'POST',headers:{apikey:publishableKey,'Content-Type':'application/json'},body:JSON.stringify(data),signal:AbortSignal.timeout(20000)});
  if(!r.ok)throw Error();
  return r.json();
 }
 function start(session){
  const user=session.user;
  if(user?.app_metadata?.provider!=='google'||!session.access_token||!user?.id||!user.email_confirmed_at||!user.email||
     !user.identities?.some(i=>i.provider==='google'&&i.identity_data?.email_verified===true&&
       i.identity_data.email?.toLowerCase()===user.email.toLowerCase()))throw Error();
  window.verifiedEmail=user.email;
  window.googleName=user.user_metadata?.full_name||'';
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
 async function run(fn){
  message.textContent='Please wait…';
  google.disabled=true;
  try{await fn();message.textContent='';}
  catch{message.textContent='Could not complete sign-in. Try again with a verified Google account.';}
  finally{google.disabled=false;}
 }
 google.onclick=()=>run(async()=>{
  const verifier=b64(crypto.getRandomValues(new Uint8Array(48)));
  const challenge=b64(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(verifier)));
  sessionStorage.setItem('se_pkce',verifier);
  location.assign(base+'authorize?'+new URLSearchParams({provider:'google',redirect_to:redirect,code_challenge:challenge,code_challenge_method:'s256'}));
 });
 const auth_code=new URLSearchParams(location.search).get('code');
 if(location.hash.includes('error=')||new URLSearchParams(location.search).has('error')){history.replaceState(null,'',redirect);message.textContent='Google sign-in was cancelled or declined.';}
 if(auth_code){
  history.replaceState(null,'',redirect);
  const code_verifier=sessionStorage.getItem('se_pkce');sessionStorage.removeItem('se_pkce');
  if(!code_verifier)message.textContent='Sign in again in this same tab.';
  else await run(async()=>start(await post('token?grant_type=pkce',{auth_code,code_verifier})));
 }
}
return accountLogin();
})();
