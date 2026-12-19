-- Anonymous speech profiles are device settings. They never authorize playback.
CREATE TABLE IF NOT EXISTS speech_profiles (
    id TEXT NOT NULL UNIQUE CHECK(length(id) BETWEEN 1 AND 128),
    name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 128),
    kind TEXT NOT NULL CHECK(kind IN ('coqui','piper','openai','gradio')),
    address TEXT NOT NULL CHECK(length(address) BETWEEN 1 AND 512),
    speaker TEXT NOT NULL CHECK(length(speaker)<=96),
    language TEXT NOT NULL CHECK(length(language)<=96),
    model TEXT NOT NULL CHECK(length(model)<=96),
    speed REAL NOT NULL CHECK(speed BETWEEN 0.25 AND 4.0),
    api_name TEXT NOT NULL CHECK(length(api_name)<=128),
    parameters TEXT NOT NULL CHECK(length(parameters)<=6144),
    output_index INTEGER NOT NULL CHECK(output_index BETWEEN 0 AND 31),
    legacy INTEGER NOT NULL CHECK(legacy IN (0,1))
) STRICT;

CREATE TABLE IF NOT EXISTS speech_profile_settings (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL DEFAULT 0 CHECK(revision BETWEEN 0 AND 9007199254740991),
    selected TEXT CHECK(length(selected) BETWEEN 1 AND 128)
) STRICT;

-- The OS can provide a selection before providing its profiles. A join
-- resolves it only after the referenced, validated profile actually exists.
INSERT INTO speech_profile_settings(singleton) VALUES(1) ON CONFLICT(singleton) DO NOTHING;
CREATE TRIGGER IF NOT EXISTS speech_profile_clear_selection AFTER DELETE ON speech_profiles
BEGIN
    UPDATE speech_profile_settings SET selected=NULL WHERE selected=OLD.id;
END;
