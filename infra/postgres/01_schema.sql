-- QuBaoBao Ops Starter Schema (Shop, Inquiries, Orders, Media Assets, WeCom Logs)
CREATE TABLE IF NOT EXISTS customers (
    id BIGSERIAL PRIMARY KEY,
    platform VARCHAR(32) NOT NULL,
    external_id VARCHAR(128) NOT NULL,
    nickname VARCHAR(128),
    tags TEXT[] DEFAULT '{}',
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (platform, external_id)
);

CREATE TABLE IF NOT EXISTS inquiries (
    id BIGSERIAL PRIMARY KEY,
    customer_id BIGINT REFERENCES customers(id) ON DELETE SET NULL,
    channel VARCHAR(32) NOT NULL,
    raw_message TEXT NOT NULL,
    summary TEXT,
    agy_suggested_reply TEXT,
    status VARCHAR(32) NOT NULL DEFAULT 'open',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS orders (
    id BIGSERIAL PRIMARY KEY,
    customer_id BIGINT REFERENCES customers(id) ON DELETE SET NULL,
    platform VARCHAR(32) NOT NULL,
    platform_order_no VARCHAR(128) UNIQUE,
    product_summary TEXT NOT NULL,
    amount_cny NUMERIC(12, 2),
    status VARCHAR(32) NOT NULL DEFAULT 'pending',
    tracking_company VARCHAR(64),
    tracking_no VARCHAR(128),
    shipping_notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS media_assets (
    id BIGSERIAL PRIMARY KEY,
    title VARCHAR(200) NOT NULL,
    asset_type VARCHAR(16) NOT NULL,
    category VARCHAR(64),
    tx_cos_path TEXT,
    gdrive_path TEXT,
    file_size_bytes BIGINT,
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS notifications (
    id BIGSERIAL PRIMARY KEY,
    channel VARCHAR(32) NOT NULL,
    direction VARCHAR(16) NOT NULL DEFAULT 'outbound',
    msg_type VARCHAR(32) NOT NULL,
    summary TEXT,
    payload_json JSONB,
    status VARCHAR(32) NOT NULL DEFAULT 'queued',
    error_text TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_inquiries_status ON inquiries(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_status ON orders(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_notifications_created ON notifications(created_at DESC);
