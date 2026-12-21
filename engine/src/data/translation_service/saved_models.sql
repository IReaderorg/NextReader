-- Device-local, one remembered model for each supported provider. Authorization
-- and custom prompts never accompany the model when switching providers.
CREATE TABLE IF NOT EXISTS translation_model_choices (
    provider TEXT PRIMARY KEY CHECK(provider IN (
        'openAiCompatible','ollama','openAi','openRouter','deepSeek','nvidia','claude','gemini'
    )),
    endpoint TEXT NOT NULL CHECK(octet_length(endpoint) BETWEEN 1 AND 1536),
    model TEXT NOT NULL CHECK(octet_length(model) BETWEEN 1 AND 384)
) WITHOUT ROWID;
INSERT OR IGNORE INTO translation_model_choices(provider,endpoint,model)
SELECT provider,endpoint,model FROM reading_server WHERE model <> '';
