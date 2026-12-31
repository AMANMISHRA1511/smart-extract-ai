const assert=require('node:assert/strict'),fs=require('fs'),vm=require('vm');
const code=fs.readFileSync('web/account.js','utf8').replace("authUrl='', publishableKey=''","authUrl='https://example.org', publishableKey='test'");
async function test(verified,number){
 const form={hidden:true},input={},google={remove(){}},output={},requests=[],storage={};
 const root={querySelector:s=>({form,input,'#google':google,output})[s]||{},remove(){}};
 const email='test@example.org';
 const context={crypto,TextEncoder,URLSearchParams,btoa,AbortSignal,history:{replaceState(){}},
 document:{createElement:()=>root,body:{append(){}}},
 location:{origin:'https://example.org',pathname:'/',search:'?code=abc'},
 sessionStorage:{getItem:()=> 'verifier',removeItem(){}},
 smartRead:k=>storage[k]||'',smartSave:(k,v)=>{storage[k]=v;return true;},
 fetch:async url=>{requests.push(url);return {ok:true,json:async()=>({access_token:'test',user:{id:'sample',email,email_confirmed_at:'today',identities:[{provider:'google',identity_data:{email,email_verified:verified}}]}})}}};
 context.window=context;
 await vm.runInNewContext(code,context);
 assert.equal(form.hidden,!verified);
 if(verified){
 input.value=number;form.onsubmit({preventDefault(){}});
 assert.equal(context.smartRead('contact_phone'),number);
 assert.equal(context.accountPrefix,'account:sample:');
 }else assert(!context.accountPrefix);
 assert.deepEqual(requests,['https://example.org/auth/v1/token?grant_type=pkce']);
}
(async()=>{await test(false,'');await test(true,'');await test(true,'+919000000000');console.log('Google verification and optional phone passed');})();
