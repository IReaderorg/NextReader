CREATE TABLE IF NOT EXISTS category_order (
    category_id INTEGER PRIMARY KEY REFERENCES categories(id) ON DELETE CASCADE,
    position INTEGER NOT NULL UNIQUE CHECK(position > 0)
);
CREATE TABLE IF NOT EXISTS category_display (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    show_empty INTEGER NOT NULL CHECK(show_empty IN (0,1))
);
