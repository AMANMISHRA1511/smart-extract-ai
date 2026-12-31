import datetime
import json
import math
import os
import sqlite3
from pathlib import Path

import httpx


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def db():
    path = os.getenv("LOCAL_DB_PATH", "data/smart_extract.db")
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    c = sqlite3.connect(path)
    c.row_factory = sqlite3.Row
    c.execute("CREATE TABLE IF NOT EXISTS drafts (id TEXT, owner TEXT, revision INTEGER, stage TEXT, payload TEXT, updated TEXT, PRIMARY KEY(owner,id))")
    c.execute("CREATE TABLE IF NOT EXISTS documents (id TEXT, owner TEXT, revision INTEGER, payload TEXT, approved_at TEXT, PRIMARY KEY(owner,id))")
    return c


class Conflict(Exception):
    pass


def neon_configured():
    return bool(os.getenv("DATABASE_URL"))


def supabase_configured():
    return bool(os.getenv("SUPABASE_URL") and os.getenv("SUPABASE_SERVICE_ROLE_KEY"))


def auth_configured():
    return bool(os.getenv("SUPABASE_URL") and os.getenv("SUPABASE_ANON_KEY"))


def configured():
    return neon_configured() or supabase_configured()


def pg():
    import psycopg
    from psycopg.rows import dict_row

    return psycopg.connect(
        os.environ["DATABASE_URL"],
        row_factory=dict_row,
        connect_timeout=10,
        application_name="smart-extract-ai",
    )


def pg_json(value):
    from psycopg.types.json import Jsonb
    return Jsonb(value)


def vector_literal(values):
    if not isinstance(values, (list, tuple)) or len(values) != 256:
        raise ValueError("Embedding must contain 256 values")
    nums = [float(v) for v in values]
    if not all(math.isfinite(v) for v in nums):
        raise ValueError("Embedding contains a non-finite value")
    return "[" + ",".join(format(v, ".9g") for v in nums) + "]"


def cloud(method, path, params=None, payload=None):
    key = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
    r = httpx.request(
        method,
        os.environ["SUPABASE_URL"].rstrip("/") + "/rest/v1/" + path,
        headers={"apikey": key, "Authorization": "Bearer " + key, "Content-Type": "application/json", "Prefer": "return=representation,resolution=merge-duplicates"},
        params=params,
        json=payload if payload is not None else None,
        timeout=15,
    )
    if r.status_code == 409:
        raise Conflict("Revision conflict")
    r.raise_for_status()
    return r.json() if r.content else []


def save_draft(owner, id, rev, stage, payload):
    if neon_configured():
        with pg() as c:
            row = c.execute(
                """INSERT INTO document_drafts(owner_id,id,revision,stage,payload,updated_at)
                   VALUES (%s,%s,%s,%s,%s,%s)
                   ON CONFLICT(owner_id,id) DO UPDATE SET revision=EXCLUDED.revision,
                     stage=EXCLUDED.stage,payload=EXCLUDED.payload,updated_at=EXCLUDED.updated_at
                   WHERE document_drafts.revision <= EXCLUDED.revision
                   RETURNING id,revision,stage""",
                (owner, id, rev, stage, pg_json(payload), now()),
            ).fetchone()
        if not row:
            raise Conflict("Older draft revision")
        return {"id": str(row["id"]), "revision": row["revision"], "stage": row["stage"]}
    if supabase_configured():
        return cloud("POST", "document_drafts", params={"on_conflict": "owner,id"}, payload={"owner": owner, "id": id, "revision": rev, "stage": stage, "payload": payload, "updated_at": now()})
    with db() as c:
        old = c.execute("SELECT revision FROM drafts WHERE owner=? AND id=?", (owner, id)).fetchone()
        if old and old["revision"] > rev:
            raise Conflict("Older draft revision")
        c.execute("INSERT INTO drafts VALUES(?,?,?,?,?,?) ON CONFLICT(owner,id) DO UPDATE SET revision=excluded.revision,stage=excluded.stage,payload=excluded.payload,updated=excluded.updated", (id, owner, rev, stage, json.dumps(payload, ensure_ascii=False), now()))
    return {"id": id, "revision": rev, "stage": stage}


def approve(owner, id, rev, payload):
    if neon_configured():
        with pg() as c:
            c.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s,0))", (owner + str(id),))
            old = c.execute("SELECT revision,payload,approved_at FROM verified_documents WHERE owner_id=%s AND id=%s", (owner, id)).fetchone()
            if old:
                if old["revision"] == rev and old["payload"] == payload:
                    return {"id": id, "revision": rev, "fields": old["payload"], "approved_at": old["approved_at"].isoformat()}
                raise Conflict("Document is already approved. Use a new document for a new version.")
            draft = c.execute("SELECT revision FROM document_drafts WHERE owner_id=%s AND id=%s", (owner, id)).fetchone()
            if draft and draft["revision"] > rev:
                raise Conflict("Draft revision is stale")
            row = c.execute(
                "INSERT INTO verified_documents(owner_id,id,revision,payload) VALUES(%s,%s,%s,%s) RETURNING approved_at",
                (owner, id, rev, pg_json(payload)),
            ).fetchone()
            c.execute("DELETE FROM document_drafts WHERE owner_id=%s AND id=%s", (owner, id))
        return {"id": id, "revision": rev, "fields": payload, "approved_at": row["approved_at"].isoformat()}
    if supabase_configured():
        return cloud("POST", "rpc/approve_document", payload={"p_owner": owner, "p_id": id, "p_revision": rev, "p_payload": payload})
    with db() as c:
        old = c.execute("SELECT * FROM documents WHERE owner=? AND id=?", (owner, id)).fetchone()
        if old:
            if old["revision"] == rev and json.loads(old["payload"]) == payload:
                return dict(id=id, revision=rev, fields=payload, approved_at=old["approved_at"])
            raise Conflict("Document is already approved. Use a new document for a new version.")
        d = c.execute("SELECT revision FROM drafts WHERE owner=? AND id=?", (owner, id)).fetchone()
        if d and d["revision"] > rev:
            raise Conflict("Draft revision is stale")
        t = now()
        c.execute("INSERT INTO documents VALUES(?,?,?,?,?)", (id, owner, rev, json.dumps(payload, ensure_ascii=False), t))
        c.execute("DELETE FROM drafts WHERE owner=? AND id=?", (owner, id))
    return dict(id=id, revision=rev, fields=payload, approved_at=t)


def list_docs(owner):
    if neon_configured():
        with pg() as c:
            rows = c.execute("SELECT id,revision,payload,approved_at FROM verified_documents WHERE owner_id=%s ORDER BY approved_at DESC", (owner,)).fetchall()
        return [dict(id=str(r["id"]), revision=r["revision"], fields=r["payload"], approved_at=r["approved_at"].isoformat()) for r in rows]
    if supabase_configured():
        rows = cloud("GET", "verified_documents", params={"owner": "eq." + owner, "select": "id,revision,payload,approved_at", "order": "approved_at.desc"})
        return [dict(id=r["id"], revision=r["revision"], fields=r["payload"], approved_at=r["approved_at"]) for r in rows]
    with db() as c:
        rows = c.execute("SELECT * FROM documents WHERE owner=? ORDER BY approved_at DESC", (owner,)).fetchall()
    return [dict(id=r["id"], revision=r["revision"], fields=json.loads(r["payload"]), approved_at=r["approved_at"]) for r in rows]


def get_doc(owner, id):
    return next((r for r in list_docs(owner) if r["id"] == id), None)


def get_draft(owner, id):
    if neon_configured():
        with pg() as c:
            row = c.execute("SELECT id,owner_id,revision,stage,payload,updated_at FROM document_drafts WHERE owner_id=%s AND id=%s", (owner, id)).fetchone()
        if not row:
            return None
        return {"id": str(row["id"]), "owner_id": row["owner_id"], "revision": row["revision"], "stage": row["stage"], "payload": row["payload"], "updated_at": row["updated_at"].isoformat()}
    if supabase_configured():
        rows = cloud("GET", "document_drafts", params={"owner": "eq." + owner, "id": "eq." + id})
        return rows[0] if rows else None
    with db() as c:
        row = c.execute("SELECT * FROM drafts WHERE owner=? AND id=?", (owner, id)).fetchone()
    if not row:
        return None
    d = dict(row)
    d["payload"] = json.loads(d["payload"])
    return d


def delete_doc(owner, id):
    if neon_configured():
        with pg() as c:
            c.execute("DELETE FROM verified_documents WHERE owner_id=%s AND id=%s", (owner, id))
        return
    if supabase_configured():
        cloud("DELETE", "verified_documents", params={"owner": "eq." + owner, "id": "eq." + id})
        return
    with db() as c:
        c.execute("DELETE FROM documents WHERE owner=? AND id=?", (owner, id))


def save_embedding(owner, id, embedding, layout):
    if neon_configured():
        with pg() as c:
            c.execute(
                """INSERT INTO document_embeddings(owner_id,document_id,model_version,embedding,layout)
                   VALUES(%s,%s,%s,%s::vector,%s)
                   ON CONFLICT(owner_id,document_id,model_version) DO UPDATE SET
                     embedding=EXCLUDED.embedding,layout=EXCLUDED.layout,created_at=now()""",
                (owner, id, "smart-pattern-1", vector_literal(embedding), pg_json(layout)),
            )
        return
    if supabase_configured():
        return cloud("POST", "document_embeddings", params={"on_conflict": "owner,document_id,model_version"}, payload={"owner": owner, "document_id": id, "model_version": "smart-pattern-1", "embedding": embedding, "layout": layout})


def retrieve_embeddings(owner, embedding):
    if neon_configured():
        with pg() as c:
            rows = c.execute(
                "SELECT layout,similarity FROM retrieve_layouts(%s,%s::vector,%s)",
                (owner, vector_literal(embedding), 4),
            ).fetchall()
        return [{"score": r["similarity"], **r["layout"]} for r in rows if r["similarity"] >= 0.25]
    if not supabase_configured():
        return []
    rows = cloud("POST", "rpc/retrieve_layouts", payload={"p_owner": owner, "p_embedding": embedding, "p_limit": 4})
    return [{"score": r["similarity"], **r["layout"]} for r in rows if r.get("similarity", 0) >= 0.25]
