import sqlite3,json,os,uuid,datetime
from pathlib import Path
import httpx

def now():return datetime.datetime.now(datetime.timezone.utc).isoformat()
def db():
    path=os.getenv("LOCAL_DB_PATH","data/smart_extract.db")
    Path(path).parent.mkdir(parents=True,exist_ok=True)
    c=sqlite3.connect(path);c.row_factory=sqlite3.Row
    c.execute("CREATE TABLE IF NOT EXISTS drafts (id TEXT, owner TEXT, revision INTEGER, stage TEXT, payload TEXT, updated TEXT, PRIMARY KEY(owner,id))")
    c.execute("CREATE TABLE IF NOT EXISTS documents (id TEXT, owner TEXT, revision INTEGER, payload TEXT, approved_at TEXT, PRIMARY KEY(owner,id))")
    return c

class Conflict(Exception): pass

def configured():return bool(os.getenv("SUPABASE_URL") and os.getenv("SUPABASE_SERVICE_ROLE_KEY"))

def cloud(method,path,params=None,payload=None):
    key=os.environ["SUPABASE_SERVICE_ROLE_KEY"]
    r=httpx.request(method,os.environ["SUPABASE_URL"].rstrip("/")+"/rest/v1/"+path,
       headers={"apikey":key,"Authorization":"Bearer "+key,"Content-Type":"application/json","Prefer":"return=representation,resolution=merge-duplicates"},
       params=params,json=payload if payload is not None else None,timeout=15)
    if r.status_code==409:raise Conflict("Revision conflict")
    r.raise_for_status()
    return r.json() if r.content else []

def save_draft(owner,id,rev,stage,payload):
    if configured():
        return cloud("POST","document_drafts",params={"on_conflict":"owner,id"},payload={"owner":owner,"id":id,"revision":rev,"stage":stage,"payload":payload,"updated_at":now()})
    with db() as c:
        old=c.execute("SELECT revision FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
        if old and old["revision"]>rev:raise Conflict("Older draft revision")
        c.execute("INSERT INTO drafts VALUES(?,?,?,?,?,?) ON CONFLICT(owner,id) DO UPDATE SET revision=excluded.revision,stage=excluded.stage,payload=excluded.payload,updated=excluded.updated",(id,owner,rev,stage,json.dumps(payload,ensure_ascii=False),now()))
    return {"id":id,"revision":rev,"stage":stage}

def approve(owner,id,rev,payload):
    if configured():
        return cloud("POST","rpc/approve_document",payload={"p_owner":owner,"p_id":id,"p_revision":rev,"p_payload":payload})
    with db() as c:
        old=c.execute("SELECT * FROM documents WHERE owner=? AND id=?",(owner,id)).fetchone()
        if old:
            if old["revision"]==rev and json.loads(old["payload"])==payload:return dict(id=id,revision=rev,fields=payload,approved_at=old["approved_at"])
            raise Conflict("Document is already approved. Use a new document for a new version.")
        d=c.execute("SELECT revision FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
        if d and d["revision"]>rev:raise Conflict("Draft revision is stale")
        t=now();c.execute("INSERT INTO documents VALUES(?,?,?,?,?)",(id,owner,rev,json.dumps(payload,ensure_ascii=False),t))
        c.execute("DELETE FROM drafts WHERE owner=? AND id=?",(owner,id))
    return dict(id=id,revision=rev,fields=payload,approved_at=t)

def list_docs(owner):
    if configured():
        rows=cloud("GET","verified_documents",params={"owner":"eq."+owner,"select":"id,revision,payload,approved_at","order":"approved_at.desc"})
        return [dict(id=r["id"],revision=r["revision"],fields=r["payload"],approved_at=r["approved_at"]) for r in rows]
    with db() as c:
        rows=c.execute("SELECT * FROM documents WHERE owner=? ORDER BY approved_at DESC",(owner,)).fetchall()
    return [dict(id=r["id"],revision=r["revision"],fields=json.loads(r["payload"]),approved_at=r["approved_at"]) for r in rows]

def get_doc(owner,id):return next((r for r in list_docs(owner) if r["id"]==id),None)
def get_draft(owner,id):
    if configured():
        rows=cloud("GET","document_drafts",params={"owner":"eq."+owner,"id":"eq."+id})
        return rows[0] if rows else None
    with db() as c:
        row=c.execute("SELECT * FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
    if not row:return None
    d=dict(row);d["payload"]=json.loads(d["payload"]);return d

def delete_doc(owner,id):
    if configured():cloud("DELETE","verified_documents",params={"owner":"eq."+owner,"id":"eq."+id});return
    with db() as c:c.execute("DELETE FROM documents WHERE owner=? AND id=?",(owner,id))

def save_embedding(owner,id,embedding,layout):
    if configured():
        return cloud("POST","document_embeddings",params={"on_conflict":"owner,document_id,model_version"},payload={"owner":owner,"document_id":id,"model_version":"smart-pattern-1","embedding":embedding,"layout":layout})

def retrieve_embeddings(owner,embedding):
    if not configured():return []
    rows=cloud("POST","rpc/retrieve_layouts",payload={"p_owner":owner,"p_embedding":embedding,"p_limit":4})
    return [{"score":r["similarity"],**r["layout"]} for r in rows if r.get("similarity",0)>=.25]
