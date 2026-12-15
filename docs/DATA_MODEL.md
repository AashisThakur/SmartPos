# Data model

The same relational model runs in **SQLite on the device** (Drift, `app/lib/data/db.dart`)
and in **PostgreSQL on the server** (schema `pos`, `server/schema.sql`). Column names
are identical; the JSON sync payloads use these snake_case names.

Conventions: UUID text IDs; money as integer `*_paise`; rates as `*_bp` (basis points);
timestamps in UTC (ISO-8601 in JSON); every table carries `client_id`.

## Entity-relationship diagram

```mermaid
erDiagram
  CLIENTS ||--o{ OUTLETS : has
  CLIENTS ||--o{ USERS : employs
  OUTLETS ||--o{ DEVICES : runs
  OUTLETS ||--o{ RESTAURANT_TABLES : has
  CLIENTS ||--o{ CATEGORIES : defines
  CATEGORIES ||--o{ ITEMS : groups
  ITEMS ||--o{ ITEM_PRICE_HISTORY : "price changes"
  OUTLETS ||--o{ ORDERS : takes
  RESTAURANT_TABLES ||--o{ ORDERS : "seated at"
  ORDERS ||--o{ ORDER_LINES : contains
  ORDERS ||--o{ KOTS : "sent to kitchen"
  KOTS ||--o{ ORDER_LINES : groups
  ORDERS ||--o| BILLS : "settled by"
  BILLS ||--|{ BILL_LINES : itemises
  BILLS ||--|{ PAYMENTS : "paid by"
  BILLS ||--o| VOIDS : "voided by"
  DEVICES ||--o{ BILL_NUMBER_BLOCKS : reserves
  DEVICES ||--o{ AUDIT_LOG : "hash chain"

  BILLS {
    uuid id PK
    uuid outlet_id FK
    uuid device_id
    text fy "2026-27"
    int bill_no "unique per outlet+fy"
    text bill_number "MRW/2026-27/000123"
    bigint subtotal_paise
    text discount_kind "none|percent|flat"
    int discount_value
    bigint discount_paise
    uuid discount_approved_by
    bigint taxable_paise
    bigint cgst_paise
    bigint sgst_paise
    int round_off_paise
    bigint total_paise
    uuid created_by
    timestamptz created_at
  }
  BILL_LINES {
    uuid id PK
    uuid bill_id FK
    text item_name "snapshot"
    int qty
    bigint unit_price_paise "snapshot"
    int tax_rate_bp "snapshot"
    bigint gross_paise
    bigint discount_paise
    bigint taxable_paise
    bigint tax_paise
  }
  VOIDS {
    uuid id PK
    uuid bill_id FK "unique"
    text reason
    uuid voided_by
    uuid approved_by "manager/owner"
  }
  AUDIT_LOG {
    uuid id PK
    uuid device_id
    uuid user_id
    text action
    text entity
    text before_json
    text after_json
    text prev_hash
    text hash
  }
```

## Tables

| Group | Table | Notes |
|---|---|---|
| Setup | `clients` | Tenant. `code` is used to sign in; `enroll_key` (server only) enrols devices. |
| | `outlets` | `gstin`, `bill_prefix`, `gst_rate_bp` (default 500 = 5 %). |
| | `users` | `role` ∈ owner, manager, cashier, captain; `pin_hash = sha256(id:pin)`. |
| | `devices` | One per tablet or PC; registered at enrolment. |
| | `restaurant_tables` | `area` (Main Hall, Courtyard…), `seats`. |
| Menu | `categories`, `items` | Names in English and Hindi, `is_veg`, `price_paise`, `tax_rate_bp`, `active`. |
| | `item_price_history` | Insert-only; written by every price change. |
| Selling | `orders` | `dine_in` or `takeaway`, `covers`, `status` open → billed / cancelled. |
| | `order_lines` | Price and tax **snapshot** at order time; `kot_id` set when sent; `status` active / cancelled. |
| | `kots` | `kot_no` restarts at 1 each day on each device. |
| | `kot_line_status` | Kitchen display progress, one row per order line (same `id`) once the kitchen touches it: `state` cooking / done / served, `done_at`, `served_at`, the device that changed it. No row = still cooking. Newer `updated_at` wins. |
| | `bills` + `bill_lines` | **Insert-only.** Item name, price and tax rate are copied, so menu edits never change old bills. |
| | `payments` | `cash`, `upi` or `card` (online payments come in M6). |
| Stock | `stock_items` | A raw material or a counted dish (`item_id`); `unit` pcs, g or ml; `low_level`, `stop_at_zero`; last purchase `cost_paise` for `cost_qty`. |
| | `recipe_lines` | Ingredient of a dish: `qty` base units of `stock_item_id` per dish (per piece made, for a counted dish). |
| | `stock_moves` | **Insert-only**, signed `qty`: sale, void, purchase, wastage, count, production, used. `ref_id` = the bill for sales and voids. |
| | `stock_levels` | Server only: running total per outlet and stock item, kept by a trigger on `stock_moves`; devices pull it and add their own moves sent since. |
| Integrity | `voids` | At most one per bill; reason and approving manager required. |
| | `audit_log` | Before/after JSON, hash-chained per device. |
| | `bill_number_blocks` | `[start_no, end_no]` per device per financial year; blocks never overlap (server: exclusion constraint). |
| Device only | `sync_outbox` | `change_id`, entity, payload, attempts, `sent_at`, `last_error`. |
| | `settings` | Key/value: language, printer, server URL, pull cursor, audit head. |
| Server only | `sync_receipts` | Change IDs already applied (idempotency). |
| | view `v_bills` | Bill plus `is_void` and amount paid, for reporting under RLS. |

## Bill maths (identical in Dart and Python)

1. `gross = qty × unit_price`; `subtotal = Σ gross`
2. Discount: percent → `round_half_up(subtotal × bp / 10000)`, or a flat amount; capped at the subtotal
3. The discount is spread over lines by largest remainder (ties go to the earlier line), so the parts add up exactly
4. Per line: `taxable = gross − line_discount`; `tax = round_half_up(taxable × tax_rate_bp / 10000)`
5. `cgst = Σ ⌊tax/2⌋`; `sgst = Σ tax − cgst` (the odd paisa goes to SGST)
6. `total = round taxable + tax to the nearest rupee`; `round_off = total − (taxable + tax)`

Worked example: 2 × Marwari Thali ₹380 + 3 × Bajre ki Roti ₹30 = ₹850.00;
GST 5 % = ₹42.50 (CGST ₹21.25 + SGST ₹21.25); ₹892.50 rounds to **₹893.00**
(round-off +₹0.50).
