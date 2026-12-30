-- RUNOVA MVP schema (PostgreSQL + PostGIS)
BEGIN;

CREATE EXTENSION IF NOT EXISTS postgis;

-- ---------- ユーザーと認証 ----------

CREATE TABLE users (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  display_name          text NOT NULL CHECK (char_length(display_name) BETWEEN 1 AND 50),
  avatar_key            text, -- 画像を変えるたびに変わる値。画像がなければ NULL
  default_target_pace_s integer CHECK (default_target_pace_s BETWEEN 120 AND 1800), -- 秒/km
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now()
);

-- プロフィール画像。変更したら db/upgrade.sql もそろえること
CREATE TABLE user_avatars (
  user_id      uuid PRIMARY KEY REFERENCES users ON DELETE CASCADE,
  content_type text NOT NULL CHECK (content_type IN ('image/jpeg', 'image/png')),
  data         bytea NOT NULL CHECK (octet_length(data) BETWEEN 1 AND 2097152)
);

-- フォロー。承認されると、follower のタイムラインに followee の走行が載る。変更したら db/upgrade.sql もそろえること
CREATE TABLE follows (
  follower_id  uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  followee_id  uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  requested_at timestamptz NOT NULL DEFAULT now(),
  approved_at  timestamptz, -- NULL なら、followee がまだ承認していない申請
  PRIMARY KEY (follower_id, followee_id),
  CHECK (follower_id <> followee_id)
);
CREATE INDEX follows_followee ON follows (followee_id);

CREATE TABLE auth_identities (
  provider   text NOT NULL CHECK (provider IN ('google', 'apple')),
  subject    text NOT NULL, -- 認証元が発行する不変のID
  user_id    uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (provider, subject),
  UNIQUE (user_id, provider)
);

-- 端末ごとのログイン状態。トークンは SHA-256 のハッシュだけを保存する
CREATE TABLE auth_sessions (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id               uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  refresh_hash          bytea NOT NULL UNIQUE CHECK (octet_length(refresh_hash) = 32),
  previous_refresh_hash bytea UNIQUE CHECK (octet_length(previous_refresh_hash) = 32), -- 再利用の検知用
  rotated_at            timestamptz NOT NULL DEFAULT now(),
  expires_at            timestamptz NOT NULL,
  created_at            timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX auth_sessions_user ON auth_sessions (user_id);

-- 同意の履歴。revoked_at が NULL の行が有効な同意
CREATE TABLE heart_rate_consents (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id        uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  policy_version text NOT NULL,
  granted_at     timestamptz NOT NULL DEFAULT now(),
  revoked_at     timestamptz CHECK (revoked_at >= granted_at),
  superseded     boolean NOT NULL DEFAULT false, -- true なら撤回ではなく、新しい版への同意で終わった
  CHECK (NOT superseded OR revoked_at IS NOT NULL)
);
CREATE UNIQUE INDEX heart_rate_consents_active
  ON heart_rate_consents (user_id) WHERE revoked_at IS NULL;

-- ---------- 走行記録 ----------

CREATE TABLE runs (
  id              uuid PRIMARY KEY, -- 走行ID。端末が発行する
  user_id         uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  revision        integer NOT NULL CHECK (revision >= 1), -- 端末で再統合するたびに増やす
  primary_device  text NOT NULL CHECK (primary_device IN ('iphone', 'watch')),
  started_at      timestamptz NOT NULL,
  ended_at        timestamptz NOT NULL,
  time_zone       text NOT NULL, -- 例: Asia/Tokyo
  local_date      date NOT NULL GENERATED ALWAYS AS ((started_at AT TIME ZONE time_zone)::date) STORED,
  distance_m      double precision NOT NULL CHECK (distance_m >= 0),
  moving_ms       integer NOT NULL CHECK (moving_ms >= 0), -- 一時停止を除く
  avg_pace_s      double precision GENERATED ALWAYS AS (moving_ms / NULLIF(distance_m, 0)) STORED, -- 秒/km
  goal_type       text NOT NULL CHECK (goal_type IN ('distance', 'duration')),
  goal_distance_m double precision CHECK (goal_distance_m > 0),
  goal_duration_s integer CHECK (goal_duration_s > 0),
  target_pace_s   integer NOT NULL CHECK (target_pace_s BETWEEN 120 AND 1800), -- 秒/km
  end_reason      text NOT NULL CHECK (end_reason IN ('goal_reached', 'ended_early')),
  gps_deleted_at  timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CHECK (ended_at >= started_at),
  CHECK (
    (goal_type = 'distance' AND goal_distance_m IS NOT NULL AND goal_duration_s IS NULL) OR
    (goal_type = 'duration' AND goal_duration_s IS NOT NULL AND goal_distance_m IS NULL)
  )
);
CREATE INDEX runs_user_started ON runs (user_id, started_at DESC, id DESC);
CREATE INDEX runs_user_local_date ON runs (user_id, local_date);

CREATE TABLE run_splits (
  run_id     uuid NOT NULL REFERENCES runs ON DELETE CASCADE,
  split_no   integer NOT NULL CHECK (split_no >= 1),
  distance_m double precision NOT NULL CHECK (distance_m > 0),
  moving_ms  integer NOT NULL CHECK (moving_ms > 0),
  is_valid   boolean NOT NULL DEFAULT true, -- false ならスコア計算に使わない
  PRIMARY KEY (run_id, split_no)
);

CREATE TABLE run_scores (
  run_id          uuid PRIMARY KEY REFERENCES runs ON DELETE CASCADE,
  formula_version integer NOT NULL CHECK (formula_version >= 1),
  pace_points     numeric(5,2) NOT NULL CHECK (pace_points BETWEEN 0 AND 70),
  stability_points numeric(5,2) CHECK (stability_points BETWEEN 0 AND 20), -- NULL は対象外
  goal_points     numeric(5,2) NOT NULL CHECK (goal_points BETWEEN 0 AND 10),
  total           smallint NOT NULL CHECK (total BETWEEN 0 AND 100),
  computed_at     timestamptz NOT NULL DEFAULT now(),
  -- 内訳は小数2桁に丸めるため、合計との差に余裕を持たせる
  CHECK (abs(total - CASE
    WHEN stability_points IS NULL THEN (pace_points + goal_points) * 100 / 80
    ELSE pace_points + stability_points + goal_points
  END) <= 0.52)
);

-- ---------- 時系列データ ----------

-- 一時停止、または取得元の切り替わりごとに1行
CREATE TABLE gps_segments (
  run_id        uuid NOT NULL REFERENCES runs ON DELETE CASCADE,
  segment_no    integer NOT NULL CHECK (segment_no >= 1),
  source_device text NOT NULL CHECK (source_device IN ('iphone', 'watch')),
  is_filled     boolean NOT NULL DEFAULT false, -- 副端末で補った区間
  path          geometry(LineStringZM, 4326) NOT NULL, -- Z: 高度(m), M: 開始からの経過秒
  accuracy_m    real[] NOT NULL, -- 各点の水平精度
  PRIMARY KEY (run_id, segment_no),
  CHECK (ST_NPoints(path) = cardinality(accuracy_m)),
  CHECK (ST_IsValidTrajectory(path)) -- 時刻が単調に増えること
);

CREATE TABLE cadence_series (
  run_id     uuid PRIMARY KEY REFERENCES runs ON DELETE CASCADE,
  elapsed_ms integer[] NOT NULL,
  spm        real[] NOT NULL, -- 歩/分
  CHECK (cardinality(elapsed_ms) = cardinality(spm))
);

-- 平均値も健康情報なので runs には置かず、この表だけに置く
CREATE TABLE heart_rate_series (
  run_id     uuid PRIMARY KEY REFERENCES runs ON DELETE CASCADE,
  elapsed_ms integer[] NOT NULL,
  bpm        smallint[] NOT NULL,
  avg_bpm    smallint NOT NULL CHECK (avg_bpm BETWEEN 20 AND 250),
  max_bpm    smallint NOT NULL CHECK (max_bpm BETWEEN 20 AND 250),
  CHECK (cardinality(elapsed_ms) = cardinality(bpm))
);

-- 削除した走行が端末からの再送で復活するのを防ぐ
CREATE TABLE deleted_runs (
  run_id     uuid PRIMARY KEY,
  user_id    uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  deleted_at timestamptz NOT NULL DEFAULT now()
);

-- ---------- トリガー ----------

CREATE FUNCTION set_updated_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END $$;
CREATE TRIGGER users_updated_at BEFORE UPDATE ON users
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER runs_updated_at BEFORE UPDATE ON runs
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- 走行の削除を記録する。アカウント削除時は users の行がもう無いので残さない
CREATE FUNCTION remember_deleted_run() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO deleted_runs (run_id, user_id)
  SELECT OLD.id, u.id FROM users u WHERE u.id = OLD.user_id
  ON CONFLICT DO NOTHING;
  RETURN NULL;
END $$;
CREATE TRIGGER runs_remember_deleted AFTER DELETE ON runs
  FOR EACH ROW EXECUTE FUNCTION remember_deleted_run();

-- AFTER で確認し、同時に進んだ削除の結果も見えるようにする
CREATE FUNCTION reject_deleted_run() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM deleted_runs WHERE run_id = NEW.id) THEN
    RAISE EXCEPTION 'run % was deleted', NEW.id USING ERRCODE = 'RN001';
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER runs_reject_deleted AFTER INSERT ON runs
  FOR EACH ROW EXECUTE FUNCTION reject_deleted_run();

-- gps_deleted_at を入れると GPS ログを消し、以後の再送も拒否する
CREATE FUNCTION purge_gps() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  DELETE FROM gps_segments WHERE run_id = NEW.id;
  RETURN NULL;
END $$;
CREATE TRIGGER runs_purge_gps AFTER UPDATE OF gps_deleted_at ON runs
  FOR EACH ROW WHEN (NEW.gps_deleted_at IS NOT NULL) EXECUTE FUNCTION purge_gps();

CREATE FUNCTION reject_deleted_gps() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE deleted timestamptz;
BEGIN
  SELECT gps_deleted_at INTO deleted FROM runs WHERE id = NEW.run_id FOR SHARE;
  IF deleted IS NOT NULL THEN
    RAISE EXCEPTION 'gps of run % was deleted', NEW.run_id USING ERRCODE = 'RN002';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER gps_segments_reject_deleted BEFORE INSERT OR UPDATE ON gps_segments
  FOR EACH ROW EXECUTE FUNCTION reject_deleted_gps();

-- 有効な同意がなければ心拍数を保存させない
CREATE FUNCTION require_heart_rate_consent() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM 1
    FROM heart_rate_consents c JOIN runs r ON r.user_id = c.user_id
   WHERE r.id = NEW.run_id AND c.revoked_at IS NULL
     FOR SHARE OF c;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'no heart rate consent for run %', NEW.run_id USING ERRCODE = 'RN003';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER heart_rate_require_consent BEFORE INSERT OR UPDATE ON heart_rate_series
  FOR EACH ROW EXECUTE FUNCTION require_heart_rate_consent();

-- 同意を撤回すると、保存済みの心拍数をすべて消す。新しい版に同意し直したときは残す
CREATE FUNCTION purge_heart_rate() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  DELETE FROM heart_rate_series h USING runs r
   WHERE r.id = h.run_id AND r.user_id = NEW.user_id;
  RETURN NULL;
END $$;
CREATE TRIGGER consents_purge_heart_rate AFTER UPDATE OF revoked_at ON heart_rate_consents
  FOR EACH ROW WHEN (OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL AND NOT NEW.superseded)
  EXECUTE FUNCTION purge_heart_rate();

COMMIT;
