function selectLocal(accept){
 return new Promise(resolve=>{
 const el=document.createElement('input');el.type='file';el.accept=accept;
 el.onchange=()=>resolve(el.files[0]);el.oncancel=()=>resolve(null);el.click();
 });
}
function groupText(items){
 const rows=[];
 for(const i of items){
 if(!i.str?.trim())continue;
 const y=i.transform[5],x=i.transform[4];
 let row=rows.find(r=>Math.abs(r.y-y)<3);
 if(!row){row={y,words:[]};rows.push(row);}
 row.words.push({x,text:i.str.trim()});
 }
 return rows.sort((a,b)=>b.y-a.y).map(r=>r.words.sort((a,b)=>a.x-b.x).map(w=>w.text).join(' ')).join('\n');
}
async function pdfText(file,lang){
 const pdfjs=await import('./docs/pdf.mjs');
 pdfjs.GlobalWorkerOptions.workerSrc=new URL('docs/pdf.worker.mjs',document.baseURI).href;
 const task=pdfjs.getDocument({data:new Uint8Array(await file.arrayBuffer()),isEvalSupported:false,disableFontFace:true,useSystemFonts:true});
 try{
 const pdf=await task.promise;
 if(pdf.numPages>15)throw Error('Split PDFs into files of 15 pages or fewer.');
 const pages=[];
 for(let n=1;n<=pdf.numPages;n++){
 const page=await pdf.getPage(n);
 let text=groupText((await page.getTextContent()).items);
 if(text.replace(/\s/g,'').length<28){
 const size=page.getViewport({scale:1}),viewport=page.getViewport({scale:Math.min(2.5,1900/Math.max(size.width,size.height))});
 const canvas=document.createElement('canvas');canvas.width=viewport.width;canvas.height=viewport.height;
 await page.render({canvasContext:canvas.getContext('2d'),viewport}).promise;
 const url=URL.createObjectURL(await new Promise(r=>canvas.toBlob(r)));
 try{text=JSON.parse(await smartOcr(url,lang,'original')).text;}finally{URL.revokeObjectURL(url);canvas.width=1;canvas.height=1;}
 }
 if(!text.trim())throw Error('Unreadable PDF page '+n+'. Try a clearer copy.');
 pages.push(text);page.cleanup();
 }
 return pages.join('\n');
 }finally{await task.destroy();}
}
async function wordText(file){
 const unpacked=fflate.unzipSync(new Uint8Array(await file.arrayBuffer()),{filter:e=>e.name==='word/document.xml'&&e.originalSize<6000000});
 const content=unpacked['word/document.xml'];if(!content)throw Error('Choose a standard, unencrypted DOCX file.');
 const doc=new DOMParser().parseFromString(fflate.strFromU8(content),'application/xml');
 const get=(el,n)=>Array.from(el.getElementsByTagNameNS('*',n));
 function insideCell(el){for(let a=el.parentElement;a;a=a.parentElement)if(a.localName==="tc")return true;return false;}
 const words=el=>get(el,'t').map(t=>t.textContent).join('');
 return [...doc.getElementsByTagName('*')].filter(el=>el.localName==='tr'||el.localName==='p'&&!insideCell(el)).map(el=>el.localName==='tr'?get(el,'tc').map(words).join(' '):words(el)).join('\n');
}
window.pickDocument=async lang=>{
 try{
 const file=await selectLocal('image/*,.pdf,.docx,.txt,.csv,.tsv');if(!file)return '';
 if(file.size>12000000)throw Error('Maximum upload size is 12 MB.');
 const name=file.name,ext=name.split('.').pop().toLowerCase();
 let text;
 if(ext==='pdf')text=await pdfText(file,lang);
 else if(ext==='docx')text=await wordText(file);
 else if(['txt','csv','tsv'].includes(ext)){
 text=await file.text();
 if(ext!=='txt')text=text.replace(/("(?:[^"]|"")*")|[,;\t]/g,(m,s)=>s?s.slice(1,-1).replace(/""/g,'"'):' ');
 }else if(file.type.startsWith('image/')){
 const image=await new Promise((res,rej)=>{const reader=new FileReader();reader.onload=()=>res(reader.result);reader.onerror=rej;reader.readAsDataURL(file);});
 return JSON.stringify({name,image});
 }else throw Error('Choose PDF, DOCX, TXT, CSV, TSV or an image.');
 if(!text.trim()||text.length>150000)throw Error('No readable text or more than 150,000 characters. Try a smaller document.');
 return JSON.stringify({name,text});
 }catch(e){return JSON.stringify({error:String(e.message||'Cannot read file.').slice(0,150)});}
};
window.backupInput=async()=>{const file=await selectLocal('.json');if(!file)return '';if(file.size>16000000)throw Error('Backup too large');return file.text();};
