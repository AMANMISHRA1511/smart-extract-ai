"""Export opted-in local SQLite verified examples for offline student fine-tuning."""
import argparse,json,sqlite3
p=argparse.ArgumentParser();p.add_argument("db");p.add_argument("output");p.add_argument("--owner",default="local-development");a=p.parse_args()
with sqlite3.connect(a.db) as conn,open(a.output,"w",encoding="utf-8") as out:
    for (payload,) in conn.execute("SELECT payload FROM documents WHERE owner=?",(a.owner,)):
        data=json.loads(payload)
        if not (data.get("_learning") or {}).get("consent") or not data.get("raw_text"):continue
        out.write(json.dumps({"input":data["raw_text"],"output":{k:v for k,v in data.items() if k not in {"raw_text","_learning"}}},ensure_ascii=False)+"\n")
