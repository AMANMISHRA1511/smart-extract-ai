from fastapi import FastAPI, UploadFile, File, Form, Header, HTTPException, Depends
from fastapi.responses import StreamingResponse
from fastapi.middleware.cors import CORSMiddleware
from .models import ExtractRequest, ApproveRequest, DraftRequest, normalize, validate
from .ocr import recognize
from .ai_router import route, availability
from . import storage
from .learning import train, decode, preferred_variant, provider_feedback, retrieve, embed, pairs
import uuid,os,io,json,asyncio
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
    google_client_id=os.getenv("GOOGLE_OAUTH_CLIENT_ID","").strip()
    if google_client_id:
        if not authorization or not authorization.startswith("Bearer "):raise HTTPException(401,"Sign in required")
        try:
            claims=await asyncio.to_thread(verify_google_id_token,authorization[7:],google_client_id)
        except ValueError as e:raise HTTPException(401,"Invalid Google sign-in token") from e
        return claims["sub"]
    if os.getenv("APP_ENV","development")=="production":raise HTTPException(503,"Google OAuth is not configured")
    return "local-development"

def verify_google_id_token(token:str,client_id:str):
    """Verify Google's signed ID token and enforce this app's OAuth audience."""
    try:
        from google.auth.transport.requests import Request
        from google.oauth2 import id_token
        claims=id_token.verify_oauth2_token(token,Request(),audience=client_id)
        if claims.get("email_verified") is not True or not claims.get("sub"):
            raise ValueError("Google account is not verified")
        return claims
    except Exception as e:
        raise ValueError("Google token verification failed") from e


@app.post("/api/v1/auth/google")
async def google_session(payload:dict):
    """Exchange a Google ID token for a Supabase access token used by owner()."""
    identity=(payload.get("id_token") or "").strip()
    if not identity or len(identity)>10000:
        raise HTTPException(400,"A valid Google ID token is required")
    base=os.getenv("SUPABASE_URL","").rstrip("/")
    anon=os.getenv("SUPABASE_ANON_KEY","")
    if not base or not anon:
        raise HTTPException(503,"Supabase Google authentication is not configured")
    try:
        async with httpx.AsyncClient(timeout=15) as client:
            response=await client.post(
                base+"/auth/v1/token?grant_type=id_token",
                headers={"apikey":anon,"Content-Type":"application/json"},
                json={"provider":"google","id_token":identity},
            )
        if response.status_code>=400:
            raise HTTPException(401,"Google token was rejected by Supabase")
        data=response.json()
        if not data.get("access_token") or not (data.get("user") or {}).get("id"):
            raise HTTPException(401,"Supabase did not return an authenticated session")
        return {"access_token":data["access_token"],"expires_in":data.get("expires_in",3600)}
    except HTTPException:
        raise
    except httpx.HTTPError as exc:
        raise HTTPException(503,"Supabase authentication is temporarily unavailable") from exc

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
