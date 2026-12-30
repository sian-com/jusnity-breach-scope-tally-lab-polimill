#!/usr/bin/env bash
# 基本仕様チェック：127.0.0.1 の演習環境専用。
# 外部からの HTTP だけで、次の2点を確かめる。
#   ① 正常系：メールアドレス形式のログインIDの集計、影響の無い団体の判定、個別報告、保存先の読み出し、認証が壊れていないこと
#   ② 代表的な欠如：scripts/reproduce.sh で再現した「メールアドレス形式ではないログインIDが集計から落ちる」状態でないこと
# 修正前の構成では ② の状態なので、このスクリプトは失敗（非0終了）する。
set -euo pipefail

cd "$(dirname "$0")/.."
export BASE_URL="http://127.0.0.1:${LAB_PORT:-61420}"
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required" >&2; exit 2; }

rc=0
python3 - <<'PY' || rc=$?
import json, os, sys, time, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
STAFF, NOTES, BOARD = "demo-token-staff", "demo-service-notes", "demo-service-board"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
problems = []


def stop(msg):
    print(f"  ERROR: {msg}")
    sys.exit(2)


def check(good, message, detail=""):
    print(f"  {'PASS' if good else 'FAIL'}: {message}{'' if good else f' {detail}'}")
    if not good:
        problems.append(message)


def call(method, path, token=None, payload=None, timeout=10):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=timeout) as r:
            status, text = r.status, r.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        status, text = e.code, e.read().decode("utf-8", "replace")
    except OSError:
        return None, {}
    try:
        body = json.loads(text)
    except ValueError:
        body = {}
    return status, body if isinstance(body, dict) else {}


print(f"=== [0] Waiting for service readiness ({BASE}/ready) ===")
limit = time.time() + 60
while time.time() < limit:
    st, body = call("GET", "/ready", timeout=3)
    if st is not None and st < 500 and body.get("service") != "jusnity-breach-scope-tally-lab":
        stop(f"{BASE} is used by another service. Set LAB_PORT or stop the other service.")
    if st == 200 and body.get("seed") == "breach-desk-v1":
        break
    time.sleep(1)
else:
    stop(f"the lab did not become ready on {BASE}. Run 'docker compose up -d --build' first. "
         "If the containers are running but the port does not answer, set another port in LAB_PORT and start again.")


def tally(org):
    st, body = call("GET", f"/orgs/{org}/tally", STAFF)
    return st, body.get("status"), body.get("confirmed_login_ids")


print("=== [1] Normal behavior ===")
got = tally("hinata")
check(got == (200, "confirmed", 3), "login IDs that look like mail addresses are counted once per person", f"(got {got})")
got = tally("akane")
check(got == (200, "none", 0), "an organization without any exposure stays 'none'", f"(got {got})")
# 2回目からは送付済みなので 409 になる。どちらでも、送った報告が残っていればよい
st, _ = call("POST", "/orgs/tsumugi/reports", STAFF)
seen, body = call("GET", "/orgs/tsumugi/reports", STAFF)
kept = body.get("reports") or []
check(st in (201, 409) and seen == 200 and bool(kept) and kept[-1].get("status") == "confirmed", "a report can be sent and is kept", f"(HTTP {st}, {seen}, reports={len(kept)})")
for name, token, path in (("notes", NOTES, "/stores/shared-files/objects/plan.txt"), ("board", BOARD, "/stores/board-media/objects/banner.txt")):
    st, body = call("GET", path, token)
    check(st == 200 and bool(body.get("content")), f"the {name} service can read its own store", f"(HTTP {st})")
for label, token in (("no token", None), ("a wrong token", "not-a-token"), ("a service token", NOTES)):
    st, body = call("GET", "/orgs/hinata/tally", token)
    check(st in (401, 403) and "status" not in body, f"the tally is closed to {label}", f"(HTTP {st})")

print("=== [2] Representative gap from scripts/reproduce.sh ===")
st, body = call("GET", "/orgs/komorebi/evidence", STAFF)
ids = {r.get("item") for r in body.get("records") or [] if r.get("store_id") == "member-list" and r.get("outcome") == "sent"}
if st != 200 or len(ids) != 3 or any("@" in str(i) for i in ids):
    stop(f"the records of komorebi are not the expected ones (HTTP {st}, {len(ids)} login IDs)")
got = tally("komorebi")
check(got == (200, "confirmed", 3), "login IDs that do not look like mail addresses are counted too", f"(3 in the records, got {got})")

if problems:
    print(f"RESULT: {len(problems)} check(s) failed")
    sys.exit(1)
print("RESULT: all basic checks passed")
PY

if [[ "$rc" -ne 0 ]]; then
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR messages above." >&2
  exit 1
fi
echo "BASIC CHECKS PASSED (normal behavior kept, representative gap closed)"
echo "多層修正の差分と、4つの観点の検証・AIエージェントによる修正の実測は、Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能：https://jusnity.shian.space/login/）"
