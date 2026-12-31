const assert=require('node:assert/strict');
class Element{
 elements=[];append(x){this.elements.push(x)}
 replaceChildren(){this.elements=[]}
 querySelector(s){return this[s]??=new Element();}
 setAttribute(){}
 showModal(){this.open=true}
 close(){this.open=false}
}
const data=new Map(),listeners={};global.window=global;global.document={body:new Element(),createElement:()=>new Element(),addEventListener:(k,f)=>listeners[k]=f};
global.addEventListener=()=>{};global.setInterval=()=>{};
global.localStorage={getItem:k=>data.get(k)||null,setItem:(k,v)=>data.set(k,v),removeItem:k=>data.delete(k)};
require(process.cwd()+'/web/lock.js');
const box=document.body.elements[0], form=box.form,click=text=>form.elements.find(b=>b.textContent===text).onclick();
(async()=>{
form.elements[1].value='Example';form.elements[3].value='Shop';
form.elements[5].value='123';await click('Save profile');assert(!data.has('se_business_v1'));
form.elements[5].value='9876543210';await click('Save profile');
assert.equal(JSON.parse(data.get('se_business_v1')).phone,'+919876543210');
await click('Continue to dashboard');smartLockSettings();await click('Edit profile');
form.elements[5].value='+91 9988776655';await click('Save profile');
assert.equal(JSON.parse(data.get('se_business_v1')).phone,'+919988776655');
smartLockSettings();await click('Set up passcode');['Shop','123456','123456'].forEach((v,i)=>form.elements[i].value=v);
await click('Save & lock');assert(box.open);assert(!data.get('se_lock_v1').includes('123456'));
form.elements[0].value='000000';await click('Sign in');assert(box.open);
form.elements[0].value='123456';await click('Sign in');assert(!box.open);
smartLockSettings();await click('Lock now');assert(box.open);
form.elements[0].value='123456';await click('Sign in');assert(!box.open);
document.hidden=true;listeners.visibilitychange();assert(box.open);
console.log('Profile, wrong PIN, sign in, manual lock and background relock passed')
global.PublicKeyCredential=class{};
global.location={hostname:'example.org',origin:'https://example.org'};
const cryptoNode=require('node:crypto'), {privateKey,publicKey}=cryptoNode.generateKeyPairSync('ec',{namedCurve:'P-256'});
const rawId=Buffer.from('test-only');
let flags=5;
navigator.credentials={
 create:async()=>({rawId,response:{getPublicKey:()=>publicKey.export({type:'spki',format:'der'})}}),
 get:async({publicKey:p})=>{
 const digest=v=>cryptoNode.createHash('sha256').update(v).digest();
 const clientDataJSON=Buffer.from(JSON.stringify({origin:location.origin,type:'webauthn.get',challenge:Buffer.from(p.challenge).toString('base64url')}));
 const authenticatorData=Buffer.concat([digest(location.hostname),Buffer.from([flags,0,0,0,0])]);
 return {rawId,response:{clientDataJSON,authenticatorData,signature:cryptoNode.sign('sha256',Buffer.concat([authenticatorData,digest(clientDataJSON)]),privateKey)}};
 }};
form.elements[0].value='123456';await click('Sign in');
smartLockSettings();await click('Sign-in settings');form.elements[0].value='123456';await click('Continue');
await click('Enable fingerprint or device unlock');flags=1;await click('Fingerprint or device unlock');assert(box.open);
flags=5;await click('Fingerprint or device unlock');assert(!box.open);console.log('Simulated device authentication and verification flag tests passed');
})()
