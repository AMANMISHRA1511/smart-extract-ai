// Set these two public values at deployment. Never use a service role key.
const authUrl='', publishableKey='';
function loadApp(userId){
 if(userId){
  const prefix='account:'+userId+':';
  const read=window.smartRead,save=window.smartSave;
  window.smartRead=k=>read(prefix+k);
  window.smartSave=(k,v)=>save(prefix+k,v);
  window.accountPrefix=prefix;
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
 main button[type=submit]{background:#b9400a;color:white}
 </style><b>◆ SmartExtract</b><h1>Sign in</h1><p>Access your billing workspace on this device.</p>
 <button id="google">Continue with Google</button>
 <form hidden><label>Mobile number (optional)<input type="tel" autocomplete="tel" placeholder="+91" maxlength="24"></label>
 <p>For contact only. Saved in this browser. No SMS will be sent.</p>
 <button type="submit">Continue</button></form>
 <output role="alert"></output>`;
 document.body.append(root);
 const google=root.querySelector('#google'),message=root.querySelector('output');
 const base=authUrl+'/auth/v1/',redirect=location.origin+location.pathname;
 const b64=bytes=>btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
 async function post(path,data){
  const r=await fetch(base+path,{method:'POST',headers:{apikey:publishableKey,'Content-Type':'application/json'},body:JSON.stringify(data),signal:AbortSignal.timeout(20000)});
  if(!r.ok)throw Error();
  return r.json();
 }
 function start(session){
  const user=session.user;
  if(!session.access_token||!user?.id||!user.email_confirmed_at||!user.email||
     !user.identities?.some(i=>i.provider==='google'&&i.identity_data?.email_verified===true&&
       i.identity_data.email?.toLowerCase()===user.email.toLowerCase()))throw Error();
  const key='account:'+user.id+':contact_phone';
  const form=root.querySelector('form'),phone=root.querySelector('input');
  phone.value=window.smartRead(key);
  google.remove();
  root.querySelector('h1').textContent='Email verified';
  root.querySelector('p').textContent=user.email;
  form.hidden=false;
  form.onsubmit=e=>{
   e.preventDefault();
   const number=phone.value.replace(/[ ()-]/g,'');
   if(number&&!/^\+?\d{7,15}$/.test(number)){
    message.textContent='Enter 7–15 digits or leave the field blank.';return;
   }
   if(!window.smartSave(key,number)){message.textContent='Storage unavailable. Check your browser settings.';return;}
   root.remove();loadApp(user.id);
  };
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
 if(auth_code){
  history.replaceState(null,'',redirect);
  const code_verifier=sessionStorage.getItem('se_pkce');sessionStorage.removeItem('se_pkce');
  if(code_verifier)await run(async()=>start(await post('token?grant_type=pkce',{auth_code,code_verifier})));
 }
}
if(!authUrl&&!publishableKey)loadApp();
else if(authUrl&&publishableKey)accountLogin();
else document.body.textContent='Incomplete sign-in configuration.';
