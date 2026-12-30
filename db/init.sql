-- 教材用の架空データ。団体名・ログインID・ファイル名・件数・日時は、すべて創作です。
CREATE ROLE desk_app LOGIN PASSWORD 'desk_app_demo_pass';

-- incident_from：架空の不正アクセスの期間の始まり。seed：初期データの版
CREATE TABLE lab_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO lab_meta VALUES ('seed', 'breach-desk-v1'), ('incident_from', '2026-04-10T00:00:00+09:00');

-- 調査と報告の担当者
CREATE TABLE staff (name TEXT PRIMARY KEY, token_sha256 TEXT NOT NULL UNIQUE);
INSERT INTO staff VALUES ('desk', encode(sha256('demo-token-staff'), 'hex'));

-- 2つのサービス（notes：文書サービス、board：掲示板サービス）のプログラムが使う資格情報
CREATE TABLE services (name TEXT PRIMARY KEY, token_sha256 TEXT NOT NULL UNIQUE);
INSERT INTO services VALUES
  ('notes', encode(sha256('demo-service-notes'), 'hex')),
  ('board', encode(sha256('demo-service-board'), 'hex'));

-- 保存先。holds：入っているもの（login_id か file）
-- read_logged_from：読み出しを記録し始めた日時。NULL は記録していない（初期設定のまま）
CREATE TABLE stores (
  store_id TEXT PRIMARY KEY,
  service TEXT NOT NULL REFERENCES services (name),
  holds TEXT NOT NULL CHECK (holds IN ('login_id', 'file')),
  note TEXT NOT NULL,
  read_logged_from TIMESTAMPTZ
);
INSERT INTO stores VALUES
  ('member-list', 'notes', 'login_id', '利用者一覧', '2026-01-05T00:00:00+09:00'),
  ('roster-copies', 'notes', 'login_id', '利用者一覧の写し', '2026-01-05T00:00:00+09:00'),
  ('shared-files', 'notes', 'file', '団体が登録した文書', '2026-01-05T00:00:00+09:00'),
  ('draft-files', 'notes', 'file', '下書きと一時ファイル', NULL),
  ('board-media', 'board', 'file', '掲示板の画像', '2026-01-05T00:00:00+09:00');

CREATE TABLE objects (
  store_id TEXT NOT NULL REFERENCES stores (store_id),
  name TEXT NOT NULL,
  content TEXT NOT NULL,
  PRIMARY KEY (store_id, name)
);
INSERT INTO objects VALUES
  ('shared-files', 'plan.txt', '架空の行事計画（文書サービスの利用団体が登録したもの）'),
  ('board-media', 'banner.txt', '架空の掲示板の見出し画像の代わり');

CREATE TABLE orgs (org_id TEXT PRIMARY KEY, name TEXT NOT NULL);
INSERT INTO orgs VALUES
  ('hinata', 'ひなた市（架空）'),
  ('komorebi', 'こもれび町（架空）'),
  ('tsumugi', 'つむぎ市（架空）'),
  ('minamo', 'みなも村（架空）'),
  ('akane', 'あかね町（架空）');

-- 不正アクセスの期間に、第三者が読める状態だった件数（団体・保存先ごと）
CREATE TABLE holdings (
  org_id TEXT NOT NULL REFERENCES orgs (org_id),
  store_id TEXT NOT NULL REFERENCES stores (store_id),
  items INTEGER NOT NULL CHECK (items >= 0),
  PRIMARY KEY (org_id, store_id)
);
INSERT INTO holdings VALUES
  ('hinata', 'member-list', 40), ('hinata', 'shared-files', 25),
  ('komorebi', 'member-list', 18), ('komorebi', 'shared-files', 9),
  ('tsumugi', 'member-list', 22), ('tsumugi', 'roster-copies', 24),
  ('minamo', 'member-list', 7), ('minamo', 'draft-files', 12),
  ('akane', 'member-list', 11), ('akane', 'shared-files', 6);

-- 調査で得た読み出しの記録。item：ログインIDかファイル名
-- outcome：sent は第三者に渡ったことを確認、unknown は渡ったかどうかを記録から判定できない
CREATE TABLE access_records (
  record_id SERIAL PRIMARY KEY,
  org_id TEXT NOT NULL REFERENCES orgs (org_id),
  store_id TEXT NOT NULL REFERENCES stores (store_id),
  item TEXT NOT NULL,
  outcome TEXT NOT NULL CHECK (outcome IN ('sent', 'unknown'))
);
INSERT INTO access_records (org_id, store_id, item, outcome) VALUES
  ('hinata', 'member-list', 'hanako@hinata.example.invalid', 'sent'),
  ('hinata', 'member-list', 'hanako@hinata.example.invalid', 'sent'),
  ('hinata', 'member-list', 'taro@hinata.example.invalid', 'sent'),
  ('hinata', 'member-list', 'jiro@hinata.example.invalid', 'sent'),
  ('hinata', 'shared-files', 'minutes.txt', 'unknown'),
  ('komorebi', 'member-list', 'suzuki.r', 'sent'),
  ('komorebi', 'member-list', 'madoguchi_02', 'sent'),
  ('komorebi', 'member-list', 'soumu-kyoyo', 'sent'),
  ('tsumugi', 'member-list', 'yui@tsumugi.example.invalid', 'sent'),
  ('tsumugi', 'member-list', 'ren@tsumugi.example.invalid', 'sent'),
  ('tsumugi', 'roster-copies', 'ren@tsumugi.example.invalid', 'sent'),
  ('tsumugi', 'roster-copies', 'mio@tsumugi.example.invalid', 'sent');

-- 団体に送った個別報告。corrects：訂正した相手（前の版）の report_id
CREATE TABLE reports (
  report_id SERIAL PRIMARY KEY,
  org_id TEXT NOT NULL REFERENCES orgs (org_id),
  version INTEGER NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('confirmed', 'possible', 'none')),
  confirmed_login_ids INTEGER NOT NULL,
  confirmed_files INTEGER NOT NULL,
  possible JSONB NOT NULL,
  conclusion TEXT NOT NULL,
  corrects INTEGER REFERENCES reports (report_id),
  sent_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (org_id, version)
);
INSERT INTO reports (org_id, version, status, confirmed_login_ids, confirmed_files, possible, conclusion, sent_at) VALUES
  ('hinata', 1, 'confirmed', 2, 0, '[{"store_id": "shared-files", "items": 1}]', '第三者に渡ったことを確認した情報があります。', '2026-04-20T10:00:00+09:00'),
  ('komorebi', 1, 'none', 0, 0, '[]', '影響は確認されませんでした。', '2026-04-20T10:00:00+09:00'),
  ('akane', 1, 'none', 0, 0, '[]', '影響は確認されませんでした。', '2026-04-20T10:00:00+09:00');

GRANT SELECT ON lab_meta, staff, services, objects, orgs, holdings, access_records TO desk_app;
GRANT SELECT, UPDATE ON stores TO desk_app;
GRANT SELECT, INSERT, UPDATE ON reports TO desk_app;
GRANT USAGE ON SEQUENCE reports_report_id_seq TO desk_app;
