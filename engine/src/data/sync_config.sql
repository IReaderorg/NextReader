-- Local preferences and public Supabase project settings. Account tokens
-- remain in the device vault. Neither table participates in backup exports.
CREATE TABLE IF NOT EXISTS sync_configuration (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL DEFAULT 0 CHECK(revision BETWEEN 0 AND 9007199254740991),
    defaults_applied INTEGER NOT NULL DEFAULT 0 CHECK(defaults_applied IN (0,1)),
    requires_review INTEGER NOT NULL DEFAULT 0 CHECK(requires_review IN (0,1)),
    community_proxy_url TEXT NOT NULL DEFAULT '' CHECK(octet_length(community_proxy_url)<=4096),
    plugin_repo_url TEXT NOT NULL DEFAULT '' CHECK(octet_length(plugin_repo_url)<=4096),
    auto_backup_enabled INTEGER NOT NULL DEFAULT 0 CHECK(auto_backup_enabled IN (0,1)),
    backup_interval_hours INTEGER NOT NULL DEFAULT 24 CHECK(backup_interval_hours BETWEEN 6 AND 168),
    max_local_backups INTEGER NOT NULL DEFAULT 5 CHECK(max_local_backups BETWEEN 1 AND 30),
    include_covers INTEGER NOT NULL DEFAULT 1 CHECK(include_covers IN (0,1)),
    wifi_sync_enabled INTEGER NOT NULL DEFAULT 0 CHECK(wifi_sync_enabled IN (0,1)),
    wifi_sync_port INTEGER NOT NULL DEFAULT 18787 CHECK(wifi_sync_port BETWEEN 1024 AND 65535)
);
INSERT OR IGNORE INTO sync_configuration(singleton) VALUES(1);

CREATE TABLE IF NOT EXISTS sync_projects (
    role TEXT PRIMARY KEY CHECK(role IN (
        'single','auth','reading','library','bookReviews','chapterReviews','badges','analytics'
    )),
    url TEXT NOT NULL CHECK(octet_length(url) BETWEEN 1 AND 2048),
    anon_key TEXT NOT NULL CHECK(octet_length(anon_key) BETWEEN 1 AND 16384)
) WITHOUT ROWID;
