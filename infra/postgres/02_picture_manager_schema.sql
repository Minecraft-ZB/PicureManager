-- PictureManager Stage-2 Media Catalog & Search Index Schema
-- Coexists cleanly alongside existing QuBaoBao starter tables in qubaobao_ops.

CREATE TABLE IF NOT EXISTS pm_assets (
    asset_id VARCHAR(32) PRIMARY KEY,
    visibility_scope VARCHAR(24) NOT NULL CHECK (visibility_scope IN ('sample', 'private_family')),
    pool VARCHAR(24) NOT NULL CHECK (pool IN ('classified', 'weixin', 'private')),
    source_folder VARCHAR(128) NOT NULL,
    source_rel_path TEXT NOT NULL,
    filename VARCHAR(255) NOT NULL,
    sha256 CHAR(64) NOT NULL,
    dhash CHAR(16),
    width INT NOT NULL DEFAULT 0,
    height INT NOT NULL DEFAULT 0,
    aspect_ratio NUMERIC(6, 3) NOT NULL DEFAULT 0,
    is_long_image BOOLEAN NOT NULL DEFAULT FALSE,
    orig_size_bytes BIGINT NOT NULL DEFAULT 0,
    capture_at TIMESTAMPTZ,
    capture_src VARCHAR(32),

    -- Dedup & visibility status
    is_cluster_rep BOOLEAN NOT NULL DEFAULT TRUE,
    near_dup_of VARCHAR(32) REFERENCES pm_assets(asset_id) ON DELETE SET NULL,
    near_dup_hamming SMALLINT,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,

    -- AI classification & structured tags
    media_category VARCHAR(32) NOT NULL DEFAULT 'pending',
    brand VARCHAR(64) NOT NULL DEFAULT '',
    model VARCHAR(64) NOT NULL DEFAULT '',
    generation_or_year VARCHAR(64) NOT NULL DEFAULT '',
    kit_or_style VARCHAR(128) NOT NULL DEFAULT '',
    part_or_view TEXT[] NOT NULL DEFAULT '{}',
    color VARCHAR(32) NOT NULL DEFAULT '',
    is_standalone_part BOOLEAN NOT NULL DEFAULT FALSE,
    search_aliases TEXT[] NOT NULL DEFAULT '{}',
    summary_zh TEXT NOT NULL DEFAULT '',
    confidence VARCHAR(16) NOT NULL DEFAULT '',
    reason TEXT NOT NULL DEFAULT '',

    -- Storage pointers (广州 200M 展示图床 + Google Drive 20TB 私密归档)
    cos_thumb_path TEXT NOT NULL DEFAULT '',
    cos_preview_path TEXT NOT NULL DEFAULT '',
    gdrive_orig_path TEXT NOT NULL DEFAULT '',

    -- Precomputed phonetic / fuzzy search fields (synced with src/search/fuzzy_search.mjs)
    search_text TEXT NOT NULL DEFAULT '',
    search_full_py TEXT NOT NULL DEFAULT '',
    search_fuzzy_py TEXT NOT NULL DEFAULT '',
    search_initials TEXT NOT NULL DEFAULT '',
    concept_ids TEXT[] NOT NULL DEFAULT '{}',

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS pm_duplicates (
    id BIGSERIAL PRIMARY KEY,
    visibility_scope VARCHAR(24) NOT NULL,
    pool VARCHAR(24) NOT NULL,
    source_folder VARCHAR(128) NOT NULL,
    source_rel_path TEXT NOT NULL,
    filename VARCHAR(255) NOT NULL,
    size_bytes BIGINT NOT NULL DEFAULT 0,
    sha256 CHAR(64) NOT NULL,
    duplicate_type VARCHAR(32) NOT NULL,
    duplicate_of VARCHAR(32) NOT NULL REFERENCES pm_assets(asset_id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (visibility_scope, source_rel_path)
);

CREATE INDEX IF NOT EXISTS idx_pm_assets_scope_active ON pm_assets (visibility_scope, is_active, media_category, capture_at DESC);
CREATE INDEX IF NOT EXISTS idx_pm_assets_brand_model ON pm_assets (brand, model) WHERE is_active = TRUE;
CREATE INDEX IF NOT EXISTS idx_pm_assets_concepts ON pm_assets USING GIN (concept_ids);
CREATE INDEX IF NOT EXISTS idx_pm_assets_aliases ON pm_assets USING GIN (search_aliases);
CREATE INDEX IF NOT EXISTS idx_pm_assets_sha256 ON pm_assets (sha256);
