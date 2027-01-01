from PIL import Image, ImageOps, ImageFilter, ImageStat
import io, subprocess, shutil, re, csv, time
from .learning import preferred_variant
from .extractor import extract_rules

Image.MAX_IMAGE_PIXELS=30_000_000

def enhance(image: Image.Image) -> Image.Image:
    image=ImageOps.exif_transpose(image).convert("L")
    image.thumbnail((2800,2800))
    if min(image.size)<900:
        scale=min(2.5,900/min(image.size))
        image=image.resize((int(image.width*scale),int(image.height*scale)))
    return ImageOps.autocontrast(image.filter(ImageFilter.MedianFilter(3))).filter(ImageFilter.UnsharpMask(2,130,3))

def quality_bucket(image):
    gray=ImageOps.exif_transpose(image).convert("L")
    gray.thumbnail((1000,1000))
    contrast=ImageStat.Stat(gray).stddev[0]
    if contrast<25:return "low_contrast"
    # Edge variance is a lightweight sharpness descriptor, not a blur probability.
    edges=gray.filter(ImageFilter.FIND_EDGES)
    if ImageStat.Stat(edges.crop((1,1,gray.width-1,gray.height-1))).stddev[0]<12:return "blurred"
    return "normal"

def run_ocr(v,selected,timeout=12):
    mem=io.BytesIO();v.save(mem,format="PNG")
    try:
        r=subprocess.run(["tesseract","stdin","stdout","-l",selected,"--psm","6","tsv"],input=mem.getvalue(),capture_output=True,timeout=max(.2,min(float(timeout),12)))
    except subprocess.TimeoutExpired:return "",0
    if r.returncode!=0:return "",0
    lines={};weighted=0;count=0
    for row in csv.DictReader(io.StringIO(r.stdout.decode("utf-8","replace")),delimiter="\t"):
        word=(row.get("text") or "").strip()
        try: conf=float(row.get("conf","-1"))
        except ValueError:continue
        if not word or conf<0:continue
        key=tuple(row[k] for k in ("page_num","block_num","par_num","line_num"))
        lines.setdefault(key,[]).append(word)
        weighted+=len(word)*conf;count+=len(word)
    return "\n".join(" ".join(words) for words in lines.values()),weighted/max(1,count)

def recognize(raw: bytes, language: str="eng",model=None):
    if not shutil.which("tesseract"): raise RuntimeError("Tesseract is not installed")
    if len(raw)>12_000_000: raise ValueError("Image exceeds 12 MB")
    original=Image.open(io.BytesIO(raw)); original.load()
    if original.width*original.height>30_000_000 or min(original.size)<4: raise ValueError("Image size is invalid")
    lang=language if re.fullmatch(r"[a-zA-Z_+]{2,32}",language) else "eng"
    available=subprocess.run(["tesseract","--list-langs"],capture_output=True,text=True,timeout=10).stdout.splitlines()
    selected="+".join(x for x in lang.split("+") if x in available) or "eng"
    deadline=time.monotonic()+35
    quality=quality_bucket(original)
    improved=enhance(original)
    variants={"original":ImageOps.exif_transpose(original).convert("RGB"),"enhanced":improved,"threshold":improved.point(lambda p: 255 if p>150 else 0)}
    preferred=preferred_variant(model or {},quality)
    order=sorted(variants,key=lambda x:x!=preferred)
    best="";score=-1;winner="original";warnings=[]
    for name in order:
        remaining=deadline-time.monotonic()
        if remaining<=.2:break
        candidate,confidence=run_ocr(variants[name],selected,remaining)
        # Favor both OCR confidence and readable coverage. Do not equate confidence with accuracy.
        rank=confidence+min(12,len(re.findall(r"[\w\d]",candidate))/30)
        if candidate and rank>score:
            score=rank;best=candidate;winner=name
        if name==preferred and confidence>=90 and len(candidate)>80:break
    # Tables are often missed on a full document scan because of small text and white space.
    # A generic overlapping-band pass preserves row structure without vendor-specific coordinates.
    initial=extract_rules(best,selected)
    has_invoice_hint=bool(re.search(r"invoice|description|unit\s*price|tax|total",best,re.I))
    if has_invoice_hint and (not initial.get("items") or len(initial["items"])<3 or initial.get("calculation_warning")):
        src=ImageOps.exif_transpose(original).convert("L")
        w,h=src.size;bands=[]
        for lo,hi in ((.18,.60),(.36,.78),(0,.42),(.58,1)):
            remaining=deadline-time.monotonic()
            if remaining<=.2:break
            crop=src.crop((0,int(h*lo),w,int(h*hi)))
            scale=min(3,3600/w)
            if scale>1:crop=crop.resize((round(crop.width*scale),round(crop.height*scale)),Image.Resampling.LANCZOS)
            candidate,confidence=run_ocr(crop,selected,remaining)
            f=extract_rules(candidate,selected)
            n=len(f.get("items",[]))
            has_table=bool(re.search(r"(?:description|item|product|particulars).*?(?:qty|quantity|unit\s*price|rate|price|amount|total)",candidate,re.I))
            if has_table:
                rank=15*n+8*sum(k in f for k in ("total","tax","invoice_date","invoice_number"))+confidence/20
                bands.append((rank,candidate))
            if n>=3 and f.get("total") and f.get("tax"):break
        if bands:
            candidate=max(bands,key=lambda x:x[0])[1]
            best=best+"\n"+candidate
            winner=winner+"+table"
    if not best: warnings.append("No readable text found. Add the missing data manually.")
    if selected!=lang: warnings.append(f"Requested OCR pack unavailable; used {selected}.")
    return best,warnings,selected,quality,winner
