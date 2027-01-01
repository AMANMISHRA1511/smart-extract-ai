import sqlite3,json,os,uuid,datetime,math
from pathlib import Path
import httpx

def now():return datetime.datetime.now(datetime.timezone.utc).isoformat()
def postgres_configured():
    url=os.getenv("DATABASE_URL","")
    return url.startswith(("postgres://","postgresql://"))
def supabase_configured():
    return bool(os.getenv("SUPABASE_URL") and os.getenv("SUPABASE_SERVICE_ROLE_KEY"))
def configured():
    return postgres_configured() or supabase_configured()

def db():
    if postgres_configured():
        import psycopg
        from psycopg.rows import dict_row
        c=psycopg.connect(os.environ["DATABASE_URL"],row_factory=dict_row)
        c.execute("CREATE TABLE IF NOT EXISTS drafts (id TEXT, owner TEXT, revision INTEGER, stage TEXT, payload TEXT, updated TEXT, PRIMARY KEY(owner,id))")
        c.execute("CREATE TABLE IF NOT EXISTS documents (id TEXT, owner TEXT, revision INTEGER, payload TEXT, approved_at TEXT, PRIMARY KEY(owner,id))")
        c.execute("CREATE TABLE IF NOT EXISTS document_embeddings (owner TEXT, document_id TEXT, model_version TEXT, embedding TEXT NOT NULL, layout TEXT NOT NULL, PRIMARY KEY(owner,document_id,model_version))")
        c.execute("CREATE TABLE IF NOT EXISTS vendor_accounts (uid TEXT PRIMARY KEY, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, salt TEXT NOT NULL, created TEXT NOT NULL)")
        c.execute("CREATE TABLE IF NOT EXISTS vendor_sessions (token_hash TEXT PRIMARY KEY, owner TEXT NOT NULL, expires TEXT NOT NULL)")
        return c
    path=os.getenv("LOCAL_DB_PATH","data/smart_extract.db")
    Path(path).parent.mkdir(parents=True,exist_ok=True)
    c=sqlite3.connect(path);c.row_factory=sqlite3.Row
    c.execute("CREATE TABLE IF NOT EXISTS drafts (id TEXT, owner TEXT, revision INTEGER, stage TEXT, payload TEXT, updated TEXT, PRIMARY KEY(owner,id))")
    c.execute("CREATE TABLE IF NOT EXISTS documents (id TEXT, owner TEXT, revision INTEGER, payload TEXT, approved_at TEXT, PRIMARY KEY(owner,id))")
    c.execute("CREATE TABLE IF NOT EXISTS vendor_accounts (uid TEXT PRIMARY KEY, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, salt TEXT NOT NULL, created TEXT NOT NULL)")
    c.execute("CREATE TABLE IF NOT EXISTS vendor_sessions (token_hash TEXT PRIMARY KEY, owner TEXT NOT NULL, expires TEXT NOT NULL)")
    return c

def execute(c,sql,params=()):
    return c.execute(sql.replace("?","%s") if postgres_configured() else sql,params)

class Conflict(Exception): pass

def cloud(method,path,params=None,payload=None):
    key=os.environ["SUPABASE_SERVICE_ROLE_KEY"]
    r=httpx.request(method,os.environ["SUPABASE_URL"].rstrip("/")+"/rest/v1/"+path,
       headers={"apikey":key,"Authorization":"Bearer "+key,"Content-Type":"application/json","Prefer":"return=representation,resolution=merge-duplicates"},
       params=params,json=payload if payload is not None else None,timeout=15)
    if r.status_code==409:raise Conflict("Revision conflict")
    r.raise_for_status()
    return r.json() if r.content else []

def save_draft(owner,id,rev,stage,payload):
    if supabase_configured():
        return cloud("POST","document_drafts",params={"on_conflict":"owner,id"},payload={"owner":owner,"id":id,"revision":rev,"stage":stage,"payload":payload,"updated_at":now()})
    with db() as c:
        old=execute(c,"SELECT revision FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
        if old and old["revision"]>rev:raise Conflict("Older draft revision")
        execute(c,"INSERT INTO drafts VALUES(?,?,?,?,?,?) ON CONFLICT(owner,id) DO UPDATE SET revision=excluded.revision,stage=excluded.stage,payload=excluded.payload,updated=excluded.updated",(id,owner,rev,stage,json.dumps(payload,ensure_ascii=False),now()))
    return {"id":id,"revision":rev,"stage":stage}

def approve(owner,id,rev,payload):
    if supabase_configured():
        return cloud("POST","rpc/approve_document",payload={"p_owner":owner,"p_id":id,"p_revision":rev,"p_payload":payload})
    with db() as c:
        old=execute(c,"SELECT * FROM documents WHERE owner=? AND id=?",(owner,id)).fetchone()
        if old:
            if old["revision"]==rev and json.loads(old["payload"])==payload:return dict(id=id,revision=rev,fields=payload,approved_at=old["approved_at"])
            raise Conflict("Document is already approved. Use a new document for a new version.")
        d=execute(c,"SELECT revision FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
        if d and d["revision"]>rev:raise Conflict("Draft revision is stale")
        t=now();execute(c,"INSERT INTO documents VALUES(?,?,?,?,?)",(id,owner,rev,json.dumps(payload,ensure_ascii=False),t))
        execute(c,"DELETE FROM drafts WHERE owner=? AND id=?",(owner,id))
    return dict(id=id,revision=rev,fields=payload,approved_at=t)

def list_docs(owner):
    if supabase_configured():
        rows=cloud("GET","verified_documents",params={"owner":"eq."+owner,"select":"id,revision,payload,approved_at","order":"approved_at.desc"})
        return [dict(id=r["id"],revision=r["revision"],fields=r["payload"],approved_at=r["approved_at"]) for r in rows]
    with db() as c:
        rows=execute(c,"SELECT * FROM documents WHERE owner=? ORDER BY approved_at DESC",(owner,)).fetchall()
    return [dict(id=r["id"],revision=r["revision"],fields=json.loads(r["payload"]),approved_at=r["approved_at"]) for r in rows]

def get_doc(owner,id):return next((r for r in list_docs(owner) if r["id"]==id),None)
def get_draft(owner,id):
    if supabase_configured():
        rows=cloud("GET","document_drafts",params={"owner":"eq."+owner,"id":"eq."+id})
        return rows[0] if rows else None
    with db() as c:
        row=execute(c,"SELECT * FROM drafts WHERE owner=? AND id=?",(owner,id)).fetchone()
    if not row:return None
    d=dict(row);d["payload"]=json.loads(d["payload"]);return d

def delete_doc(owner,id):
    if supabase_configured():cloud("DELETE","verified_documents",params={"owner":"eq."+owner,"id":"eq."+id});return
    with db() as c:execute(c,"DELETE FROM documents WHERE owner=? AND id=?",(owner,id))

def save_embedding(owner,id,embedding,layout):
    if supabase_configured():
        return cloud("POST","document_embeddings",params={"on_conflict":"owner,document_id,model_version"},payload={"owner":owner,"document_id":id,"model_version":"smart-pattern-1","embedding":embedding,"layout":layout})
    if postgres_configured():
        with db() as c:
            execute(c,"INSERT INTO document_embeddings VALUES(?,?,?,?,?) ON CONFLICT(owner,document_id,model_version) DO UPDATE SET embedding=excluded.embedding,layout=excluded.layout",(owner,id,"smart-pattern-1",json.dumps(embedding),json.dumps(layout,ensure_ascii=False)))

def retrieve_embeddings(owner,embedding):
    if supabase_configured():
        rows=cloud("POST","rpc/retrieve_layouts",payload={"p_owner":owner,"p_embedding":embedding,"p_limit":4})
        return [{"score":r["similarity"],**r["layout"]} for r in rows if r.get("similarity",0)>=.25]
    if not postgres_configured():return []
    with db() as c:
        rows=execute(c,"SELECT embedding,layout FROM document_embeddings WHERE owner=?",(owner,)).fetchall()
    def cosine(other):
        dot=sum(float(a)*float(b) for a,b in zip(embedding,other))
        na=math.sqrt(sum(float(a)**2 for a in embedding));nb=math.sqrt(sum(float(b)**2 for b in other))
        return dot/(na*nb) if na and nb else 0.0
    result=[]
    for row in rows:
        try:
            score=cosine(json.loads(row["embedding"]));layout=json.loads(row["layout"])
            if score>=.25:result.append({"score":score,**layout})
        except (ValueError,TypeError,KeyError):continue
    return sorted(result,key=lambda x:x["score"],reverse=True)[:4]


def create_vendor(uid,username,password_hash,salt):
    username=username.strip().lower()
    try:
        with db() as c:
            execute(c,"INSERT INTO vendor_accounts VALUES(?,?,?,?,?)",(uid,username,password_hash,salt,now()))
        return True
    except Exception as exc:
        message=str(exc).lower()
        if "unique" in message or "duplicate" in message:
            return False
        raise

def get_vendor(username):
    with db() as c:
        row=execute(c,"SELECT uid,username,password_hash,salt FROM vendor_accounts WHERE username=?",(username.strip().lower(),)).fetchone()
    return dict(row) if row else None

def save_session(token_hash,owner,expires):
    with db() as c:
        execute(c,"INSERT INTO vendor_sessions VALUES(?,?,?)",(token_hash,owner,expires))

def session_owner(token_hash):
    with db() as c:
        row=execute(c,"SELECT owner,expires FROM vendor_sessions WHERE token_hash=?",(token_hash,)).fetchone()
    if not row:return None
    try:
        if datetime.datetime.fromisoformat(row["expires"])<=datetime.datetime.now(datetime.timezone.utc):return None
    except (ValueError,TypeError):return None
    return row["owner"]

def revoke_session(token_hash):
    with db() as c:
        execute(c,"DELETE FROM vendor_sessions WHERE token_hash=?",(token_hash,))


def get_vendor_by_id(uid):
    with db() as c:
        row=execute(c,"SELECT uid,username FROM vendor_accounts WHERE uid=?",(uid,)).fetchone()
    return dict(row) if row else None
