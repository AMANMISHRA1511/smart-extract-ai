(()=>{
'use strict';
const key=(window.legacyWorkspace?'':window.accountPrefix||'')+'se_lock_v1',enc=new TextEncoder(),random=n=>crypto.getRandomValues(new Uint8Array(n));
const encode=b=>btoa(String.fromCharCode(...new Uint8Array(b))).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
const decode=s=>Uint8Array.from(atob(s.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
async function hash(pin,salt){
 const material=await crypto.subtle.importKey('raw',enc.encode(pin),'PBKDF2',false,['deriveBits']);
 return encode(await crypto.subtle.deriveBits({name:'PBKDF2',hash:'SHA-256',salt:decode(salt),iterations:600000},material,256));
}
function signature(bytes){
 const a=new Uint8Array(bytes),out=new Uint8Array(64);
 let pos=2;
 for(const offset of [0,32]){
  if(a[pos++]!==2)throw Error();
  const size=a[pos++];
  if(size<1||size>33)throw Error();
  const n=Math.min(32,size);
  out.set(a.slice(pos+size-n,pos+size),offset+32-n);pos+=size;
 }
 return out;
}
async function verify(pass){
 const challenge=random(32);
 const cred=await navigator.credentials.get({publicKey:{challenge,timeout:60000,userVerification:'required',allowCredentials:[{id:decode(pass.id),type:'public-key'}]}});
 const r=cred.response,c=JSON.parse(new TextDecoder().decode(r.clientDataJSON)),a=new Uint8Array(r.authenticatorData);
 if(encode(cred.rawId)!==pass.id||c.type!=='webauthn.get'||c.challenge!==encode(challenge)||c.origin!==location.origin||c.crossOrigin||(a[32]&5)!==5)return false;
 const digest=data=>crypto.subtle.digest('SHA-256',data);
 if(encode(a.slice(0,32))!==encode(await digest(enc.encode(location.hostname))))return false;
 const pub=await crypto.subtle.importKey('spki',decode(pass.pub),{name:'ECDSA',namedCurve:'P-256'},false,['verify']);
 return crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},pub,signature(r.signature),new Uint8Array([...a,...new Uint8Array(await digest(r.clientDataJSON))]));
}
const dialog=document.createElement('dialog');
dialog.id='seLogin';
dialog.innerHTML=`<style>
#seLogin{border:none;border-radius:26px;width:min(340px,82vw);padding:24px;box-sizing:border-box;font:15px/1.45 system-ui;color:#242520;background:white;box-shadow:0 18px 70px #0002}
#seLogin::backdrop{background:linear-gradient(155deg,#fff0e3,#f8f6f1 54%,#eadcd1)}
#seLogin h2{margin:18px 0 4px;font-size:26px;line-height:1.14;overflow-wrap:anywhere}
#seLogin p{margin:8px 0 16px;color:#68645f;font-size:14px}
#seLogin button,#seLogin input{box-sizing:border-box;font:inherit;border-radius:13px;width:100%;padding:13px;margin:5px 0;border:1px solid #ddd3cb;background:white;color:#913800}
#seLogin button{cursor:pointer;font-weight:600}
#seLogin button:first-of-type{background:#b7410e;color:white;border-color:#b7410e}
#seLogin input{font-size:16px;color:#242520}
#seLogin input[type=password]{letter-spacing:4px}
#seLogin input::placeholder{letter-spacing:normal}
#seLogin label{display:block;font-weight:600;font-size:13px;margin-top:9px}#seLogin p{overflow-wrap:anywhere}#seLogin b,#seLogin output{color:#af3d09}
</style><b>◆ &nbsp; SmartExtract</b><h2></h2><p></p><form></form><output role="alert"></output>`;
document.body.append(dialog);
dialog.oncancel=e=>e.preventDefault();
const form=dialog.querySelector('form'),error=dialog.querySelector('output');
const read=()=>JSON.parse(localStorage.getItem(key)||'null');
let generation=0,locked=false,last=Date.now();
function screen(title,info){
 generation++;form.replaceChildren();error.textContent='';
 dialog.querySelector('h2').textContent=title;dialog.querySelector('p').textContent=info;
 if(!dialog.open)dialog.showModal();
}
function linkWorkspace(){
 if(!window.linkAfterUnlock)return true;
 try{window.linkAfterUnlock();delete window.linkAfterUnlock;return true;}
 catch{screen('Unable to link','Check available browser storage, then sign in again.');button('Sign out',()=>location.reload());return false;}
}
function close(){if(!linkWorkspace())return;if(window.accountPrefix&&!profile().phone){locked=false;return registration();}generation++;locked=false;last=Date.now();form.replaceChildren();dialog.close();}
function field(label,pin=true){
 const i=document.createElement('input');i.placeholder=label;i.setAttribute('aria-label',label);i.autocomplete='off';
 i.maxLength=pin?6:40;if(pin){i.type='password';i.inputMode='numeric';}
 form.append(i);return i;
}
function button(label,fn){
 const b=document.createElement('button');b.type='button';b.textContent=label;
 b.onclick=async()=>{
  const token=generation;
  for(const el of form.elements)el.disabled=true;
  try{await fn(token);}catch{if(token===generation)error.textContent='Action unavailable or cancelled. Try your passcode or check browser settings.';}
  finally{if(token===generation)for(const el of form.elements)el.disabled=false;}
 };form.append(b);
}
form.onsubmit=e=>{e.preventDefault();form.querySelector('button')?.click();};
const profileKey=(window.legacyWorkspace?'':window.accountPrefix||'')+'se_business_v1';
function profile(){
 try{return JSON.parse(localStorage.getItem(profileKey))||{};}catch{return {};}
}
function registration(edit=false){
 const old=profile();
 screen(edit?'Edit profile':'Your business',window.verifiedEmail?'Verified email · '+window.verifiedEmail:'Local profile · Saved in this browser');
 const add=(title,value,auto)=>{
  const label=document.createElement('label');label.textContent=title;form.append(label);
  const input=field(title,false);input.value=value||'';input.autocomplete=auto;
  input.id='se-'+auto;label.htmlFor=input.id;input.maxLength=80;
  return input;
 };
 const name=add('Full name',old.name||window.googleName,'name');
 const shop=add('Shop or business name',old.shop,'organization');
 const phone=add('Mobile number (+91)',old.phone||localStorage.getItem((window.legacyWorkspace?'':window.accountPrefix||'')+'contact_phone'),'tel');
 phone.type='tel';phone.placeholder='10-digit mobile number';phone.maxLength=20;
 const hint=document.createElement('p');hint.textContent='Contact only. No OTP will be sent.';form.append(hint);
 button('Save profile',()=>{
  const number=phone.value.replace(/[ ()-]/g,'').replace(/^(?:\+91|91)(?=\d{10}$)/,'');
  if(!name.value.trim()||!shop.value.trim()){error.textContent='Enter your full name and business name.';return;}
  if(!/^[6-9]\d{9}$/.test(number)){error.textContent='Enter a valid 10-digit Indian mobile number.';return;}
  localStorage.setItem(profileKey,JSON.stringify({name:name.value.trim(),shop:shop.value.trim(),phone:'+91'+number}));
  if(edit||read())return close();
  screen('Profile saved','Protect your bills with a passcode. You can enable fingerprint or device unlock after setting your code.');
  button('Set up passcode',()=>setup(null));
  button('Continue to dashboard',close);
 });
 if(edit)button('Cancel',close);
 else if(window.accountPrefix)button('Sign out',()=>location.reload());
}

function setup(previous){
 screen(previous?'Change passcode':'Set up sign-in','One local profile for this browser. Keep a private backup. The screen lock does not encrypt records. Forgotten codes cannot be recovered.');
 const name=field('Your name or shop',false),pin=field('6-digit passcode'),again=field('Confirm passcode');
 name.value=previous?.name||profile().name||'';
 button('Save & lock',async token=>{
  if(!name.value.trim()||!/^\d{6}$/.test(pin.value)||pin.value!==again.value){error.textContent='Enter a name and matching six-digit codes.';return;}
  const salt=encode(random(16)),check=await hash(pin.value,salt);
  if(token!==generation)return;
  localStorage.setItem(key,JSON.stringify({name:name.value.trim(),salt,check}));
  login();
 });
 button('Cancel',close);
}
function login(manage=false){
 const p=read();if(!p)return welcome();
 locked=true;
 screen(manage?'Confirm passcode':'Welcome, '+p.name,manage?'Verify to change sign-in settings.':'Sign in to your local workspace.');
 const pin=field('6-digit passcode');
 button(manage?'Continue':'Sign in',async token=>{
  if(Date.now()>=(p.retry||0)){
   const ok=await hash(pin.value,p.salt)===p.check;
   if(token!==generation)return;
   pin.value='';
   if(ok){p.failed=p.retry=0;localStorage.setItem(key,JSON.stringify(p));locked=false;last=Date.now();return manage?settings(p):close();}
   p.failed=(p.failed||0)+1;
   if(p.failed>=5)p.retry=Date.now()+30000;
   localStorage.setItem(key,JSON.stringify(p));
  }
  error.textContent=p.retry>Date.now()?'Wait 30 seconds before trying again.':'Incorrect passcode.';
 });
 if(window.accountPrefix)button('Sign out',()=>location.reload());
 if(manage)button('Cancel',close);
 else if(p.pass)button('Fingerprint or device unlock',async token=>{
  if(await verify(p.pass)&&token===generation)close();else throw Error();
 });
}
function settings(p){
 screen('Sign-in settings','Locks when hidden or after five minutes of inactivity. Changing the passcode removes device unlock from this profile.');
 button('Change passcode',()=>setup(p));
 if(p.pass)button('Remove device unlock',()=>{delete p.pass;localStorage.setItem(key,JSON.stringify(p));settings(p);});
 else if(window.PublicKeyCredential)button('Enable fingerprint or device unlock',async token=>{
  const cred=await navigator.credentials.create({publicKey:{challenge:random(32),rp:{name:'SmartExtract'},user:{id:random(32),name:p.name,displayName:p.name},pubKeyCredParams:[{type:'public-key',alg:-7}],authenticatorSelection:{authenticatorAttachment:'platform',userVerification:'required'},timeout:60000}});
  const pub=cred.response.getPublicKey();if(!pub||token!==generation)throw Error();
  p.pass={id:encode(cred.rawId),pub:encode(pub)};
  localStorage.setItem(key,JSON.stringify(p));login();
 });
 button('Turn off app lock',()=>{localStorage.removeItem(key);localStorage.setItem('se_guest','1');close();});
 button('Done',close);
}
function welcome(){registration();}
window.smartLockSettings=()=>{
 if(locked)return;
 const saved=profile();
 screen('My profile',saved.shop?[saved.shop,saved.name,saved.phone].join(' · '):'Manage your business details and security.');
 button('Edit profile',()=>registration(true));
 if(read()){
  button('Lock now',()=>login());
  button('Sign-in settings',()=>login(true));
 }else button('Set up passcode',()=>setup(null));
 if(window.accountPrefix)button('Sign out',()=>location.reload());
 button('Cancel',close);
};
function autoLock(){if(read()&&(!locked||dialog.querySelector('h2').textContent==='Confirm passcode'))login();}
document.addEventListener('visibilitychange',()=>{if(document.hidden)autoLock();});
window.addEventListener('pagehide',autoLock);
window.addEventListener('storage',e=>{if(e.key===key&&read())login();});
for(const event of ['pointerdown','keydown','wheel','touchstart'])window.addEventListener(event,()=>{if(!locked)last=Date.now();},{capture:true,passive:true});
setInterval(()=>{if(Date.now()-last>=300000)autoLock();},5000);
if(read())login();else if(linkWorkspace()&&!profile().phone&&(window.accountPrefix||!localStorage.getItem('se_guest')))welcome();
})();
