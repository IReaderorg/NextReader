-- One local undo slot. An intervening filing setup supersedes the reset.
CREATE TABLE IF NOT EXISTS category_recovery (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    snapshot BLOB NOT NULL CHECK(length(snapshot) BETWEEN 1 AND 16777216),
    revision TEXT NOT NULL CHECK(length(revision)=64)
);
CREATE TRIGGER IF NOT EXISTS categories_supersede_reset AFTER INSERT ON categories
WHEN EXISTS(SELECT 1 FROM category_recovery)
BEGIN
    DELETE FROM category_recovery;
END;
CREATE TRIGGER IF NOT EXISTS category_default_supersedes_reset AFTER INSERT ON default_category
WHEN EXISTS(SELECT 1 FROM category_recovery)
BEGIN
    DELETE FROM category_recovery;
END;
