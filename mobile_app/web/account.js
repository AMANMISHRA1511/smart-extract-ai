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
 <button id="google">Continue with Google</button><p>Or use your mobile number</p>
 <form><label>Mobile number including country code<input type="tel" autocomplete="tel" value="+91" required></label>
 <section hidden><label>SMS verification code<input inputmode="numeric" autocomplete="one-time-code"></label></section>
 <button type="submit">Send code</button></form><button hidden id="reset">Change number or resend</button>
 <output role="alert"></output>`;
 document.body.append(root);
 const [phone,otp]=root.querySelectorAll('input'),[google,submit,reset]=root.querySelectorAll('button');
 const message=root.querySelector('output'),section=root.querySelector('section');
 const base=authUrl+'/auth/v1/',redirect=location.origin+location.pathname;
 const b64=bytes=>btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
 async function post(path,data){
  const r=await fetch(base+path,{method:'POST',headers:{apikey:publishableKey,'Content-Type':'application/json'},body:JSON.stringify(data),signal:AbortSignal.timeout(20000)});
  if(!r.ok)throw Error();
  return r.json();
 }
 function start(session){
  if(!session.access_token||!session.user?.id)throw Error();
  root.remove();loadApp(session.user.id);
 }
 async function run(fn){
  message.textContent='Please wait…';
  google.disabled=submit.disabled=reset.disabled=true;
  try{await fn();message.textContent='';}
  catch{message.textContent='Could not complete sign-in. Check the number or code, or try Google again.';}
  finally{google.disabled=submit.disabled=reset.disabled=false;}
 }
 google.onclick=()=>run(async()=>{
  const verifier=b64(crypto.getRandomValues(new Uint8Array(48)));
  const challenge=b64(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(verifier)));
  sessionStorage.setItem('se_pkce',verifier);
  location.assign(base+'authorize?'+new URLSearchParams({provider:'google',redirect_to:redirect,code_challenge:challenge,code_challenge_method:'s256'}));
 });
 reset.onclick=()=>{phone.readOnly=false;otp.value='';section.hidden=reset.hidden=true;submit.textContent='Send code';};
 root.querySelector('form').onsubmit=e=>{
  e.preventDefault();
  const number=phone.value.replace(/[ ()-]/g,'');
  if(!/^\+[1-9]\d{7,14}$/.test(number)){message.textContent='Include the country code, for example +91.';return;}
  run(async()=>{
   if(section.hidden){
    phone.readOnly=true;
    try{await post('otp',{phone:number,channel:'sms',create_user:true});}catch(e){phone.readOnly=false;throw e;}
    section.hidden=reset.hidden=false;submit.textContent='Verify & sign in';otp.focus();
   }else start(await post('verify',{type:'sms',phone:number,token:otp.value.trim()}));
  });
 };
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
