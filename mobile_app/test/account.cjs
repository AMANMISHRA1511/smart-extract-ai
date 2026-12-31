const assert=require('node:assert/strict'),fs=require('fs'),vm=require('vm');
const source=fs.readFileSync('web/account.js','utf8');
const {generateKeyPairSync,sign}=require('node:crypto');
const {privateKey,publicKey}=generateKeyPairSync('rsa',{modulusLength:2048});
const jwk={...publicKey.export({format:'jwk'}),kid:'test',use:'sig'};
async function test(overrides={},configured=true){
 const google={remove(){}},output={},scripts=[];
 const root={querySelector:s=>s==='output'?output:google,remove(){}};
 let cfg;
 const context={crypto,TextEncoder,TextDecoder,atob,AbortSignal,
 document:{createElement:t=>t==='main'?root:{},body:{append:x=>scripts.push(x)}},
 smartRead:()=>'',smartSave:()=>true,google:{accounts:{id:{initialize:c=>cfg=c,renderButton(){}}}},
 fetch:async url=>{assert.equal(url,'https://www.googleapis.com/oauth2/v3/certs');return {ok:true,json:async()=>({keys:[jwk]})}}};
 context.window=context;
 await vm.runInNewContext(configured?source.replace("const clientId='';","const clientId='sample';"):source,context);
 if(!configured){assert.equal(scripts.length,1);return;}
 scripts[1].onload();
 const encode=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
 const body=encode({alg:'RS256',kid:'test'})+'.'+encode({sub:'123',email:'test@example.org',email_verified:true,iss:'https://accounts.google.com',aud:'sample',exp:Date.now()/1000+600,nonce:cfg.nonce,...overrides});
 await cfg.callback({credential:body+'.'+sign('sha256',Buffer.from(body),privateKey).toString('base64url')});
 assert.equal(context.accountPrefix,Object.keys(overrides).length?undefined:'account:google-123:');
}
(async()=>{await test({},false);await test();for(const v of [{aud:'other'},{email_verified:false},{exp:1},{iss:'other'},{nonce:'other'}])await test(v);console.log('7 Google sign-in scenarios passed');})();
