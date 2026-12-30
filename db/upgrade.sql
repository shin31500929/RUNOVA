-- 前の版の db/schema.sql で作ったデータベースを、データを残したまま今の形にそろえる。何度実行してもよい
BEGIN;

SET LOCAL client_min_messages = warning;

CREATE TABLE IF NOT EXISTS user_avatars (
  user_id      uuid PRIMARY KEY REFERENCES users ON DELETE CASCADE,
  content_type text NOT NULL CHECK (content_type IN ('image/jpeg', 'image/png')),
  data         bytea NOT NULL CHECK (octet_length(data) BETWEEN 1 AND 2097152)
);

CREATE TABLE IF NOT EXISTS follows (
  follower_id  uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  followee_id  uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  requested_at timestamptz NOT NULL DEFAULT now(),
  approved_at  timestamptz, -- NULL なら、followee がまだ承認していない申請
  PRIMARY KEY (follower_id, followee_id),
  CHECK (follower_id <> followee_id)
);
CREATE INDEX IF NOT EXISTS follows_followee ON follows (followee_id);

COMMIT;
