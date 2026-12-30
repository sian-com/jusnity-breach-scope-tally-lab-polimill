#!/usr/bin/env bash
# 架空の団体・記録・保存先に対する正常な要求だけで、4つの観点の欠如が現れることを確かめる（127.0.0.1 の演習環境専用）。
# 侵入の手口・認証情報の窃取・暗号化の解除は再現しない。使うのは、初期データにある担当者とサービスの資格情報だけ。
# 終了コード：0＝4つとも起きた、1＝1つ以上起きなかった、2＝判定できない（起動していない、初期状態でない など）
set -euo pipefail

cd "$(dirname "$0")/.."
export BASE_URL="http://127.0.0.1:${LAB_PORT:-61420}"
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required" >&2; exit 2; }

python3 - <<'PY'
import json, os, sys, time, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
STAFF, BOARD = "demo-token-staff", "demo-service-board"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def stop(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(2)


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


def view(path):
    """担当者として読む。読めなければ判定しない。"""
    st, body = call("GET", path, STAFF)
    if st != 200:
        stop(f"GET {path} could not be read as the staff (HTTP {st})")
    return body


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

history = view("/orgs/hinata/reports").get("reports") or []
if [r.get("version") for r in history] != [1]:
    stop("the lab is not in its initial state (the reports to hinata have changed). "
         "Run 'docker compose down -v' and 'docker compose up -d --build', then try again.")

seen, missing = [], []


def judge(layer, happened, message):
    (seen if happened else missing).append(layer)
    print(f"{'REPRODUCED' if happened else 'NOT REPRODUCED'} Layer {layer}: {message}")


def recorded_ids(org):
    """もとの記録で、第三者に渡ったことを確認したログインID（重複を除く）"""
    evidence = view(f"/orgs/{org}/evidence")
    kinds = {h["store_id"]: h["holds"] for h in evidence["holdings"]}
    return {r["item"] for r in evidence["records"] if r["outcome"] == "sent" and kinds.get(r["store_id"]) == "login_id"}


print("=== [1] Tally: login IDs that do not look like mail addresses, and copies of the member list ===")
ids, komorebi = recorded_ids("komorebi"), view("/orgs/komorebi/tally")
copies, tsumugi = recorded_ids("tsumugi"), view("/orgs/tsumugi/tally")
judge(1, len(ids) == 3 and komorebi["confirmed_login_ids"] == 0 and komorebi["status"] == "none" and tsumugi["confirmed_login_ids"] < len(copies),
      f"komorebi: {len(ids)} login IDs in the records, {komorebi['confirmed_login_ids']} in the tally (status={komorebi['status']}); "
      f"tsumugi: {len(copies)} with the copies, {tsumugi['confirmed_login_ids']} in the tally")

print("=== [2] Judgement: a store that did not record reads ===")
evidence, minamo = view("/orgs/minamo/evidence"), view("/orgs/minamo/tally")
blind = {h["store_id"]: h["items"] for h in evidence["holdings"] if h["read_logged_from"] is None and h["items"]}
judge(2, blind == {"draft-files": 12} and not evidence["records"] and minamo["status"] == "none",
      f"minamo: {blind} were readable without any read log, and the tally says status={minamo['status']}, possible={minamo['possible']}")

print("=== [3] Reports: a report that no longer matches the tally ===")
last, now = history[-1], view("/orgs/hinata/tally")
listed = [t for t in view("/todo")["todo"] if t["org_id"] == "hinata"]
differs = last["confirmed_login_ids"] != now["confirmed_login_ids"]
# 一覧に挙がっていれば直っている。挙がっていないときだけ、訂正を送れるかどうかを1回試す
st = call("POST", "/orgs/hinata/reports", STAFF)[0] if differs and not listed else None
judge(3, differs and not listed and st == 409,
      f"hinata: reported {last['confirmed_login_ids']}, tally {now['confirmed_login_ids']}, listed in /todo={bool(listed)}, sending a correction -> HTTP {st}")

print("=== [4] Separation: the credential of the board service, one read and one setting ===")
read, body = call("GET", "/stores/shared-files/objects/plan.txt", BOARD)
# すでに記録している保存先に〈記録する〉を送るので、状態は変わらない
change, _ = call("PUT", "/stores/shared-files/settings", BOARD, {"read_logging": True})
judge(4, read == 200 and bool(body.get("content")) and change == 200,
      f"the board credential read a file of the notes service (HTTP {read}) and could change its log setting (HTTP {change})")

if missing:
    print(f"RESULT: {len(missing)} of 4 gaps did not occur (layers {missing})")
    sys.exit(1)
print("ALL 4 DEFENSE GAPS REPRODUCED")
PY
