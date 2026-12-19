-- Device credentials are deliberately excluded from library exports.
-- A NULL payload records an explicit sign-out, distinct from a new account.
CREATE TABLE IF NOT EXISTS cloud_credentials (
    key TEXT PRIMARY KEY NOT NULL CHECK (key IN ('storage.googleDriveTokens.v1', 'community.supabaseSession.v1')),
    sealed BLOB CHECK (sealed IS NULL OR (typeof(sealed)='blob' AND length(sealed) BETWEEN 1 AND 131072))
) WITHOUT ROWID;
PRAGMA user_version=10;
