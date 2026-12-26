-- Retain just the numeric limits for an already remembered provider.
-- A future switch must not pick up a prompt, key or the previous model's limits.
ALTER TABLE translation_model_choices ADD COLUMN context_tokens INTEGER
    CHECK(context_tokens IS NULL OR context_tokens=0 OR context_tokens BETWEEN 2048 AND 131072);
ALTER TABLE translation_model_choices ADD COLUMN paragraphs INTEGER
    CHECK(paragraphs IS NULL OR paragraphs BETWEEN 0 AND 32);

-- The active server is the only pre-upgrade choice with known tuning.
-- Invalid optional settings should not prevent opening a library.
WITH active AS (
    SELECT provider, endpoint, model, CASE
        WHEN octet_length(tuning)<=4096 AND json_valid(tuning) THEN tuning
        ELSE NULL END AS limits
    FROM reading_server
), saved AS (
    SELECT provider, endpoint, model,
           json_extract(limits, '$.contextTokens') AS tokens,
           json_extract(limits, '$.paragraphs') AS amount
      FROM active
)
UPDATE translation_model_choices AS target
   SET context_tokens=s.tokens, paragraphs=s.amount
  FROM saved s
 WHERE s.provider=target.provider AND s.endpoint=target.endpoint AND s.model=target.model
   AND typeof(s.tokens)='integer' AND (s.tokens=0 OR s.tokens BETWEEN 2048 AND 131072)
   AND typeof(s.amount)='integer' AND s.amount BETWEEN 0 AND 32;
