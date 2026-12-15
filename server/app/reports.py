"""Read-only reporting endpoints for the owner dashboard.

Sales figures exclude voided bills; voids are reported separately.
Day / hour bucketing uses Asia/Kolkata.
"Net sales" = taxable value (after discount, before GST).
"""
from __future__ import annotations

from datetime import date, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query

from .auditchain import load_device_entries, verify_entries
from .auth import Principal, require_owner
from .db import transaction
from .util import ist_day_bounds, jsonable, parse_uuid, today_ist

router = APIRouter(prefix="/api/v1")

RANGE = """b.created_at >= %(start)s AND b.created_at < %(end)s
           AND (%(outlet)s::uuid IS NULL OR b.outlet_id = %(outlet)s::uuid)"""


def _params(date_from: Optional[date], date_to: Optional[date], outlet_id: Optional[str]):
    dt = date_to or date_from or today_ist()
    df = date_from or dt
    if df > dt:
        raise HTTPException(400, "date_from must be <= date_to")
    if (dt - df).days > 731:
        raise HTTPException(400, "range too large (max 2 years)")
    outlet = None
    if outlet_id:
        try:
            outlet = parse_uuid(outlet_id)
        except ValueError:
            raise HTTPException(400, "outlet_id must be a UUID")
    return {"df": df, "dt": dt, "start": ist_day_bounds(df)[0], "end": ist_day_bounds(dt)[1], "outlet": outlet}


def _kpis(cur, prm):
    cur.execute(f"""
        SELECT count(*) FILTER (WHERE NOT is_void)                                   AS bills,
               coalesce(sum(subtotal_paise)  FILTER (WHERE NOT is_void), 0)::bigint  AS gross_sales_paise,
               coalesce(sum(discount_paise)  FILTER (WHERE NOT is_void), 0)::bigint  AS discount_paise,
               coalesce(sum(taxable_paise)   FILTER (WHERE NOT is_void), 0)::bigint  AS net_sales_paise,
               coalesce(sum(cgst_paise)      FILTER (WHERE NOT is_void), 0)::bigint  AS cgst_paise,
               coalesce(sum(sgst_paise)      FILTER (WHERE NOT is_void), 0)::bigint  AS sgst_paise,
               coalesce(sum(round_off_paise) FILTER (WHERE NOT is_void), 0)::bigint  AS round_off_paise,
               coalesce(sum(total_paise)     FILTER (WHERE NOT is_void), 0)::bigint  AS total_paise,
               count(*) FILTER (WHERE NOT is_void AND discount_paise > 0)            AS discounted_bills,
               count(*) FILTER (WHERE is_void)                                       AS void_count,
               coalesce(sum(total_paise) FILTER (WHERE is_void), 0)::bigint          AS void_amount_paise
        FROM v_bills b WHERE {RANGE}""", prm)
    k = dict(cur.fetchone())
    cur.execute(f"""SELECT coalesce(sum(o.covers), 0)::bigint AS covers
                    FROM v_bills b JOIN orders o ON o.id = b.order_id
                    WHERE NOT b.is_void AND {RANGE}""", prm)
    k["covers"] = cur.fetchone()["covers"]
    k["gst_paise"] = k["cgst_paise"] + k["sgst_paise"]
    k["avg_bill_paise"] = (k["net_sales_paise"] * 2 + k["bills"]) // (2 * k["bills"]) if k["bills"] else 0
    k["avg_per_cover_paise"] = (k["net_sales_paise"] * 2 + k["covers"]) // (2 * k["covers"]) if k["covers"] else 0
    return k


def _payments(cur, prm):
    cur.execute(f"""SELECT p.method, count(*) AS count, sum(p.amount_paise)::bigint AS amount_paise
                    FROM payments p JOIN v_bills b ON b.id = p.bill_id
                    WHERE NOT b.is_void AND {RANGE}
                    GROUP BY p.method ORDER BY amount_paise DESC""", prm)
    rows = {r["method"]: dict(r) for r in cur.fetchall()}
    return [rows.get(m, {"method": m, "count": 0, "amount_paise": 0}) for m in ("upi", "cash", "card", "online")]


@router.get("/reports/summary")
def summary(date_from: Optional[date] = None, date_to: Optional[date] = None,
            outlet_id: Optional[str] = None, p: Principal = Depends(require_owner)):
    prm = _params(date_from, date_to, outlet_id)
    days = (prm["dt"] - prm["df"]).days + 1
    prev = dict(prm)
    prev["dt"] = prm["df"] - timedelta(days=1)
    prev["df"] = prm["df"] - timedelta(days=days)
    prev["start"], prev["end"] = ist_day_bounds(prev["df"])[0], ist_day_bounds(prev["dt"])[1]
    with transaction(p.client_id) as cur:
        kpis = _kpis(cur, prm)
        prev_kpis = _kpis(cur, prev)
        payments = _payments(cur, prm)
        cur.execute(f"""
            SELECT d::date AS date,
                   coalesce(sum(b.taxable_paise), 0)::bigint AS net_sales_paise,
                   coalesce(sum(b.total_paise), 0)::bigint   AS total_paise,
                   count(b.id)                               AS bills
            FROM generate_series(%(df)s::date, %(dt)s::date, interval '1 day') d
            LEFT JOIN v_bills b ON b.business_date = d::date AND NOT b.is_void AND {RANGE}
            GROUP BY d ORDER BY d""", prm)
        daily = cur.fetchall()
        cur.execute(f"""
            SELECT h AS hour, coalesce(sum(b.taxable_paise), 0)::bigint AS net_sales_paise, count(b.id) AS bills
            FROM generate_series(0, 23) h
            LEFT JOIN v_bills b ON b.business_hour = h AND NOT b.is_void AND {RANGE}
            GROUP BY h ORDER BY h""", prm)
        hourly = cur.fetchall()
        cur.execute(f"""
            SELECT bl.item_id::text AS item_id, coalesce(i.name, max(bl.item_name)) AS name, i.is_veg,
                   c.name AS category, c.color,
                   sum(bl.qty)::bigint AS qty, sum(bl.gross_paise)::bigint AS gross_paise,
                   sum(bl.taxable_paise)::bigint AS net_sales_paise
            FROM bill_lines bl JOIN v_bills b ON b.id = bl.bill_id
            LEFT JOIN items i ON i.id = bl.item_id LEFT JOIN categories c ON c.id = i.category_id
            WHERE NOT b.is_void AND {RANGE}
            GROUP BY bl.item_id, i.name, i.is_veg, c.name, c.color
            ORDER BY net_sales_paise DESC, qty DESC""", prm)
        items = cur.fetchall()
        cur.execute(f"""
            SELECT b.created_by::text AS user_id, coalesce(u.name, '?') AS name, u.role,
                   count(*) AS bills, sum(b.taxable_paise)::bigint AS net_sales_paise,
                   sum(b.discount_paise)::bigint AS discount_paise,
                   count(*) FILTER (WHERE b.discount_paise > 0) AS discounted_bills
            FROM v_bills b LEFT JOIN users u ON u.id = b.created_by
            WHERE NOT b.is_void AND {RANGE}
            GROUP BY b.created_by, u.name, u.role ORDER BY net_sales_paise DESC""", prm)
        staff = cur.fetchall()
        for s in staff:
            s["avg_bill_paise"] = (s["net_sales_paise"] * 2 + s["bills"]) // (2 * s["bills"]) if s["bills"] else 0
        cur.execute(f"""
            SELECT c.id::text AS category_id, coalesce(c.name, 'Uncategorised') AS name, c.color,
                   sum(bl.qty)::bigint AS qty, sum(bl.taxable_paise)::bigint AS net_sales_paise
            FROM bill_lines bl JOIN v_bills b ON b.id = bl.bill_id
            LEFT JOIN items i ON i.id = bl.item_id LEFT JOIN categories c ON c.id = i.category_id
            WHERE NOT b.is_void AND {RANGE}
            GROUP BY c.id, c.name, c.color ORDER BY net_sales_paise DESC""", prm)
        categories = cur.fetchall()
        cur.execute(f"""
            SELECT b.order_type, count(*) AS bills, sum(b.taxable_paise)::bigint AS net_sales_paise
            FROM v_bills b WHERE NOT b.is_void AND {RANGE}
            GROUP BY b.order_type ORDER BY b.order_type""", prm)
        order_types = cur.fetchall()
    return jsonable({
        "date_from": prm["df"], "date_to": prm["dt"], "outlet_id": prm["outlet"], "timezone": "Asia/Kolkata",
        "kpis": kpis, "previous": {"date_from": prev["df"], "date_to": prev["dt"], "kpis": prev_kpis},
        "payments": payments, "daily": daily, "hourly": hourly,
        "top_items": items[:10],
        "top_items_by_qty": sorted(items, key=lambda r: (-r["qty"], -r["net_sales_paise"]))[:10],
        "staff": staff, "categories": categories, "order_types": order_types,
    })


@router.get("/reports/eod")
def eod(date_: Optional[date] = Query(None, alias="date"), outlet_id: Optional[str] = None,
        p: Principal = Depends(require_owner)):
    prm = _params(date_, date_, outlet_id)
    with transaction(p.client_id) as cur:
        cur.execute("""SELECT id::text, name, address, gstin, fssai, phone, bill_prefix, gst_rate_bp FROM outlets
                       WHERE (%(outlet)s::uuid IS NULL OR id = %(outlet)s::uuid) ORDER BY name""", prm)
        outlets = cur.fetchall()
        cur.execute("SELECT name, code FROM clients")
        client = cur.fetchone()
        kpis = _kpis(cur, prm)
        cur.execute(f"""
            SELECT count(*) AS all_bills,
                   min(bill_no) AS first_bill_no, max(bill_no) AS last_bill_no,
                   (array_agg(bill_number ORDER BY bill_no))[1] AS first_bill_number,
                   (array_agg(bill_number ORDER BY bill_no DESC))[1] AS last_bill_number,
                   min(created_at) AS first_bill_at, max(created_at) AS last_bill_at
            FROM v_bills b WHERE {RANGE}""", prm)
        rng = cur.fetchone()
        cur.execute(f"""
            SELECT bl.tax_rate_bp, sum(bl.taxable_paise)::bigint AS taxable_paise,
                   sum(bl.tax_paise / 2)::bigint AS cgst_paise,
                   sum(bl.tax_paise - bl.tax_paise / 2)::bigint AS sgst_paise,
                   sum(bl.tax_paise)::bigint AS tax_paise
            FROM bill_lines bl JOIN v_bills b ON b.id = bl.bill_id
            WHERE NOT b.is_void AND {RANGE}
            GROUP BY bl.tax_rate_bp ORDER BY bl.tax_rate_bp""", prm)
        tax_rates = cur.fetchall()
        payments = _payments(cur, prm)
        cur.execute(f"""
            SELECT b.order_type, count(*) AS bills, sum(b.taxable_paise)::bigint AS net_sales_paise,
                   sum(b.total_paise)::bigint AS total_paise
            FROM v_bills b WHERE NOT b.is_void AND {RANGE} GROUP BY b.order_type ORDER BY b.order_type""", prm)
        order_types = cur.fetchall()
        cur.execute(f"""
            SELECT b.id::text AS bill_id, b.bill_number, b.created_at AS billed_at, b.voided_at, b.total_paise,
                   b.table_name, b.void_reason AS reason, vb.name AS voided_by, ap.name AS approved_by
            FROM v_bills b LEFT JOIN users vb ON vb.id = b.voided_by LEFT JOIN users ap ON ap.id = b.void_approved_by
            WHERE b.is_void AND {RANGE} ORDER BY b.bill_no""", prm)
        voids = cur.fetchall()
        cur.execute(f"""
            SELECT b.id::text AS bill_id, b.bill_number, b.created_at, b.discount_kind, b.discount_value,
                   b.discount_paise, b.subtotal_paise, b.discount_reason AS reason,
                   ap.name AS approved_by, cb.name AS created_by
            FROM v_bills b LEFT JOIN users ap ON ap.id = b.discount_approved_by LEFT JOIN users cb ON cb.id = b.created_by
            WHERE NOT b.is_void AND b.discount_paise > 0 AND {RANGE} ORDER BY b.bill_no""", prm)
        discounts = cur.fetchall()
        cur.execute(f"""
            SELECT coalesce(i.name, max(bl.item_name)) AS name, c.name AS category,
                   sum(bl.qty)::bigint AS qty, sum(bl.taxable_paise)::bigint AS net_sales_paise
            FROM bill_lines bl JOIN v_bills b ON b.id = bl.bill_id
            LEFT JOIN items i ON i.id = bl.item_id LEFT JOIN categories c ON c.id = i.category_id
            WHERE NOT b.is_void AND {RANGE}
            GROUP BY bl.item_id, i.name, c.name, c.sort_order
            ORDER BY c.sort_order NULLS LAST, net_sales_paise DESC""", prm)
        items = cur.fetchall()
        cur.execute(f"""
            SELECT coalesce(u.name, '?') AS name, count(*) AS bills, sum(b.taxable_paise)::bigint AS net_sales_paise
            FROM v_bills b LEFT JOIN users u ON u.id = b.created_by
            WHERE NOT b.is_void AND {RANGE} GROUP BY u.name ORDER BY net_sales_paise DESC""", prm)
        staff = cur.fetchall()
    return jsonable({"date": prm["df"], "timezone": "Asia/Kolkata", "client": client, "outlets": outlets,
                     "bill_range": rng, "kpis": kpis, "tax_rates": tax_rates, "payments": payments,
                     "order_types": order_types, "voids": voids, "discounts": discounts,
                     "items": items, "staff": staff})


@router.get("/reports/bills")
def bills(date_from: Optional[date] = None, date_to: Optional[date] = None, outlet_id: Optional[str] = None,
          q: Optional[str] = None, status: str = Query("all", pattern="^(all|valid|void|discounted)$"),
          method: Optional[str] = Query(None, pattern="^(cash|upi|card|online)$"),
          limit: int = Query(50, ge=1, le=500), offset: int = Query(0, ge=0),
          p: Principal = Depends(require_owner)):
    prm = _params(date_from, date_to, outlet_id)
    prm.update(q=f"%{q.strip()}%" if q and q.strip() else None, status=status, method=method,
               limit=limit, offset=offset)
    where = f"""{RANGE}
        AND (%(q)s::text IS NULL OR b.bill_number ILIKE %(q)s OR b.table_name ILIKE %(q)s)
        AND (%(status)s = 'all' OR (%(status)s = 'void' AND b.is_void) OR (%(status)s = 'valid' AND NOT b.is_void)
             OR (%(status)s = 'discounted' AND b.discount_paise > 0 AND NOT b.is_void))
        AND (%(method)s::text IS NULL OR EXISTS (SELECT 1 FROM payments pm WHERE pm.bill_id = b.id AND pm.method = %(method)s))"""
    with transaction(p.client_id) as cur:
        cur.execute(f"""SELECT count(*) AS count,
                               coalesce(sum(total_paise) FILTER (WHERE NOT is_void), 0)::bigint AS total_paise,
                               coalesce(sum(taxable_paise) FILTER (WHERE NOT is_void), 0)::bigint AS net_sales_paise
                        FROM v_bills b WHERE {where}""", prm)
        agg = cur.fetchone()
        cur.execute(f"""
            SELECT b.id::text, b.bill_number, b.bill_no, b.fy, b.created_at, b.table_name, b.order_type,
                   b.subtotal_paise, b.discount_paise, b.taxable_paise, b.cgst_paise, b.sgst_paise,
                   b.round_off_paise, b.total_paise, b.paid_paise, b.is_void, b.void_reason,
                   u.name AS created_by_name, o.covers,
                   (SELECT string_agg(DISTINCT pm.method, '+') FROM payments pm WHERE pm.bill_id = b.id) AS methods,
                   (SELECT count(*) FROM bill_lines bl WHERE bl.bill_id = b.id) AS line_count
            FROM v_bills b LEFT JOIN users u ON u.id = b.created_by LEFT JOIN orders o ON o.id = b.order_id
            WHERE {where}
            ORDER BY b.created_at DESC, b.bill_no DESC LIMIT %(limit)s OFFSET %(offset)s""", prm)
        rows = cur.fetchall()
    return jsonable({"date_from": prm["df"], "date_to": prm["dt"], "total": agg["count"],
                     "sum_total_paise": agg["total_paise"], "sum_net_sales_paise": agg["net_sales_paise"],
                     "limit": limit, "offset": offset, "bills": rows})


@router.get("/reports/bills/{bill_id}")
def bill_detail(bill_id: str, p: Principal = Depends(require_owner)):
    try:
        bill_id = parse_uuid(bill_id)
    except ValueError:
        raise HTTPException(400, "bill id must be a UUID")
    with transaction(p.client_id) as cur:
        cur.execute("""SELECT b.*, u.name AS created_by_name, da.name AS discount_approved_by_name,
                              o.covers, o.opened_at, ot.name AS outlet_name, ot.address AS outlet_address,
                              ot.gstin AS outlet_gstin, ot.phone AS outlet_phone, d.name AS device_name
                       FROM v_bills b LEFT JOIN users u ON u.id = b.created_by
                       LEFT JOIN users da ON da.id = b.discount_approved_by
                       LEFT JOIN orders o ON o.id = b.order_id LEFT JOIN outlets ot ON ot.id = b.outlet_id
                       LEFT JOIN devices d ON d.id = b.device_id
                       WHERE b.id = %s""", (bill_id,))
        bill = cur.fetchone()
        if not bill:
            raise HTTPException(404, "bill not found")
        cur.execute("""SELECT id::text, item_id::text, item_name, qty, unit_price_paise, tax_rate_bp, gross_paise,
                              discount_paise, taxable_paise, tax_paise
                       FROM bill_lines WHERE bill_id = %s ORDER BY gross_paise DESC, item_name""", (bill_id,))
        lines = cur.fetchall()
        cur.execute("""SELECT pm.id::text, pm.method, pm.amount_paise, pm.reference, pm.created_at, u.name AS created_by_name
                       FROM payments pm LEFT JOIN users u ON u.id = pm.created_by
                       WHERE pm.bill_id = %s ORDER BY pm.created_at""", (bill_id,))
        payments = cur.fetchall()
        cur.execute("""SELECT v.id::text, v.reason, v.created_at, vb.name AS voided_by, ap.name AS approved_by
                       FROM voids v LEFT JOIN users vb ON vb.id = v.voided_by LEFT JOIN users ap ON ap.id = v.approved_by
                       WHERE v.bill_id = %s""", (bill_id,))
        void = cur.fetchone()
        cur.execute("""SELECT a.id::text, a.action, a.created_at, u.name AS user_name, a.hash
                       FROM audit_log a LEFT JOIN users u ON u.id = a.user_id
                       WHERE a.entity = 'bills' AND a.entity_id = %s ORDER BY a.created_at""", (bill_id,))
        audit = cur.fetchall()
    return jsonable({"bill": bill, "lines": lines, "payments": payments, "void": void, "audit": audit})


@router.get("/audit/log")
def audit_log(date_from: Optional[date] = None, date_to: Optional[date] = None,
              device_id: Optional[str] = None, action: Optional[str] = None,
              limit: int = Query(100, ge=1, le=1000), offset: int = Query(0, ge=0),
              p: Principal = Depends(require_owner)):
    prm = _params(date_from, date_to, None)
    try:
        prm["device"] = parse_uuid(device_id) if device_id else None
    except ValueError:
        raise HTTPException(400, "device_id must be a UUID")
    prm.update(action=action or None, limit=limit, offset=offset)
    where = """a.created_at >= %(start)s AND a.created_at < %(end)s
               AND (%(device)s::uuid IS NULL OR a.device_id = %(device)s::uuid)
               AND (%(action)s::text IS NULL OR a.action = %(action)s)"""
    with transaction(p.client_id) as cur:
        cur.execute(f"SELECT count(*) AS n FROM audit_log a WHERE {where}", prm)
        total = cur.fetchone()["n"]
        cur.execute(f"""SELECT action, count(*) AS n FROM audit_log a WHERE {where} GROUP BY action ORDER BY n DESC""", prm)
        actions = cur.fetchall()
        cur.execute(f"""
            SELECT a.id::text, a.created_at, a.action, a.entity, a.entity_id, a.before_json, a.after_json,
                   a.prev_hash, a.hash, a.device_id::text, d.name AS device_name, u.name AS user_name, u.role AS user_role
            FROM audit_log a LEFT JOIN devices d ON d.id = a.device_id LEFT JOIN users u ON u.id = a.user_id
            WHERE {where} ORDER BY a.created_at DESC, a.id LIMIT %(limit)s OFFSET %(offset)s""", prm)
        rows = cur.fetchall()
    return jsonable({"total": total, "actions": actions, "entries": rows, "limit": limit, "offset": offset})


@router.get("/audit/verify")
def audit_verify(device_id: Optional[str] = None, p: Principal = Depends(require_owner)):
    """Verify the per-device hash chain. Without device_id, every device of the client is verified."""
    with transaction(p.client_id) as cur:
        if device_id:
            try:
                dev = parse_uuid(device_id)
            except ValueError:
                raise HTTPException(400, "device_id must be a UUID")
            cur.execute("SELECT id::text, name FROM devices WHERE id = %s", (dev,))
            devs = cur.fetchall()
            if not devs:
                raise HTTPException(404, "device not found")
        else:
            cur.execute("""SELECT d.id::text, d.name FROM devices d
                           WHERE EXISTS (SELECT 1 FROM audit_log a WHERE a.device_id = d.id) ORDER BY d.name""")
            devs = cur.fetchall()
        results = []
        for d in devs:
            r = verify_entries(load_device_entries(cur, d["id"]))
            results.append({"device_id": d["id"], "device_name": d["name"], **r})
    if device_id:
        return jsonable(results[0])
    return jsonable({"ok": all(r["ok"] for r in results), "devices": results})
