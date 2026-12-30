-- 前の版の db/schema.sql で作ったデータベースを、データを残したまま今の形にそろえる。何度実行してもよい
BEGIN;

SET LOCAL client_min_messages = warning;

CREATE TABLE IF NOT EXISTS user_avatars (
  user_id      uuid PRIMARY KEY REFERENCES users ON DELETE CASCADE,
  content_type text NOT NULL CHECK (content_type IN ('image/jpeg', 'image/png')),
  data         bytea NOT NULL CHECK (octet_length(data) BETWEEN 1 AND 2097152)
);

COMMIT;
