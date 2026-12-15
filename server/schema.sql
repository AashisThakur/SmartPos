-- =============================================================================
-- Marwar POS — PostgreSQL schema (server side of SYNC_CONTRACT.md v1)
--
-- All objects live in the dedicated schema "pos" so that `seed.py --reset`
-- can drop/recreate them without touching anything else in the database.
-- The application connects as a superuser for convenience in dev but every
-- request transaction runs `SET LOCAL ROLE marwar_app` + sets app.client_id,
-- so row-level security is always enforced for API traffic.
--
-- Conventions: uuid ids, bigint paise, integer basis points, timestamptz.
-- Server-only columns: server_updated_at / server_received_at, clients.enroll_key,
-- audit_log.created_at_raw, sync_receipts.
-- =============================================================================

SET search_path TO pos, public;

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;

-- Application role (cluster-wide; created once, never dropped by the seed).
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'marwar_app') THEN
        CREATE ROLE marwar_app NOLOGIN NOSUPERUSER NOINHERIT NOBYPASSRLS;
    END IF;
    -- Hosted Postgres (Neon, Supabase, ...) connects as a non-superuser with CREATEROLE.
    -- On PostgreSQL 16+ the creator of a role is a member with ADMIN but without SET,
    -- so SET ROLE marwar_app fails until SET is granted explicitly.
    IF current_setting('server_version_num')::int >= 160000 THEN
        IF NOT pg_has_role(current_user, 'marwar_app', 'SET') THEN
            EXECUTE format('GRANT marwar_app TO %I WITH SET TRUE, INHERIT FALSE', current_user);
        END IF;
    ELSIF NOT pg_has_role(current_user, 'marwar_app', 'MEMBER') THEN
        EXECUTE format('GRANT marwar_app TO %I', current_user);
    END IF;
END$$;

-- Tenant of the current transaction (NULL when unset => RLS hides everything).
CREATE FUNCTION current_client() RETURNS uuid
LANGUAGE sql STABLE AS $$
    SELECT nullif(current_setting('app.client_id', true), '')::uuid
$$;

-- Guard used by insert-only tables.
CREATE FUNCTION forbid_mutation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'table "%" is insert-only: % is not allowed', TG_TABLE_NAME, TG_OP
        USING ERRCODE = 'integrity_constraint_violation';
END$$;

-- ---------------------------------------------------------------------------
-- Tenants & master data
-- ---------------------------------------------------------------------------
CREATE TABLE clients (
    id                uuid PRIMARY KEY,
    name              text NOT NULL,
    code              text NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9_-]{2,32}$'),
    enroll_key        text NOT NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE outlets (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    name              text NOT NULL,
    address           text,
    gstin             text CHECK (gstin IS NULL OR gstin = '' OR gstin ~ '^[0-9A-Z]{15}$'),
    fssai             text DEFAULT '' CHECK (fssai IS NULL OR fssai = '' OR fssai ~ '^[0-9]{14}$'),
    phone             text,
    bill_prefix       text NOT NULL DEFAULT 'INV' CHECK (bill_prefix <> ''),
    gst_rate_bp       integer NOT NULL DEFAULT 500 CHECK (gst_rate_bp BETWEEN 0 AND 10000),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id)
);

CREATE TABLE users (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid,
    name              text NOT NULL CHECK (name <> ''),
    role              text NOT NULL CHECK (role IN ('owner', 'manager', 'cashier', 'captain')),
    pin_hash          text NOT NULL CHECK (pin_hash ~ '^[0-9a-f]{64}$'),
    active            boolean NOT NULL DEFAULT true,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id)
);

CREATE TABLE devices (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid NOT NULL,
    name              text NOT NULL,
    platform          text,
    last_seen_at      timestamptz,
    created_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id)
);

CREATE TABLE restaurant_tables (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid NOT NULL,
    name              text NOT NULL,
    area              text,
    seats             integer NOT NULL DEFAULT 4 CHECK (seats >= 0),
    sort_order        integer NOT NULL DEFAULT 0,
    active            boolean NOT NULL DEFAULT true,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id)
);

CREATE TABLE categories (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    name              text NOT NULL,
    name_hi           text,
    color             text CHECK (color IS NULL OR color ~ '^#[0-9A-Fa-f]{6}$'),
    sort_order        integer NOT NULL DEFAULT 0,
    active            boolean NOT NULL DEFAULT true,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id)
);

CREATE TABLE items (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    category_id       uuid NOT NULL,
    name              text NOT NULL,
    name_hi           text,
    price_paise       bigint NOT NULL CHECK (price_paise >= 0),
    tax_rate_bp       integer NOT NULL DEFAULT 500 CHECK (tax_rate_bp BETWEEN 0 AND 10000),
    is_veg            boolean NOT NULL DEFAULT true,
    active            boolean NOT NULL DEFAULT true,
    sort_order        integer NOT NULL DEFAULT 0,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, category_id) REFERENCES categories(client_id, id)
);

CREATE TABLE item_price_history (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    item_id            uuid NOT NULL,
    old_price_paise    bigint NOT NULL CHECK (old_price_paise >= 0),
    new_price_paise    bigint NOT NULL CHECK (new_price_paise >= 0),
    changed_by         uuid,
    changed_at         timestamptz NOT NULL,
    server_received_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, item_id) REFERENCES items(client_id, id),
    FOREIGN KEY (client_id, changed_by) REFERENCES users(client_id, id)
);

-- ---------------------------------------------------------------------------
-- Transactions
-- ---------------------------------------------------------------------------
CREATE TABLE orders (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid NOT NULL,
    device_id         uuid NOT NULL,
    table_id          uuid,
    order_type        text NOT NULL CHECK (order_type IN ('dine_in', 'takeaway')),
    covers            integer NOT NULL DEFAULT 0 CHECK (covers >= 0),
    status            text NOT NULL CHECK (status IN ('open', 'billed', 'cancelled')),
    opened_by         uuid,
    opened_at         timestamptz NOT NULL,
    closed_at         timestamptz,
    updated_at        timestamptz NOT NULL,
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, device_id) REFERENCES devices(client_id, id),
    FOREIGN KEY (client_id, table_id)  REFERENCES restaurant_tables(client_id, id),
    FOREIGN KEY (client_id, opened_by) REFERENCES users(client_id, id)
);

CREATE TABLE kots (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    outlet_id          uuid NOT NULL,
    order_id           uuid NOT NULL,
    device_id          uuid NOT NULL,
    kot_no             integer NOT NULL CHECK (kot_no > 0),
    created_by         uuid,
    created_at         timestamptz NOT NULL,
    server_received_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, outlet_id)  REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, order_id)   REFERENCES orders(client_id, id),
    FOREIGN KEY (client_id, device_id)  REFERENCES devices(client_id, id),
    FOREIGN KEY (client_id, created_by) REFERENCES users(client_id, id)
);

CREATE TABLE order_lines (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    order_id          uuid NOT NULL,
    item_id           uuid NOT NULL,
    item_name         text NOT NULL,
    unit_price_paise  bigint NOT NULL CHECK (unit_price_paise >= 0),
    tax_rate_bp       integer NOT NULL CHECK (tax_rate_bp BETWEEN 0 AND 10000),
    qty               integer NOT NULL CHECK (qty > 0),
    note              text,
    kot_id            uuid,
    status            text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
    created_by        uuid,
    created_at        timestamptz NOT NULL,
    updated_at        timestamptz NOT NULL,
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, order_id)   REFERENCES orders(client_id, id),
    FOREIGN KEY (client_id, item_id)    REFERENCES items(client_id, id),
    FOREIGN KEY (client_id, kot_id)     REFERENCES kots(client_id, id),
    FOREIGN KEY (client_id, created_by) REFERENCES users(client_id, id)
);

-- Kitchen display progress, one row per order line once the kitchen touches
-- it (no row = still cooking). Newest updated_at wins, like order_lines.
CREATE TABLE kot_line_status (
    id                uuid PRIMARY KEY,               -- the order line
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid NOT NULL,
    kot_id            uuid NOT NULL,
    order_id          uuid NOT NULL,
    state             text NOT NULL CHECK (state IN ('cooking', 'done', 'served')),
    done_at           timestamptz,
    served_at         timestamptz,
    device_id         uuid NOT NULL,
    updated_at        timestamptz NOT NULL,
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, kot_id)    REFERENCES kots(client_id, id),
    FOREIGN KEY (client_id, order_id)  REFERENCES orders(client_id, id),
    FOREIGN KEY (client_id, device_id) REFERENCES devices(client_id, id)
);

CREATE TABLE bills (
    id                   uuid PRIMARY KEY,
    client_id            uuid NOT NULL REFERENCES clients(id),
    outlet_id            uuid NOT NULL,
    device_id            uuid NOT NULL,
    order_id             uuid,
    fy                   text NOT NULL CHECK (fy ~ '^[0-9]{4}-[0-9]{2}$'),
    bill_no              integer NOT NULL CHECK (bill_no > 0),
    bill_number          text NOT NULL,
    table_name           text,
    order_type           text NOT NULL CHECK (order_type IN ('dine_in', 'takeaway')),
    subtotal_paise       bigint NOT NULL CHECK (subtotal_paise >= 0),
    discount_kind        text NOT NULL DEFAULT 'none' CHECK (discount_kind IN ('none', 'percent', 'flat')),
    discount_value       bigint NOT NULL DEFAULT 0 CHECK (discount_value >= 0),
    discount_paise       bigint NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
    discount_reason      text,
    discount_approved_by uuid,
    taxable_paise        bigint NOT NULL CHECK (taxable_paise >= 0),
    cgst_paise           bigint NOT NULL CHECK (cgst_paise >= 0),
    sgst_paise           bigint NOT NULL CHECK (sgst_paise >= 0),
    round_off_paise      bigint NOT NULL CHECK (round_off_paise BETWEEN -50 AND 50),
    total_paise          bigint NOT NULL CHECK (total_paise >= 0 AND total_paise % 100 = 0),
    created_by           uuid NOT NULL,
    created_at           timestamptz NOT NULL,
    server_received_at   timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    UNIQUE (outlet_id, fy, bill_no),
    CHECK (discount_paise <= subtotal_paise),
    CHECK (discount_kind <> 'none' OR discount_paise = 0),
    CHECK (discount_kind <> 'percent' OR discount_value <= 10000),
    CHECK (taxable_paise = subtotal_paise - discount_paise),
    CHECK (sgst_paise >= cgst_paise),
    CHECK (total_paise = taxable_paise + cgst_paise + sgst_paise + round_off_paise),
    FOREIGN KEY (client_id, outlet_id)            REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, device_id)            REFERENCES devices(client_id, id),
    FOREIGN KEY (client_id, order_id)             REFERENCES orders(client_id, id),
    FOREIGN KEY (client_id, created_by)           REFERENCES users(client_id, id),
    FOREIGN KEY (client_id, discount_approved_by) REFERENCES users(client_id, id)
);

CREATE TABLE bill_lines (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    bill_id            uuid NOT NULL,
    item_id            uuid NOT NULL,
    item_name          text NOT NULL,
    qty                integer NOT NULL CHECK (qty > 0),
    unit_price_paise   bigint NOT NULL CHECK (unit_price_paise >= 0),
    tax_rate_bp        integer NOT NULL CHECK (tax_rate_bp BETWEEN 0 AND 10000),
    gross_paise        bigint NOT NULL CHECK (gross_paise >= 0),
    discount_paise     bigint NOT NULL DEFAULT 0 CHECK (discount_paise >= 0),
    taxable_paise      bigint NOT NULL CHECK (taxable_paise >= 0),
    tax_paise          bigint NOT NULL CHECK (tax_paise >= 0),
    server_received_at timestamptz NOT NULL DEFAULT now(),
    CHECK (gross_paise = qty * unit_price_paise),
    CHECK (discount_paise <= gross_paise),
    CHECK (taxable_paise = gross_paise - discount_paise),
    FOREIGN KEY (client_id, bill_id) REFERENCES bills(client_id, id),
    FOREIGN KEY (client_id, item_id) REFERENCES items(client_id, id)
);

CREATE TABLE payments (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    bill_id            uuid NOT NULL,
    method             text NOT NULL CHECK (method IN ('cash', 'upi', 'card', 'online')),
    amount_paise       bigint NOT NULL CHECK (amount_paise > 0),
    reference          text,
    created_by         uuid,
    created_at         timestamptz NOT NULL,
    server_received_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, bill_id)    REFERENCES bills(client_id, id),
    FOREIGN KEY (client_id, created_by) REFERENCES users(client_id, id)
);

CREATE TABLE voids (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    bill_id            uuid NOT NULL UNIQUE,
    reason             text NOT NULL CHECK (btrim(reason) <> ''),
    voided_by          uuid NOT NULL,
    approved_by        uuid,
    device_id          uuid,
    created_at         timestamptz NOT NULL,
    server_received_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, bill_id)     REFERENCES bills(client_id, id),
    FOREIGN KEY (client_id, voided_by)   REFERENCES users(client_id, id),
    FOREIGN KEY (client_id, approved_by) REFERENCES users(client_id, id),
    FOREIGN KEY (client_id, device_id)   REFERENCES devices(client_id, id)
);

CREATE TABLE audit_log (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    outlet_id          uuid,
    device_id          uuid NOT NULL,
    user_id            uuid,
    action             text NOT NULL,
    entity             text NOT NULL,
    entity_id          text NOT NULL,
    before_json        text,          -- kept as text: the exact bytes are hashed
    after_json         text,
    created_at         timestamptz NOT NULL,
    created_at_raw     text,          -- server-only: created_at string exactly as hashed by the device
    prev_hash          text NOT NULL,
    hash               text NOT NULL CHECK (hash ~ '^[0-9a-f]{64}$'),
    server_received_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, device_id) REFERENCES devices(client_id, id),
    FOREIGN KEY (client_id, user_id)   REFERENCES users(client_id, id)
);

CREATE TABLE bill_number_blocks (
    id         uuid PRIMARY KEY,
    client_id  uuid NOT NULL REFERENCES clients(id),
    outlet_id  uuid NOT NULL,
    device_id  uuid NOT NULL,
    fy         text NOT NULL CHECK (fy ~ '^[0-9]{4}-[0-9]{2}$'),
    start_no   integer NOT NULL CHECK (start_no >= 1),
    end_no     integer NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (end_no >= start_no),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, device_id) REFERENCES devices(client_id, id),
    -- Blocks for one outlet + FY can never overlap.
    EXCLUDE USING gist (outlet_id WITH =, fy WITH =, int4range(start_no, end_no, '[]') WITH &&)
);

CREATE TABLE sync_receipts (
    change_id   uuid PRIMARY KEY,
    client_id   uuid NOT NULL REFERENCES clients(id),
    device_id   uuid,
    entity      text NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- Inventory. Stock items are counted dishes (bakery, bottled drinks) or raw
-- materials; a dish with recipe lines uses up its ingredients when billed.
-- Every change of stock is an insert-only stock move (devices bill offline at
-- the same time, so a single "quantity" field would be overwritten); the
-- server keeps the running total per outlet in stock_levels.
-- Quantities are whole base units: pieces, grams or millilitres.
-- ---------------------------------------------------------------------------
CREATE TABLE stock_items (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    item_id           uuid,                 -- the dish, when the dish itself is counted
    name              text NOT NULL,
    name_hi           text,
    unit              text NOT NULL CHECK (unit IN ('pcs', 'g', 'ml')),
    low_level         bigint NOT NULL DEFAULT 0 CHECK (low_level >= 0),
    stop_at_zero      boolean NOT NULL DEFAULT false,
    cost_paise        bigint NOT NULL DEFAULT 0 CHECK (cost_paise >= 0),   -- last purchase: paid
    cost_qty          bigint NOT NULL DEFAULT 0 CHECK (cost_qty >= 0),     -- ... for this quantity
    active            boolean NOT NULL DEFAULT true,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, id),
    FOREIGN KEY (client_id, item_id) REFERENCES items(client_id, id)
);

CREATE TABLE recipe_lines (
    id                uuid PRIMARY KEY,
    client_id         uuid NOT NULL REFERENCES clients(id),
    item_id           uuid NOT NULL,        -- the dish
    stock_item_id     uuid NOT NULL,        -- the ingredient
    qty               bigint NOT NULL CHECK (qty > 0),
    active            boolean NOT NULL DEFAULT true,
    updated_at        timestamptz NOT NULL DEFAULT now(),
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, item_id)       REFERENCES items(client_id, id),
    FOREIGN KEY (client_id, stock_item_id) REFERENCES stock_items(client_id, id)
);

CREATE TABLE stock_moves (
    id                 uuid PRIMARY KEY,
    client_id          uuid NOT NULL REFERENCES clients(id),
    outlet_id          uuid NOT NULL,
    device_id          uuid NOT NULL,
    stock_item_id      uuid NOT NULL,
    kind               text NOT NULL
                       CHECK (kind IN ('sale', 'void', 'purchase', 'wastage', 'count', 'production', 'used')),
    qty                bigint NOT NULL CHECK (qty <> 0),   -- signed: + in, - out
    cost_paise         bigint CHECK (cost_paise IS NULL OR cost_paise >= 0),
    ref_id             uuid,                -- the bill, for sales and voids
    note               text,                -- wastage reason, supplier, count note
    created_by         uuid,
    created_at         timestamptz NOT NULL,
    server_received_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (client_id, outlet_id)     REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, device_id)     REFERENCES devices(client_id, id),
    FOREIGN KEY (client_id, stock_item_id) REFERENCES stock_items(client_id, id),
    FOREIGN KEY (client_id, created_by)    REFERENCES users(client_id, id)
);

-- Running total per outlet, kept by the trigger below; devices pull it.
CREATE TABLE stock_levels (
    client_id         uuid NOT NULL REFERENCES clients(id),
    outlet_id         uuid NOT NULL,
    stock_item_id     uuid NOT NULL,
    qty               bigint NOT NULL DEFAULT 0,
    server_updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (outlet_id, stock_item_id),
    FOREIGN KEY (client_id, outlet_id)     REFERENCES outlets(client_id, id),
    FOREIGN KEY (client_id, stock_item_id) REFERENCES stock_items(client_id, id)
);

CREATE FUNCTION apply_stock_move() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO stock_levels (client_id, outlet_id, stock_item_id, qty, server_updated_at)
    VALUES (NEW.client_id, NEW.outlet_id, NEW.stock_item_id, NEW.qty, now())
    ON CONFLICT (outlet_id, stock_item_id)
    DO UPDATE SET qty = stock_levels.qty + EXCLUDED.qty, server_updated_at = now();
    RETURN NULL;
END$$;

CREATE TRIGGER stock_moves_level AFTER INSERT ON stock_moves
    FOR EACH ROW EXECUTE FUNCTION apply_stock_move();

CREATE INDEX stock_items_pull_idx  ON stock_items (client_id, server_updated_at);
CREATE INDEX recipe_lines_pull_idx ON recipe_lines (client_id, server_updated_at);
CREATE INDEX stock_moves_pull_idx  ON stock_moves (client_id, server_received_at);
CREATE INDEX stock_moves_item_idx  ON stock_moves (stock_item_id, created_at);
CREATE INDEX stock_levels_pull_idx ON stock_levels (client_id, server_updated_at);
-- end of inventory

-- ---------------------------------------------------------------------------
-- Online orders (Zomato, Swiggy, WhatsApp) waiting for a counter to accept
-- them, and WhatsApp conversations. Server-only: not part of device sync.
-- ---------------------------------------------------------------------------
CREATE TABLE online_orders (
    id              uuid PRIMARY KEY,
    client_id       uuid NOT NULL REFERENCES clients(id),
    outlet_id       uuid NOT NULL,
    channel         text NOT NULL CHECK (channel IN ('zomato', 'swiggy', 'whatsapp')),
    external_id     text NOT NULL,
    customer_name   text NOT NULL DEFAULT '',
    customer_phone  text NOT NULL DEFAULT '',
    address         text NOT NULL DEFAULT '',
    fulfilment      text NOT NULL DEFAULT 'delivery' CHECK (fulfilment IN ('delivery', 'pickup')),
    items           jsonb NOT NULL,
    note            text NOT NULL DEFAULT '',
    subtotal_paise  bigint NOT NULL CHECK (subtotal_paise >= 0),
    total_paise     bigint NOT NULL CHECK (total_paise >= 0),
    paid_online     boolean NOT NULL DEFAULT false,
    status          text NOT NULL DEFAULT 'new'
                    CHECK (status IN ('new', 'accepted', 'rejected', 'ready', 'picked_up', 'cancelled')),
    reject_reason   text,
    order_id        uuid,
    accepted_device uuid,
    chat_id         text,
    is_demo         boolean NOT NULL DEFAULT false,
    timeline        jsonb NOT NULL DEFAULT '[]',
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (client_id, channel, external_id),
    FOREIGN KEY (client_id, outlet_id) REFERENCES outlets(client_id, id)
);
CREATE INDEX online_orders_recent_idx ON online_orders (client_id, updated_at);

CREATE TABLE wa_chats (
    client_id  uuid NOT NULL REFERENCES clients(id),
    chat_id    text NOT NULL,
    kind       text NOT NULL CHECK (kind IN ('customer', 'owner')),
    transcript jsonb NOT NULL DEFAULT '[]',
    history    jsonb NOT NULL DEFAULT '[]',
    cart       jsonb NOT NULL DEFAULT '[]',
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (client_id, chat_id)
);

-- ---------------------------------------------------------------------------
-- Insert-only enforcement
-- ---------------------------------------------------------------------------
DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['bills', 'bill_lines', 'payments', 'voids', 'audit_log', 'kots',
                             'item_price_history', 'bill_number_blocks', 'sync_receipts', 'stock_moves']
    LOOP
        -- statement-level: fires even when the statement matches zero rows
        EXECUTE format('CREATE TRIGGER %I_insert_only BEFORE UPDATE OR DELETE OR TRUNCATE ON %I
                        FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation()', t, t);
    END LOOP;
END$$;

-- ---------------------------------------------------------------------------
-- Indexes
-- ---------------------------------------------------------------------------
CREATE INDEX outlets_pull_idx            ON outlets (client_id, server_updated_at);
CREATE INDEX users_pull_idx              ON users (client_id, server_updated_at);
CREATE INDEX users_name_idx              ON users (client_id, lower(name));
CREATE INDEX restaurant_tables_pull_idx  ON restaurant_tables (client_id, server_updated_at);
CREATE INDEX categories_pull_idx         ON categories (client_id, server_updated_at);
CREATE INDEX items_pull_idx              ON items (client_id, server_updated_at);
CREATE INDEX items_category_idx          ON items (category_id);
CREATE INDEX item_price_history_item_idx ON item_price_history (item_id, changed_at);
CREATE INDEX orders_outlet_opened_idx    ON orders (outlet_id, opened_at);
CREATE INDEX order_lines_order_idx       ON order_lines (order_id);
CREATE INDEX kots_order_idx              ON kots (order_id);
-- running orders are pulled by every device of the client
CREATE INDEX orders_pull_idx             ON orders (client_id, server_updated_at);
CREATE INDEX orders_open_idx             ON orders (client_id) WHERE status = 'open';
CREATE INDEX order_lines_pull_idx        ON order_lines (client_id, server_updated_at);
CREATE INDEX kots_pull_idx               ON kots (client_id, server_received_at);
CREATE INDEX kot_line_status_pull_idx    ON kot_line_status (client_id, server_updated_at);
CREATE INDEX kot_line_status_kot_idx     ON kot_line_status (kot_id);
CREATE INDEX bills_client_created_idx    ON bills (client_id, created_at);
CREATE INDEX bills_outlet_created_idx    ON bills (outlet_id, created_at);
CREATE INDEX bills_order_idx             ON bills (order_id);
CREATE INDEX bills_created_by_idx        ON bills (created_by);
CREATE INDEX bill_lines_bill_idx         ON bill_lines (bill_id);
CREATE INDEX bill_lines_item_idx         ON bill_lines (item_id);
CREATE INDEX payments_bill_idx           ON payments (bill_id);
CREATE INDEX audit_log_chain_idx         ON audit_log (client_id, device_id, created_at);
CREATE INDEX audit_log_entity_idx        ON audit_log (entity, entity_id);
CREATE INDEX bill_number_blocks_idx      ON bill_number_blocks (outlet_id, fy, end_no);
CREATE INDEX sync_receipts_client_idx    ON sync_receipts (client_id, received_at);

-- ---------------------------------------------------------------------------
-- Reporting view: one row per bill with void flag and paid amounts.
-- Owned by marwar_app so that RLS of the underlying tables applies to it.
-- ---------------------------------------------------------------------------
CREATE VIEW v_bills AS
SELECT b.*,
       (v.id IS NOT NULL)                                       AS is_void,
       v.reason                                                 AS void_reason,
       v.voided_by,
       v.approved_by                                            AS void_approved_by,
       v.created_at                                             AS voided_at,
       coalesce(p.paid_paise, 0)                                AS paid_paise,
       coalesce(p.cash_paise, 0)                                AS cash_paise,
       coalesce(p.upi_paise, 0)                                 AS upi_paise,
       coalesce(p.card_paise, 0)                                AS card_paise,
       (b.created_at AT TIME ZONE 'Asia/Kolkata')::date         AS business_date,
       extract(hour FROM b.created_at AT TIME ZONE 'Asia/Kolkata')::int AS business_hour
FROM bills b
LEFT JOIN voids v ON v.bill_id = b.id
LEFT JOIN LATERAL (
    SELECT sum(amount_paise)                                  AS paid_paise,
           sum(amount_paise) FILTER (WHERE method = 'cash')   AS cash_paise,
           sum(amount_paise) FILTER (WHERE method = 'upi')    AS upi_paise,
           sum(amount_paise) FILTER (WHERE method = 'card')   AS card_paise
    FROM payments pm WHERE pm.bill_id = b.id
) p ON true;

-- ---------------------------------------------------------------------------
-- Row-level security on every client-scoped table
-- ---------------------------------------------------------------------------
ALTER TABLE clients ENABLE ROW LEVEL SECURITY;
ALTER TABLE clients FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON clients
    USING (id = current_client()) WITH CHECK (id = current_client());

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['outlets', 'users', 'devices', 'restaurant_tables', 'categories', 'items',
                             'item_price_history', 'orders', 'kots', 'order_lines', 'bills', 'bill_lines',
                             'payments', 'voids', 'audit_log', 'bill_number_blocks', 'sync_receipts',
                             'online_orders', 'wa_chats', 'kot_line_status',
                             'stock_items', 'recipe_lines', 'stock_moves', 'stock_levels']
    LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format('CREATE POLICY tenant_isolation ON %I
                        USING (client_id = current_client())
                        WITH CHECK (client_id = current_client())', t);
    END LOOP;
END$$;

-- ---------------------------------------------------------------------------
-- Privileges for the application role (no DELETE anywhere, no UPDATE on
-- insert-only tables, enroll_key not readable).
-- ---------------------------------------------------------------------------
GRANT USAGE ON SCHEMA pos TO marwar_app;
GRANT EXECUTE ON FUNCTION current_client() TO marwar_app;
GRANT SELECT (id, name, code, created_at) ON clients TO marwar_app;
GRANT SELECT, INSERT, UPDATE ON outlets, users, devices, restaurant_tables, categories, items,
                                orders, order_lines, online_orders, wa_chats, kot_line_status,
                                stock_items, recipe_lines, stock_levels TO marwar_app;
GRANT SELECT, INSERT ON item_price_history, kots, bills, bill_lines, payments, voids, audit_log,
                        bill_number_blocks, sync_receipts, stock_moves TO marwar_app;
-- A non-superuser (hosted Postgres) may only hand ownership to a role that can CREATE in
-- the schema; grant it just for the ALTER, so marwar_app keeps no CREATE afterwards.
GRANT CREATE ON SCHEMA pos TO marwar_app;
ALTER VIEW v_bills OWNER TO marwar_app;
REVOKE CREATE ON SCHEMA pos FROM marwar_app;
