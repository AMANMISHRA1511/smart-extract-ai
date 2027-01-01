from fastapi import FastAPI, UploadFile, File, Form, Header, HTTPException, Depends
from fastapi.responses import StreamingResponse
from fastapi.middleware.cors import CORSMiddleware
from .models import ExtractRequest, ApproveRequest, DraftRequest, normalize, validate
from .ocr import recognize
from .ai_router import route, availability
from . import storage
from .learning import train, decode, preferred_variant, provider_feedback, retrieve, embed, pairs
import uuid,os,io,json,asyncio,datetime,re
import httpx
from reportlab.lib.pagesizes import A4
from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle
from reportlab.lib.styles import getSampleStyleSheet
from reportlab.lib import colors
from xml.sax.saxutils import escape

app=FastAPI(title="SmartExtract AI",version="1.0.0")
origins=[s.strip() for s in os.getenv("CORS_ORIGINS","").split(",") if s.strip()]
if origins:app.add_middleware(CORSMiddleware,allow_origins=origins,allow_methods=["GET","POST","PATCH","DELETE"],allow_headers=["Authorization","Content-Type"])

async def owner(authorization: str|None=Header(default=None)):
    if authorization and authorization.startswith("Bearer "):
        token=authorization[7:].strip()
        if not token or len(token)>256:raise HTTPException(401,"Sign in required")
        token_hash=__import__("hashlib").sha256(token.encode()).hexdigest()
        uid=storage.session_owner(token_hash)
        if uid:return uid
        raise HTTPException(401,"Session expired or invalid. Sign in again.")
    if os.getenv("APP_ENV","development")!="production":
        return "local-development"
    raise HTTPException(401,"Sign in required")

def _password_hash(password:str,salt:bytes)->str:
    return __import__("hashlib").pbkdf2_hmac("sha256",password.encode(),salt,310000).hex()

def _new_vendor_session(uid:str)->dict:
    token=__import__("secrets").token_urlsafe(40)
    expires=datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=365)
    storage.save_session(__import__("hashlib").sha256(token.encode()).hexdigest(),uid,expires.isoformat())
    return {"access_token":token,"token_type":"bearer","expires_at":expires.isoformat()}

@app.post("/api/v1/auth/register")
async def register_vendor(payload:dict):
    username=str(payload.get("username","")).strip().lower()
    password=str(payload.get("password",""))
    if not re.fullmatch(r"[a-z0-9_.-]{3,32}",username):
        raise HTTPException(400,"Username must be 3–32 characters: letters, numbers, dot, underscore or hyphen.")
    if len(password)<8 or len(password)>128:
        raise HTTPException(400,"Password must be 8–128 characters.")
    salt=__import__("secrets").token_bytes(16)
    uid=str(uuid.uuid4())
    digest=await asyncio.to_thread(_password_hash,password,salt)
    try:created=await asyncio.to_thread(storage.create_vendor,uid,username,digest,salt.hex())
    except Exception as exc:raise HTTPException(503,"Account storage is unavailable.") from exc
    if not created:raise HTTPException(409,"That username is already taken.")
    session=await asyncio.to_thread(_new_vendor_session,uid)
    return {**session,"user":{"id":uid,"username":username}}

@app.post("/api/v1/auth/login")
async def login_vendor(payload:dict):
    username=str(payload.get("username","")).strip().lower()
    password=str(payload.get("password",""))
    if len(username)>32 or not password or len(password)>128:
        raise HTTPException(401,"Username or password is incorrect.")
    account=await asyncio.to_thread(storage.get_vendor,username)
    valid=False
    if account:
        try:
            actual=await asyncio.to_thread(_password_hash,password,bytes.fromhex(account["salt"]))
            valid=__import__("hmac").compare_digest(actual,account["password_hash"])
        except (ValueError,KeyError,TypeError):valid=False
    if not valid:raise HTTPException(401,"Username or password is incorrect.")
    session=await asyncio.to_thread(_new_vendor_session,account["uid"])
    return {**session,"user":{"id":account["uid"],"username":account["username"]}}

@app.get("/api/v1/auth/me")
async def current_vendor(uid=Depends(owner)):
    if uid=="local-development":return {"id":uid,"username":"local"}
    account=await asyncio.to_thread(storage.get_vendor_by_id,uid)
    if not account:raise HTTPException(401,"Account no longer exists.")
    return {"id":uid,"username":account["username"]}

@app.post("/api/v1/auth/logout")
async def logout_vendor(authorization: str|None=Header(default=None),uid=Depends(owner)):
    if authorization and authorization.startswith("Bearer "):
        token=authorization[7:].strip()
        await asyncio.to_thread(storage.revoke_session,__import__("hashlib").sha256(token.encode()).hexdigest())
    return {"status":"signed_out"}

@app.get("/api/v1/health")
def health():return {"status":"ok","cloud_configured":storage.configured(),"free_only":True,"mode":"cloud" if storage.configured() else "local-development"}
@app.get("/")
def root():return {"name":"SmartExtract AI","docs":"/docs"}

@app.post("/api/v1/extract")
async def extract(req:ExtractRequest,uid=Depends(owner)):
    model=await asyncio.to_thread(train,await asyncio.to_thread(storage.list_docs,uid))
    retrieved=retrieve(req.text,model)
    if storage.configured():
        try:
            indexed=await asyncio.to_thread(storage.retrieve_embeddings,uid,embed([label for label,_ in pairs(req.text)]))
            if indexed:retrieved=indexed
        except (httpx.HTTPError,ValueError,KeyError):pass
    fields,provider,trail=await route(req.text,req.language,req.allow_cloud,req.image_base64,scores=model["providers"],retrieved=retrieved)
    fields,evidence=decode(req.text,model,fields)
    return {"fields":normalize(fields),"provider":provider,"attempts":trail,"learned_suggestions":evidence,"model_version":model["version"],"retrieved_templates":len(retrieved),"warnings":validate(normalize(fields)),"status":"PENDING_REVIEW"}

@app.post("/api/v1/ocr")
async def ocr(file:UploadFile=File(...),language:str=Form("eng"),uid=Depends(owner)):
    if file.content_type not in {"image/png","image/jpeg","image/webp","image/tiff","application/octet-stream"}:raise HTTPException(415,"Supported files: PNG, JPEG, WebP, TIFF")
    try:
        raw=await file.read(12_000_001)
        model=await asyncio.to_thread(train,await asyncio.to_thread(storage.list_docs,uid))
        text,warnings,lang,quality,variant=await asyncio.to_thread(recognize,raw,language,model)
        return {"text":text,"warnings":warnings,"language":lang,"quality_bucket":quality,"ocr_variant":variant}
    except Exception as e:raise HTTPException(422,"Image unreadable or OCR service unavailable") from e

@app.post("/api/v1/documents/draft")
def draft(req:DraftRequest,uid=Depends(owner)):
    id=str(uuid.uuid4());storage.save_draft(uid,id,req.revision,req.stage,req.model_dump());return {"id":id,"revision":req.revision,"stage":req.stage}

@app.patch("/api/v1/documents/{id}/draft")
def update(id:uuid.UUID,req:DraftRequest,uid=Depends(owner)):
    try:return storage.save_draft(uid,str(id),req.revision,req.stage,req.model_dump())
    except storage.Conflict as e:raise HTTPException(409,str(e))

@app.get("/api/v1/jobs/{id}")
def job(id:uuid.UUID,uid=Depends(owner)):
    d=storage.get_draft(uid,str(id))
    if d:return d
    doc=storage.get_doc(uid,str(id))
    if doc:return {"id":str(id),"stage":"SAVED"}
    raise HTTPException(404,"Not found")

@app.post("/api/v1/documents/{id}/validate")
def validation(id:uuid.UUID,req:ApproveRequest,uid=Depends(owner)):
    warnings=validate(normalize(req.fields));return {"valid":not warnings,"warnings":warnings}

@app.post("/api/v1/documents/{id}/approve")
def approve(id:uuid.UUID,req:ApproveRequest,uid=Depends(owner)):
    if not req.confirm_review:raise HTTPException(400,"Explicit review confirmation required")
    data=normalize(req.fields);errors=validate(data)
    if errors:raise HTTPException(422,errors)
    data["raw_text"]=req.raw_text or data.get("raw_text","")
    data.pop("_learning",None)
    if req.learn_pattern:
        data["_learning"]={"consent":True,"quality_bucket":req.quality_bucket,"ocr_variant":req.ocr_variant}
        d=storage.get_draft(uid,str(id))
        if d:
            p=d.get("payload",{});data["_learning"]["provider_feedback"]=provider_feedback(p.get("proposed_fields",{}),data,p.get("provider","local_rules"))
    existing=storage.get_doc(uid,str(id))
    if existing and existing["revision"]==req.revision:
        old=existing["fields"]
        if {k:v for k,v in old.items() if k!="_learning"}=={k:v for k,v in data.items() if k!="_learning"}: return existing
    try: saved=storage.approve(uid,str(id),req.revision,data)
    except storage.Conflict as e:raise HTTPException(409,str(e))
    if req.learn_pattern and storage.configured():
        templates=train([saved])["templates"]
        if templates:
            t=templates[0]
            try:storage.save_embedding(uid,str(id),t["embedding"],{"field_map":t["anchors"],"document_type":t["type"]})
            except (httpx.HTTPError,ValueError,KeyError):pass # approval survives indexing failure
    return saved

@app.get("/api/v1/documents")
def documents(uid=Depends(owner)):return storage.list_docs(uid)
@app.get("/api/v1/documents/{id}")
def document(id:uuid.UUID,uid=Depends(owner)):
    d=storage.get_doc(uid,str(id))
    if not d:raise HTTPException(404,"Approved document not found")
    return d
@app.delete("/api/v1/documents/{id}")
def delete(id:uuid.UUID,uid=Depends(owner)):
    storage.delete_doc(uid,str(id));return {"deleted":True}

@app.get("/api/v1/documents/{id}/pdf")
def pdf(id:uuid.UUID,uid=Depends(owner)):
    d=storage.get_doc(uid,str(id))
    if not d:raise HTTPException(404,"Approved document not found")
    b=io.BytesIO();styles=getSampleStyleSheet();body=[Paragraph("SmartExtract AI — Verified document",styles["Title"]),Spacer(1,12)]
    for k,v in d["fields"].items():
        if k=="raw_text" or k.startswith("_"):continue
        if k=="items" and isinstance(v,list):
            body.append(Paragraph("Invoice line items",styles["Heading2"]))
            data=[["Description","Qty","Unit price","Printed total","Calculated"]]
            for row in v:
                if not isinstance(row,dict):continue
                data.append([Paragraph(escape(str(row.get("description") or "Unspecified")),styles["BodyText"])]+[str(row.get(c) if row.get(c) not in (None,"") else "Review") for c in ("quantity","unit_price","amount","calculated_amount")])
            table=Table(data,colWidths=[170,47,76,76,84],repeatRows=1)
            table.setStyle(TableStyle([("BACKGROUND",(0,0),(-1,0),colors.HexColor("#EAF0F5")),("FONTNAME",(0,0),(-1,0),"Helvetica-Bold"),("GRID",(0,0),(-1,-1),0.4,colors.lightgrey),("VALIGN",(0,0),(-1,-1),"TOP"),("ALIGN",(1,1),(-1,-1),"RIGHT")]))
            body.extend([table,Spacer(1,12)])
            continue
        val=json.dumps(v,ensure_ascii=False) if isinstance(v,(dict,list)) else str(v or "")
        body.append(Paragraph(f"<b>{escape(k.replace('_',' ').title())}:</b> {escape(val)}",styles["BodyText"]))
    body.append(Spacer(1,12));body.append(Paragraph("Approved "+escape(d["approved_at"]),styles["Normal"]))
    SimpleDocTemplate(b,pagesize=A4).build(body);b.seek(0)
    return StreamingResponse(b,media_type="application/pdf",headers={"Content-Disposition":f'attachment; filename="{id}.pdf"'})

@app.post("/api/v1/search")
def search(query:dict,uid=Depends(owner)):
    terms=str(query.get("query","")).lower().split()
    return [d for d in storage.list_docs(uid) if all(t in json.dumps(d["fields"],ensure_ascii=False).lower() for t in terms)]

@app.get("/api/v1/reports")
def reports(uid=Depends(owner)):
    from decimal import Decimal
    from .models import amount
    docs=storage.list_docs(uid);totals={}
    for d in docs:
        f=d["fields"];a=amount(f.get("total",f.get("total_amount")))
        if a is not None:
            currency=f.get("currency","unknown");totals[currency]=totals.get(currency,Decimal(0))+Decimal(a)
    return {"documents":len(docs),"totals_by_currency":{k:str(v) for k,v in totals.items()}}

@app.get("/api/v1/learning")
def learning(uid=Depends(owner)):
    model=train(storage.list_docs(uid))
    return {"version":model["version"],"approved_training_examples":model["samples"],"learned_labels":len(model["labels"]),"vision_profiles":model["vision"],"provider_quality":model["providers"],"provider_status":availability()}


@app.get("/api/v1/learning/export")
def training_export(uid=Depends(owner)):
    """Explicit authenticated export, never an automatic third-party training upload."""
    lines=[]
    for doc in storage.list_docs(uid):
        f=doc["fields"]
        if not (f.get("_learning") or {}).get("consent") or not f.get("raw_text"):continue
        lines.append(json.dumps({"input":f["raw_text"],"output":{k:v for k,v in f.items() if k not in {"raw_text","_learning"}}},ensure_ascii=False))
    return StreamingResponse(iter(["\n".join(lines)]),media_type="application/x-ndjson",headers={"Content-Disposition":"attachment; filename=approved-training.jsonl"})
