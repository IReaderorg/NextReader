-- The device keystore owns the key. SQLite only holds its opaque slot and a
-- proof that prevents accidental rotation if the keystore becomes unavailable.
CREATE TABLE IF NOT EXISTS device_vault (
    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
    slot TEXT NOT NULL CHECK(length(slot) = 32),
    proof BLOB
);
