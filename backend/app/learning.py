"""Tenant-scoped adaptive vision and field decoder; no generative value synthesis."""
from __future__ import annotations
from collections import Counter, defaultdict
from math import sqrt
import hashlib,json
import re, unicodedata

PAIR = re.compile(r"^\s*([^:\n]{2,65})\s*[:：=]\s*(\S.*?)\s*$")
ALLOWED = re.compile(r"^[a-z][a-z0-9_]{1,63}$")
RESERVED = {"raw_text","source_language","output_language","document_type","items","currency","_learning"}

def canon(s):
    return " ".join(unicodedata.normalize("NFKC",str(s)).casefold().split())

def encode(label):
    """Character trigram encoder: robust to small OCR spelling errors."""
    s="^"+canon(label)+"$"
    return {s[i:i+3] for i in range(max(1,len(s)-2))}

def similarity(a,b):
    x,y=encode(a),encode(b)
    return len(x&y)/max(1,len(x|y))

def pairs(text):
    for line in text.splitlines():
        m=PAIR.match(line)
        if m:
            yield canon(m.group(1)),m.group(2).strip()

def train(verified_documents):
    """Learn only from opted-in, approved evidence. Never retain field values as weights."""
    counts=defaultdict(Counter); vision=defaultdict(Counter); samples=0; templates=[]; providers=defaultdict(lambda:{"accepted":0,"compared":0})
    for doc in verified_documents:
        f=doc.get("fields",{})
        meta=f.get("_learning") or {}
        if not meta.get("consent"): continue
        feedback=meta.get("provider_feedback") or {}
        name=feedback.get("provider")
        if name in {"gemini","groq","cloudflare","openrouter","local_rules"}:
            providers[name]["accepted"]+=int(feedback.get("accepted",0))
            providers[name]["compared"]+=int(feedback.get("compared",0))
        samples+=1
        anchors={}
        for label,value in pairs(f.get("raw_text","")):
            # Accept only unique evidence alignments, not ambiguous totals/names.
            matches=[k for k,v in f.items() if k not in RESERVED and ALLOWED.fullmatch(k) and isinstance(v,(str,int,float)) and canon(v)==canon(value)]
            if len(matches)==1 and not re.search(r"\d{3,}|@",label):
                counts[label][matches[0]]+=1
                anchors[label]=matches[0]
        if anchors:
            templates.append({"embedding":embed(list(anchors)), "anchors":anchors,"type":f.get("document_type","general_document")})
        bucket=meta.get("quality_bucket")
        variant=meta.get("ocr_variant")
        if bucket in {"blurred","low_contrast","normal"} and variant in {"original","enhanced","threshold"}:
            # A sample contributes only if the approved values were evidenced in OCR.
            evidenced=sum(1 for k,v in f.items() if k not in RESERVED and isinstance(v,str) and len(v)>2 and canon(v) in canon(f.get("raw_text","")))
            if evidenced>=2: vision[bucket][variant]+=1
    return {"version":"smart-pattern-1","samples":samples,"labels":{k:dict(v) for k,v in counts.items()},"vision":{k:dict(v) for k,v in vision.items()},"providers":dict(providers),"templates":templates}

def decode(text,model,fields):
    """Suggest fields from current document evidence; conflicts/uncertainty stay reviewable."""
    extracted=dict(fields); evidence=[]
    for label,value in pairs(text):
        candidates=[]
        for anchor,counts in model["labels"].items():
            sim=similarity(anchor,label)
            if sim<0.7: continue
            for field,support in counts.items():
                candidates.append((sim*(support+1)/(sum(counts.values())+1),support,field,anchor))
        candidates.sort(reverse=True)
        if not candidates:continue
        score,support,field,anchor=candidates[0]
        if support<2 or score<0.82:continue
        if any(c[2]!=field and c[0]>=score-.12 for c in candidates[1:]):continue
        if field in extracted and extracted[field] not in (None,"",value):continue
        if field not in extracted or extracted[field] in (None,""):
            extracted[field]=value
            evidence.append({"field":field,"label":label,"support":support,"score":round(score,3)})
    return extracted,evidence

def preferred_variant(model,bucket):
    votes=model.get("vision",{}).get(bucket,{})
    if not votes:return None
    winner=max(votes,key=votes.get)
    return winner if votes[winner]>=2 else None


def provider_feedback(proposed,approved,provider):
    keys=[k for k,v in proposed.items() if k not in RESERVED and v not in (None,"",[])]
    return {"provider":provider,"compared":len(keys),"accepted":sum(canon(proposed[k])==canon(approved.get(k,"")) for k in keys)}


def embed(labels,dimensions=256):
    """Deterministic local hashed label encoder. No paid embedding service."""
    vector=[0.0]*dimensions
    for label in labels:
        for token in encode(label):
            h=hashlib.blake2b(token.encode("utf-8"),digest_size=8).digest()
            index=int.from_bytes(h[:4],"little")%dimensions
            vector[index]+=1 if h[4]&1 else -1
    norm=sqrt(sum(x*x for x in vector)) or 1
    return [x/norm for x in vector]

def retrieve(text,model,k=4):
    query=embed([label for label,_ in pairs(text)])
    scored=[(sum(a*b for a,b in zip(query,t["embedding"])),t) for t in model.get("templates",[])]
    scored.sort(key=lambda x:x[0],reverse=True)
    return [{"score":round(score,3),"document_type":t["type"],"field_map":t["anchors"]} for score,t in scored[:k] if score>=.25]
