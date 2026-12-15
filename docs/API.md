# REST API (v1)

Base URL `/api/v1`. JSON in and out. Interactive OpenAPI docs are at `/docs` on a
running server. All endpoints except `health` and the two `auth` endpoints need
`Authorization: Bearer <JWT>`. Every query runs under PostgreSQL row-level security
for the token's `client_id`.

## Auth

| Method | Path | Body | Returns |
|---|---|---|---|
| POST | `/auth/device` | `{client_code, enroll_key, device_id, device_name, outlet_id?, platform}` | `{token, client_id, outlet_id, client:{id,name,code}, server_time}`; device token, valid 90 days. `outlet_id` is optional: missing or not this restaurant's gives its first outlet |
| POST | `/auth/login` | `{client_code, user_name, pin}` | `{token, client_id, user:{id,name,role}}`; owner or manager only, valid 12 h |
| GET | `/me` | none | Current user/device, client and outlets |
| POST | `/dev/demo-login` | none | Dev mode only: an owner token for the demo dashboard |

## Sync (device token)

| Method | Path | Notes |
|---|---|---|
| POST | `/sync/push` | `{device_id, changes:[{change_id, entity, op, payload, created_at}]}` → `{accepted[], rejected[{change_id,error}], server_time}`. Idempotent by `change_id`. A bill must arrive in the same batch as all of its `bill_lines`; the server recomputes the maths and rejects mismatches. |
| GET | `/sync/pull?since=<ISO>` | `{server_time, changes:{outlets, users, restaurant_tables, categories, items, orders, kots, order_lines, kot_line_status, stock_items, recipe_lines, stock_moves, stock_levels}}`; a device's first pull gets only open orders with their lines, KOTs and kitchen progress, and the last 3 days of stock moves. `stock_levels` (`outlet_id, stock_item_id, qty, updated_at`) are the server's running totals and cannot be pushed |
| POST | `/bill-blocks/reserve` | `{outlet_id, device_id, fy, size}` → `{id, fy, start_no, end_no}`; blocks never overlap |

Entity rules: insert-only entities use `ON CONFLICT (id) DO NOTHING`. `orders`,
`order_lines` and `kot_line_status` keep the newer `updated_at`. Master data is last-write-wins by server
receipt time. A payload whose `client_id` differs from the token's is rejected.
`stock_moves` are insert-only; each new one is added to `stock_levels` by a
trigger, so a retried move is never counted twice.

## Admin (header `X-Admin-Key`)

Switched off (404) unless the server has `MARWAR_ADMIN_KEY` set (12+ characters). The
page at `/admin` uses these endpoints.

| Method | Path | Body | Returns |
|---|---|---|---|
| GET | `/admin/clients` | none | Every restaurant with its counter key and counts: outlets, active staff, dishes, tables, counters, bills, last seen |
| POST | `/admin/clients` | `{name, code?, outlet_name?, address?, phone?, gstin?, fssai?, bill_prefix?, gst_rate_bp, owner_name, owner_pin}` | `201 {id, name, code, enroll_key, outlet_id, bill_prefix, owner}`. Creates the client, its outlet and first owner in one transaction. Errors: `400 {field, message}`, `409` code taken |
| POST | `/admin/clients/{id}/enroll-key` | none | `{code, enroll_key}`: a new counter key; the old one stops enrolling counters |

## Online orders (device, owner or manager token)

Zomato, Swiggy and WhatsApp orders waiting for a counter. See [ONLINE_ORDERS.md](ONLINE_ORDERS.md).

| Method | Path | Body | Returns |
|---|---|---|---|
| GET | `/online-orders` | none | `{orders[], demo, server_time}`: orders still to handle and those finished in the last 12 hours, newest first; a counter sees its own outlet |
| POST | `/online-orders/{id}/accept` | `{order_id}` | Device token only. `order_id` is the takeaway order the counter creates. `409` when another counter was faster |
| POST | `/online-orders/{id}/reject` | `{reason}` | `409` unless the order is new |
| POST | `/online-orders/{id}/ready` | none | From accepted |
| POST | `/online-orders/{id}/picked_up` | none | From accepted or ready |

Each change is added to the order's `timeline`; for WhatsApp orders the customer
is sent a message.

Demo endpoints (owner or manager token; demo restaurant only unless
`MARWAR_ONLINE_DEMO=all`):

| Method | Path | Body | Returns |
|---|---|---|---|
| POST | `/demo/online-orders` | `{channel: zomato\|swiggy}` | A test order with random dishes from the menu |
| GET | `/demo/whatsapp/{customer\|owner}` | none | `{transcript[], ai, model}` |
| POST | `/demo/whatsapp/{customer\|owner}` | `{text}` | `{replies[], ai}`: the agent's answer |
| POST | `/demo/whatsapp/{customer\|owner}/reset` | none | Starts a new conversation |

## Reports (owner or manager token)

| Method | Path | Returns |
|---|---|---|
| GET | `/reports/summary?date_from&date_to&outlet_id` | KPIs (net sales, bills, average bill, covers, discounts, CGST/SGST, voids), comparison with the previous period, daily series, sales by hour, top items, categories, staff, payment split, dine-in vs takeaway |
| GET | `/reports/eod?date&outlet_id` | Day-end report: first and last bill number, totals, tax, payment split, voids with reason and approver, discounts |
| GET | `/reports/bills?date_from&date_to&q&status&payment&limit&offset` | Bill register |
| GET | `/reports/bills/{id}` | Bill with lines, payments and void |
| GET | `/audit/log` | Audit entries (paged) |
| GET | `/audit/verify?device_id` | `{ok, entries, verified, head_hash, broken_at}` per device |
| GET | `/health` | `{status, db, version, server_time}` |

Days and hours are bucketed in Asia/Kolkata. Voided bills are excluded from sales
and reported separately.
