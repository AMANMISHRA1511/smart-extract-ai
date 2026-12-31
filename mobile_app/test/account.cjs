const assert=require('node:assert/strict'),fs=require('fs'),vm=require('vm');
const code=fs.readFileSync('web/account.js','utf8').replace("authUrl='', publishableKey=''","authUrl='https://example.org', publishableKey='test'");
async function test(verified,provider,configured=true,legacy=false){
 const form={hidden:true},input={},google={remove(){}},output={},requests=[],storage={};
 if(legacy)storage.se_records_v1='old records';
 const options=[];
 const root={append:(...items)=>options.push(...items),querySelector:s=>({form,input,'#google':google,output})[s]||{},remove(){}};
 const email='test@example.org';
 const context={crypto,TextEncoder,URLSearchParams,btoa,AbortSignal,history:{replaceState(){}},
 document:{createElement:tag=>tag==='main'?root:{},body:{append(){}}},
 location:{hash:'',origin:'https://example.org',pathname:'/',search:'?code=abc'},
 sessionStorage:{getItem:()=> 'verifier',removeItem(){}},
 smartRead:k=>storage[k]||'',smartSave:(k,v)=>{storage[k]=v;return true;},
 fetch:async url=>{requests.push(url);return {ok:true,json:async()=>({access_token:'test',user:{id:'sample',app_metadata:{provider},email,email_confirmed_at:'today',identities:[{provider:'google',identity_data:{email,email_verified:verified}}]}})}}};
 context.window=context;
 await vm.runInNewContext(configured?code:fs.readFileSync('web/account.js','utf8'),context);
 assert.equal(context.loadApp,undefined);
 if(!configured){assert(google.disabled);assert(!context.accountPrefix);assert.equal(requests.length,0);return;}
 if(verified&&provider==='google'){
 assert.equal(context.verifiedEmail,email);
 if(legacy){
   assert(!context.accountPrefix);
   options[0].onclick();
   assert(!storage.se_linked_account);
   context.linkAfterUnlock();
   assert.equal(storage.se_linked_account,'sample');
   assert.equal(context.smartRead('se_records_v1'),'old records');
 }
 assert.equal(context.accountPrefix,'account:sample:');
 }else assert(!context.accountPrefix);
 assert.deepEqual(requests,['https://example.org/auth/v1/token?grant_type=pkce']);
}
(async()=>{
 await test(false,'google',false);
 await test(false,'google');
 await test(true,'email');
 await test(true,'google');
 await test(true,'google',true,true);
 console.log('Missing configuration, unverified email, wrong provider and valid Google tests passed');
})();
