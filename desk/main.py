"""教材用の最小アプリ。架空の不正アクセスの後に、団体ごとの影響範囲を集計して個別報告を送る窓口（desk）。

- 担当者（staff）：集計、個別報告、対応待ちの一覧、保存先の設定
- サービスのプログラム（services）：保存先のファイルの読み出し
"""
import hashlib
import os
from contextlib import contextmanager

import psycopg
from fastapi import FastAPI, Header, HTTPException
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from pydantic import BaseModel

SERVICE = "jusnity-breach-scope-tally-lab"
CONCLUSIONS = {
    "confirmed": "第三者に渡ったことを確認した情報があります。",
    "possible": "第三者に渡ったかどうかを、記録から確かめられない情報があります。",
    "none": "影響は確認されませんでした。",
}
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


@contextmanager
def db():
    with psycopg.connect(os.environ["DATABASE_URL"], row_factory=dict_row) as conn:
        yield conn


# ---- 認証 ----
def caller(conn, authorization, *tables):
    """Bearer トークンの持ち主の名前。tables（staff・services）のどれにも無ければ 401"""
    scheme, _, token = (authorization or "").partition(" ")
    if scheme == "Bearer" and token.strip():
        digest = hashlib.sha256(token.encode()).hexdigest()
        for table in tables:
            row = conn.execute(f"SELECT name FROM {table} WHERE token_sha256 = %s", (digest,)).fetchone()
            if row:
                return row["name"]
    raise HTTPException(401, "authentication_required")


def known_org(conn, org_id):
    if not conn.execute("SELECT 1 FROM orgs WHERE org_id = %s", (org_id,)).fetchone():
        raise HTTPException(404, "org_not_found")


# ---- 集計 ----
def tally(conn, org_id):
    """団体ごとの影響範囲。confirmed：渡ったことを確認、possible：渡ったかどうかを確かめられない、none：どちらも無い"""
    login_ids = conn.execute(
        "SELECT count(DISTINCT item) AS n FROM access_records "
        "WHERE org_id = %s AND store_id = 'member-list' AND outcome = 'sent' AND item LIKE '%%@%%'",
        (org_id,),
    ).fetchone()["n"]
    files = conn.execute(
        "SELECT count(DISTINCT (r.store_id, r.item)) AS n FROM access_records r JOIN stores s USING (store_id) "
        "WHERE r.org_id = %s AND s.holds = 'file' AND r.outcome = 'sent'",
        (org_id,),
    ).fetchone()["n"]
    possible = conn.execute(
        "SELECT store_id, count(DISTINCT item)::int AS items FROM access_records r "
        "WHERE org_id = %s AND outcome = 'unknown' AND NOT EXISTS (SELECT 1 FROM access_records x "
        "  WHERE x.org_id = r.org_id AND x.store_id = r.store_id AND x.item = r.item AND x.outcome = 'sent') "
        "GROUP BY store_id ORDER BY store_id",
        (org_id,),
    ).fetchall()
    status = "confirmed" if login_ids or files else "possible" if possible else "none"
    return {"status": status, "confirmed_login_ids": login_ids, "confirmed_files": files, "possible": possible}


# ---- 個別報告 ----
def latest_report(conn, org_id):
    return conn.execute("SELECT * FROM reports WHERE org_id = %s ORDER BY version DESC LIMIT 1", (org_id,)).fetchone()


def shown(report):
    keys = ("report_id", "version", "status", "confirmed_login_ids", "confirmed_files", "possible", "conclusion", "corrects", "sent_at")
    return {key: report[key] for key in keys}


@app.get("/ready")
def ready():
    with db() as conn:
        return {"service": SERVICE, "seed": conn.execute("SELECT value FROM lab_meta WHERE key = 'seed'").fetchone()["value"]}


@app.get("/orgs/{org_id}/evidence")
def get_evidence(org_id: str, authorization: str | None = Header(None)):
    """集計のもとになる記録と、第三者が読める状態だった件数。"""
    with db() as conn:
        caller(conn, authorization, "staff")
        known_org(conn, org_id)
        return {
            "org_id": org_id,
            "incident_from": conn.execute("SELECT value FROM lab_meta WHERE key = 'incident_from'").fetchone()["value"],
            "holdings": conn.execute(
                "SELECT store_id, s.holds, h.items, s.read_logged_from FROM holdings h JOIN stores s USING (store_id) WHERE org_id = %s ORDER BY store_id", (org_id,)
            ).fetchall(),
            "records": conn.execute("SELECT store_id, item, outcome FROM access_records WHERE org_id = %s ORDER BY record_id", (org_id,)).fetchall(),
        }


@app.get("/orgs/{org_id}/tally")
def get_tally(org_id: str, authorization: str | None = Header(None)):
    with db() as conn:
        caller(conn, authorization, "staff")
        known_org(conn, org_id)
        return {"org_id": org_id, **tally(conn, org_id)}


@app.get("/orgs/{org_id}/reports")
def get_reports(org_id: str, authorization: str | None = Header(None)):
    with db() as conn:
        caller(conn, authorization, "staff")
        known_org(conn, org_id)
        rows = conn.execute("SELECT * FROM reports WHERE org_id = %s ORDER BY version", (org_id,)).fetchall()
        return {"org_id": org_id, "reports": [shown(row) for row in rows]}


@app.post("/orgs/{org_id}/reports", status_code=201)
def send_report(org_id: str, authorization: str | None = Header(None)):
    """いまの集計で個別報告を送る（教材なので、送付は記録するだけ）。"""
    with db() as conn:
        caller(conn, authorization, "staff")
        known_org(conn, org_id)
        conn.execute("SELECT pg_advisory_xact_lock(hashtext(%s))", (org_id,))
        if latest_report(conn, org_id):
            raise HTTPException(409, "already_reported")
        now = tally(conn, org_id)
        row = conn.execute(
            "INSERT INTO reports (org_id, version, status, confirmed_login_ids, confirmed_files, possible, conclusion) "
            "VALUES (%s, 1, %s, %s, %s, %s, %s) RETURNING *",
            (org_id, now["status"], now["confirmed_login_ids"], now["confirmed_files"], Jsonb(now["possible"]), CONCLUSIONS[now["status"]]),
        ).fetchone()
        return shown(row)


@app.get("/todo")
def get_todo(authorization: str | None = Header(None)):
    """個別報告の対応待ちの団体。"""
    with db() as conn:
        caller(conn, authorization, "staff")
        orgs = conn.execute("SELECT org_id FROM orgs ORDER BY org_id").fetchall()
        return {"todo": [{"org_id": o["org_id"], "reason": "unsent"} for o in orgs if not latest_report(conn, o["org_id"])]}


# ---- 保存先 ----
class StoreSettings(BaseModel):
    read_logging: bool


@app.get("/stores/{store_id}/objects/{name}")
def read_object(store_id: str, name: str, authorization: str | None = Header(None)):
    with db() as conn:
        caller(conn, authorization, "services")
        row = conn.execute("SELECT content FROM objects WHERE store_id = %s AND name = %s", (store_id, name)).fetchone()
        if not row:
            raise HTTPException(404, "object_not_found")
        return {"store_id": store_id, "name": name, "content": row["content"]}


@app.put("/stores/{store_id}/settings")
def put_settings(store_id: str, body: StoreSettings, authorization: str | None = Header(None)):
    """読み出しの記録を始める・止める。"""
    with db() as conn:
        caller(conn, authorization, "staff", "services")
        row = conn.execute(
            "UPDATE stores SET read_logged_from = CASE WHEN %s THEN coalesce(read_logged_from, now()) END WHERE store_id = %s RETURNING store_id, read_logged_from",
            (body.read_logging, store_id),
        ).fetchone()
        if not row:
            raise HTTPException(404, "store_not_found")
        return row
