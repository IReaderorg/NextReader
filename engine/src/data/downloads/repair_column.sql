-- NULL keeps the meaning of every ordinary pending download unchanged.
ALTER TABLE download_pending ADD COLUMN repair_token TEXT
    CHECK(repair_token IS NULL OR
        (length(repair_token)=64 AND repair_token NOT GLOB '*[^0-9a-f]*'));
