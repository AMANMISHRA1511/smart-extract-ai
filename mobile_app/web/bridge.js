window.smartRead = key => localStorage.getItem(key) || '';
window.smartSave = (key,value) => { try {localStorage.setItem(key,value);return true;}catch(e){return false;} };
window.smartPick = () => new Promise((resolve) => {
 const input=document.createElement('input');input.type='file';input.accept='image/*';input.style.display='none';
 input.onchange=()=>{const file=input.files[0];if(!file){resolve('');input.remove();return;}if(file.size>12000000){resolve(JSON.stringify({error:'Maximum image size is 12 MB.'}));input.remove();return;} const reader=new FileReader();reader.onload=()=>{resolve(JSON.stringify({name:file.name,image:reader.result}));input.remove();};reader.onerror=()=>{resolve('');input.remove();};reader.readAsDataURL(file);};
 input.oncancel=()=>{resolve('');input.remove();};document.body.append(input);input.click();
});
let current, progress='', idle, cached, language;
window.smartProgress=()=>progress;
function release(){ clearTimeout(idle); if(cached)cached.terminate();cached=null; }
window.smartCancel=()=>{if(current){current.abort();current=null;}release();progress='';};
// Use a second rendering only if the normal table lost price decimals.
// Never infer a price from the balance left on the invoice.
function verifyPrices(table, alternate=''){
 const lines=table.split('\n');
 const money=/^\s*(?:grand\s+)?total\s*:?\s*[$₹€£]?([\d,]+(?:\.\d{1,2})?)\s*$/im.exec(table);
 if(!money)return table;
 const total=money[1].replaceAll(',','');
 const targets=new Set([Math.round(Number(total)*100)]);
 if(!total.includes('.')){targets.add(Number(total)*10);targets.add(Number(total));}
 const parse=text=>text.split('\n').map((line,i)=>{
   const m=/^(.+?\s)(\d+)\s+([$₹£€])(\d+(?:\.\d{1,2})?)\s+(\S+)\s*$/.exec(line);
   return m&&{i,name:m[1].trim().toLowerCase(),qty:m[2],symbol:m[3],price:m[4]};
 }).filter(Boolean);
 const rows=parse(table);
 if(rows.length<2||rows.length>30||!rows.some(r=>/^\d{4,}$/.test(r.price)))return table;
 const alt=parse(alternate);
 const choices=rows.map((r,i)=>{
   const options=[r.price];
   const a=alt[i];
   if(alt.length===rows.length&&a.name===r.name&&a.qty===r.qty&&a.symbol===r.symbol&&a.price.includes('.'))options.push(a.price);
   return [...new Set(options.map(v=>/^\d{4,}$/.test(v)?Number(v):Math.round(Number(v)*100)))];
 });
 if(choices.filter(c=>c.length>1).length>8)return table;
 const matches=[];
 function visit(prices,sum){
   const i=prices.length;
   if(i===rows.length){if(targets.has(sum))matches.push(prices);return;}
   for(const p of choices[i])visit([...prices,p],sum+p*Number(rows[i].qty));
 }
 visit([],0);
 if(matches.length!==1)return alternate?table:null;
 rows.forEach((r,i)=>{
   if(matches[0][i]!==choices[i][0]){
     lines[r.i]=lines[r.i].replace(r.symbol+r.price,()=>r.symbol+(matches[0][i]/100).toFixed(2));
   }
 });
 return lines.join('\n');
}

window.smartOcr=async function(data,lang,preferred){
 if(current)window.smartCancel();
 const controller=new AbortController();current=controller;
 const signal=controller.signal;
 const stopped=new Promise((_,reject)=>signal.addEventListener('abort',()=>reject(new Error('Stopped'))));
 let first='',partial,deadline;
 const job=async()=>{
  progress='Preparing image…';
  const image=new Image();image.src=data;await image.decode();signal.throwIfAborted();
  clearTimeout(idle);
  if(language!==lang)release();
  if(!cached){
   progress='Loading text recognition…';
   const worker=await Tesseract.createWorker(lang.split('+'),1,{
    workerPath:new URL('ocr/worker.min.js',document.baseURI).href,
    corePath:new URL('ocr/core/tesseract-core-lstm.wasm.js',document.baseURI).href,
    langPath:new URL('ocr/lang',document.baseURI).href,
    logger:m=>{if(current&&m.status==='recognizing text')progress=(first?'Reading table':'Reading page')+' · '+Math.round(m.progress*100)+'%';}
   });
   if(signal.aborted){worker.terminate();signal.throwIfAborted();}
   cached=worker;language=lang;
   await cached.setParameters({tessedit_pageseg_mode:'6',preserve_interword_spaces:'0'});
  }
  const read=async(lo,hi,width,filter=true)=>{
   signal.throwIfAborted();
   const canvas=document.createElement('canvas');
   const h=Math.floor(image.height*hi)-Math.floor(image.height*lo);
   const scale=Math.min(3,width/image.width,Math.sqrt(4200000/(image.width*h)));
   canvas.width=Math.max(1,Math.round(image.width*scale));canvas.height=Math.max(1,Math.round(h*scale));
   const ctx=canvas.getContext('2d');ctx.imageSmoothingQuality='high';if(filter)ctx.filter='grayscale(1) contrast(115%)';
   ctx.drawImage(image,0,Math.floor(image.height*lo),image.width,h,0,0,canvas.width,canvas.height);
   const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/png'));
   canvas.width=canvas.height=1;signal.throwIfAborted();
   const r=await cached.recognize(blob);signal.throwIfAborted();
   return r.data.text.trim();
  };
  first=await read(0,1,1650);
  const result=(text,variant)=>JSON.stringify({text,variant,quality:'normal'});
  const rows=first.split('\n').filter(l=>/\s\d+\s+[$₹€£]?\d+\.\d{2}\s+[$₹€£]?\d+\.\d{1,2}$/.test(l));
  if((!rows.length||!/^\s*(grand )?total\s*[:$₹€£0-9]/im.test(first)||rows.length<3)){
   partial=result(first,'original');
   progress='Checking invoice table…';
   const band=await read(.18,.60,2700);
   if(/(?:descri?ption|item|product|particulars).*?(?:qty|quantity|unit price|rate|price|amount|total)|\d+\s+[$₹€£]\d|(?:tax|total)\s*[$₹€£]/i.test(band)){
    const header=/^(?:descri?ption|item|product|particulars).*?(?:qty|quantity|unit price|rate|price|amount|total)/im;
    let extra=header.test(band)?band.slice(band.search(header)):'Description Qty Unit Price Total\n'+band;
    if(verifyPrices(extra)===null){
     const compose=t=>first.split(header)[0]+'\n'+t+'\n'+first.split(/^(?:payment terms|notes|address)\b/im).slice(1).join('\n');
     partial=result(compose(extra),'original+table');
     progress='Verifying unit prices…';
     extra=verifyPrices(extra,await read(.18,.60,2450,false))||extra;
    }
    if(!rows.length||extra.split('\n').filter(l=>/\s\d+\s+[$₹€£]?\d/.test(l)).length>=rows.length)
     return result(first.split(header)[0]+'\n'+extra+'\n'+first.split(/^(?:payment terms|notes|address)\b/im).slice(1).join('\n'),'original+table');
   }
  }
  return result(first,'original');
 };
 try{
  return await Promise.race([job(),stopped,new Promise((resolve,reject)=>{deadline=setTimeout(()=>{if(partial)resolve(partial);else reject(new Error('Timeout'));controller.abort();release();},35000);})]);
 }catch(e){if(current===controller)release();if(partial&&!signal.aborted)return partial;throw e;}
 finally{clearTimeout(deadline);if(current===controller){current=null;progress='';idle=setTimeout(release,90000);}}
};
window.smartTranslate=async function(text,lang){
 if(lang==='en')return text;
 if(!('Translator' in window))throw new Error('This browser does not provide on-device translation.');
 const status=await Translator.availability({sourceLanguage:lang,targetLanguage:'en'});
 if(status==='unavailable')throw new Error('Translation language unavailable.');
 const model=await Translator.create({sourceLanguage:lang,targetLanguage:'en'});
 try{return await model.translate(text);}finally{model.destroy();}
};
window.smartDownload=(data,name,type)=>{
 const blob=new Blob([data],{type});const a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download=name;document.body.append(a);a.click();setTimeout(()=>{URL.revokeObjectURL(a.href);a.remove();},1000);
};
window.smartPdf=(raw,name)=>{
 const fields=JSON.parse(raw);const escape=s=>String(s).normalize('NFKD').replace(/[^\x20-\x7E]/g,'?').replace(/([\\()])/g,'\\$1');
 const lines=['SmartExtract AI - Verified document',''];
 for(const [k,v] of Object.entries(fields)){if(k.startsWith('_')||k==='raw_text')continue;if(k==='items'&&Array.isArray(v)){lines.push('INVOICE ITEMS');v.forEach((row,i)=>{lines.push((i+1)+'. '+(row.description||'Unspecified item'));lines.push('   '+row.quantity+' x '+row.unit_price+' = '+(row.calculated_amount||'review')+'; printed: '+(row.amount??'missing'));});lines.push('');continue;}const text=k.replaceAll('_',' ')+': '+(typeof v==='object'?JSON.stringify(v):v);lines.push(...(text.match(/.{1,85}/g)||['']));}
 const pages=[];for(let i=0;i<lines.length;i+=44)pages.push(lines.slice(i,i+44));
 const objects=['<< /Type /Catalog /Pages 2 0 R >>','<< /Type /Pages /Kids ['+pages.map((_,i)=>(4+i*2)+' 0 R').join(' ')+'] /Count '+pages.length+' >>','<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'];
 pages.forEach((page,i)=>{const content='BT /F1 13 Tf 48 790 Td 17 TL '+page.map((x,j)=>(j?'T* ':'')+'('+escape(x)+') Tj').join('\n')+' ET';objects.push('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents '+(5+i*2)+' 0 R >>');objects.push('<< /Length '+content.length+' >>\nstream\n'+content+'\nendstream');});
 let pdf='%PDF-1.4\n', offsets=[0];objects.forEach((x,i)=>{offsets.push(pdf.length);pdf+=(i+1)+' 0 obj\n'+x+'\nendobj\n';});const start=pdf.length;pdf+='xref\n0 '+offsets.length+'\n0000000000 65535 f \n'+offsets.slice(1).map(x=>String(x).padStart(10,'0')+' 00000 n \n').join('')+'trailer\n<< /Size '+offsets.length+' /Root 1 0 R >>\nstartxref\n'+start+'\n%%EOF';
 smartDownload(pdf,name,'application/pdf');
};
