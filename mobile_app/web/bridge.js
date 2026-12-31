window.smartRead = key => localStorage.getItem(key) || '';
window.smartSave = (key,value) => { try {localStorage.setItem(key,value);return true;}catch(e){return false;} };
window.smartPick = () => new Promise((resolve) => {
 const input=document.createElement('input');input.type='file';input.accept='image/*';input.style.display='none';
 input.onchange=()=>{const file=input.files[0];if(!file){resolve('');input.remove();return;}if(file.size>12000000){resolve(JSON.stringify({error:'Maximum image size is 12 MB.'}));input.remove();return;} const reader=new FileReader();reader.onload=()=>{resolve(JSON.stringify({name:file.name,image:reader.result}));input.remove();};reader.onerror=()=>{resolve('');input.remove();};reader.readAsDataURL(file);};
 input.oncancel=()=>{resolve('');input.remove();};document.body.append(input);input.click();
});
window.smartOcr=async function(data,lang,preferred) {
 const image=new Image();image.src=data;await image.decode();
 const scale=Math.min(2.2,2800/Math.max(image.width,image.height),Math.max(1,1250/Math.min(image.width,image.height)));
 const cv=document.createElement('canvas');cv.width=Math.max(1,Math.round(image.width*scale));cv.height=Math.max(1,Math.round(image.height*scale));
 const ctx=cv.getContext('2d',{willReadFrequently:true});ctx.drawImage(image,0,0,cv.width,cv.height);
 const original=cv.toDataURL('image/png');const frame=ctx.getImageData(0,0,cv.width,cv.height), p=frame.data;const n=p.length/4;
 const gray=new Uint8ClampedArray(n);let sum=0,ss=0,min=255,max=0;
 for(let i=0;i<n;i++){const v=.299*p[i*4]+.587*p[i*4+1]+.114*p[i*4+2];gray[i]=v;sum+=v;ss+=v*v;min=Math.min(min,v);max=Math.max(max,v);}
 let edges=0,edgeN=0;const w=cv.width;
 for(let i=w+1;i<n-w-1;i+=4){edges+=Math.abs(gray[i]*4-gray[i-1]-gray[i+1]-gray[i-w]-gray[i+w]);edgeN++;}
 const quality=Math.sqrt(Math.max(0,ss/n-(sum/n)**2))<25?'low_contrast':edges/Math.max(1,edgeN)<5?'blurred':'normal';
 for(let i=0;i<n;i++){let val=gray[i];if(i>w&&i<n-w-1)val=gray[i]*1.75-.1875*(gray[i-1]+gray[i+1]+gray[i-w]+gray[i+w]);val=Math.max(0,Math.min(255,(val-min)*255/Math.max(20,max-min)));p[i*4]=p[i*4+1]=p[i*4+2]=val;}
 ctx.putImageData(frame,0,0);const enhanced=cv.toDataURL('image/png');
 const worker=await Tesseract.createWorker(lang.split('+'),1,{workerPath:new URL('ocr/worker.min.js',document.baseURI).href,corePath:new URL('ocr/core/tesseract-core-lstm.wasm.js',document.baseURI).href,langPath:new URL('ocr/lang',document.baseURI).href,cacheMethod:'none'});
 try{
  await worker.setParameters({tessedit_pageseg_mode:'6'});
  let variants=[['original',original],['enhanced',enhanced]];if(preferred==='enhanced')variants.reverse();
  let best={text:'',confidence:-1,variant:'original',quality,rank:-1};
  for(const [variant,url] of variants){const r=await worker.recognize(url);const rank=r.data.confidence+Math.min(12,r.data.text.trim().length/30);if(rank>best.rank)best={text:r.data.text.trim(),confidence:r.data.confidence,variant,quality,rank};if(variant===preferred&&r.data.confidence>=93&&r.data.text.length>80)break;}
  return JSON.stringify(best);
 } finally {await worker.terminate();}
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
 const lines=['SmartExtract AI - Verified document','',...Object.entries(fields).filter(([k])=>!k.startsWith('_')&&k!=='raw_text').flatMap(([k,v])=>{const text=k.replaceAll('_',' ')+': '+(typeof v==='object'?JSON.stringify(v):v);return text.match(/.{1,85}/g)||[''];})];
 const pages=[];for(let i=0;i<lines.length;i+=44)pages.push(lines.slice(i,i+44));
 const objects=['<< /Type /Catalog /Pages 2 0 R >>','<< /Type /Pages /Kids ['+pages.map((_,i)=>(4+i*2)+' 0 R').join(' ')+'] /Count '+pages.length+' >>','<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'];
 pages.forEach((page,i)=>{const content='BT /F1 13 Tf 48 790 Td 17 TL '+page.map((x,j)=>(j?'T* ':'')+'('+escape(x)+') Tj').join('\n')+' ET';objects.push('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents '+(5+i*2)+' 0 R >>');objects.push('<< /Length '+content.length+' >>\nstream\n'+content+'\nendstream');});
 let pdf='%PDF-1.4\n', offsets=[0];objects.forEach((x,i)=>{offsets.push(pdf.length);pdf+=(i+1)+' 0 obj\n'+x+'\nendobj\n';});const start=pdf.length;pdf+='xref\n0 '+offsets.length+'\n0000000000 65535 f \n'+offsets.slice(1).map(x=>String(x).padStart(10,'0')+' 00000 n \n').join('')+'trailer\n<< /Size '+offsets.length+' /Root 1 0 R >>\nstartxref\n'+start+'\n%%EOF';
 smartDownload(pdf,name,'application/pdf');
};
