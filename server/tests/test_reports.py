"""Report numbers vs. hand-computed values for a fixed business day (2025-02-10, FY 2024-25)."""
import pytest

from tests.conftest import USERS, change, ist, make_bill, new_id, payment, push

DAY = "2025-02-10"
FY = "2024-25"


@pytest.fixture(scope="module")
def day_bills(client, device_h):
    # B1 13:10 IST dine-in T1, 2 covers: Thali 380 + 2 x Butter Naan 60 = 500.00, GST 25.00 -> 525.00 (UPI)
    b1, c1 = make_bill(ist(2025, 2, 10, 13, 10), [("Marwari Thali", 1), ("Butter Naan", 2)], table="T1", covers=2,
                       fy=FY, created_by="Ravi")
    # B2 20:30 IST takeaway, 1 cover: 3 x Pyaaz Kachori 50 + 3 x Masala Chai 30 = 240.00, 10% off -> 216.00,
    #    tax 6.75 + 4.05 -> cgst 5.39 / sgst 5.41, raw 226.80 -> 227.00 (round +0.20) (cash)
    b2, c2 = make_bill(ist(2025, 2, 10, 20, 30), [("Pyaaz Kachori", 3), ("Masala Chai", 3)], order_type="takeaway",
                       covers=1, fy=FY, created_by="Pooja", discount=("percent", 1000), approved_by="Meena",
                       reason="Regular customer")
    # B3 21:00 IST Laal Maas 420 + 21 GST = 441.00 -> voided
    b3, c3 = make_bill(ist(2025, 2, 10, 21, 0), [("Laal Maas", 1)], table="C1", covers=2, fy=FY, created_by="Ravi")
    # B4 00:10 IST on the 11th = 18:40 UTC on the 10th: must land on the next IST business day
    b4, c4 = make_bill(ist(2025, 2, 11, 0, 10), [("Ghewar", 1)], fy=FY, created_by="Ravi")
    void = change("voids", {"id": new_id(), "client_id": b3["client_id"], "bill_id": b3["id"],
                            "reason": "Wrong table billed", "voided_by": USERS["Ravi"]["id"],
                            "approved_by": USERS["Meena"]["id"], "device_id": b3["device_id"],
                            "created_at": "2025-02-10T15:35:00.000Z"})
    changes = c1 + c2 + c3 + c4 + [payment(b1, "upi"), payment(b2, "cash", by="Pooja"), void, payment(b4, "card")]
    r = push(client, device_h, changes)
    assert r["rejected"] == []
    assert (b1["total_paise"], b2["total_paise"], b3["total_paise"]) == (52500, 22700, 44100)
    return b1, b2, b3, b4


def test_summary_kpis(client, owner_h, day_bills):
    s = client.get("/api/v1/reports/summary", params={"date_from": DAY, "date_to": DAY}, headers=owner_h).json()
    k = s["kpis"]
    assert k["bills"] == 2
    assert k["gross_sales_paise"] == 74000
    assert k["discount_paise"] == 2400
    assert k["net_sales_paise"] == 71600
    assert (k["cgst_paise"], k["sgst_paise"], k["gst_paise"]) == (1789, 1791, 3580)
    assert k["round_off_paise"] == 20
    assert k["total_paise"] == 75200
    assert k["covers"] == 3
    assert k["avg_bill_paise"] == 35800
    assert (k["void_count"], k["void_amount_paise"]) == (1, 44100)
    assert k["discounted_bills"] == 1
    pay = {p["method"]: p["amount_paise"] for p in s["payments"]}
    assert pay == {"upi": 52500, "cash": 22700, "card": 0, "online": 0}
    assert s["daily"] == [{"date": DAY, "net_sales_paise": 71600, "total_paise": 75200, "bills": 2}]
    hours = {h["hour"]: h["net_sales_paise"] for h in s["hourly"] if h["net_sales_paise"]}
    assert hours == {13: 50000, 20: 21600}
    assert s["top_items"][0]["name"] == "Marwari Thali" and s["top_items"][0]["net_sales_paise"] == 38000
    assert {i["name"] for i in s["top_items"]} == {"Marwari Thali", "Pyaaz Kachori", "Butter Naan", "Masala Chai"}
    assert s["top_items_by_qty"][0]["qty"] == 3
    staff = {x["name"]: (x["bills"], x["net_sales_paise"]) for x in s["staff"]}
    assert staff == {"Ravi": (1, 50000), "Pooja": (1, 21600)}
    cats = {c["name"]: c["net_sales_paise"] for c in s["categories"]}
    assert cats == {"Rajasthani Thali & Mains": 38000, "Starters": 13500, "Breads": 12000, "Beverages": 8100}
    assert sum(cats.values()) == k["net_sales_paise"]


def test_summary_range_and_previous_period(client, owner_h, day_bills):
    s = client.get("/api/v1/reports/summary", params={"date_from": "2025-02-11", "date_to": "2025-02-11"},
                   headers=owner_h).json()
    assert s["kpis"]["bills"] == 1 and s["kpis"]["net_sales_paise"] == 12000  # the 00:10 IST bill
    assert s["previous"]["kpis"]["net_sales_paise"] == 71600
    s = client.get("/api/v1/reports/summary", params={"date_from": "2025-02-09", "date_to": "2025-02-11"},
                   headers=owner_h).json()
    assert [d["bills"] for d in s["daily"]] == [0, 2, 1]
    assert client.get("/api/v1/reports/summary", params={"date_from": "2025-02-11", "date_to": "2025-02-10"},
                      headers=owner_h).status_code == 400


def test_eod(client, owner_h, day_bills):
    b1, b2, b3, _ = day_bills
    e = client.get("/api/v1/reports/eod", params={"date": DAY}, headers=owner_h).json()
    assert e["bill_range"]["all_bills"] == 3
    assert e["bill_range"]["first_bill_number"] == b1["bill_number"]
    assert e["bill_range"]["last_bill_number"] == b3["bill_number"]
    assert e["kpis"]["total_paise"] == 75200
    assert e["tax_rates"] == [{"tax_rate_bp": 500, "taxable_paise": 71600, "cgst_paise": 1789, "sgst_paise": 1791,
                               "tax_paise": 3580}]
    assert len(e["voids"]) == 1
    v = e["voids"][0]
    assert (v["bill_number"], v["reason"], v["voided_by"], v["approved_by"], v["total_paise"]) == \
        (b3["bill_number"], "Wrong table billed", "Ravi", "Meena", 44100)
    assert len(e["discounts"]) == 1
    d = e["discounts"][0]
    assert (d["discount_paise"], d["reason"], d["approved_by"], d["created_by"]) == (2400, "Regular customer",
                                                                                    "Meena", "Pooja")
    assert {o["order_type"]: o["bills"] for o in e["order_types"]} == {"dine_in": 1, "takeaway": 1}
    assert sum(i["net_sales_paise"] for i in e["items"]) == 71600


def test_bill_register_and_detail(client, owner_h, day_bills):
    b1, b2, b3, _ = day_bills
    p = {"date_from": DAY, "date_to": DAY}
    reg = client.get("/api/v1/reports/bills", params=p, headers=owner_h).json()
    assert reg["total"] == 3 and reg["sum_total_paise"] == 75200
    assert [b["bill_number"] for b in reg["bills"]] == [b3["bill_number"], b2["bill_number"], b1["bill_number"]]
    assert reg["bills"][0]["is_void"] is True
    assert client.get("/api/v1/reports/bills", params={**p, "status": "void"}, headers=owner_h).json()["total"] == 1
    assert client.get("/api/v1/reports/bills", params={**p, "method": "cash"}, headers=owner_h).json()["total"] == 1
    assert client.get("/api/v1/reports/bills", params={**p, "q": b1["bill_number"][-6:]},
                      headers=owner_h).json()["total"] == 1
    page = client.get("/api/v1/reports/bills", params={**p, "limit": 1, "offset": 1}, headers=owner_h).json()
    assert [b["id"] for b in page["bills"]] == [b2["id"]]
    d = client.get(f"/api/v1/reports/bills/{b2['id']}", headers=owner_h).json()
    assert d["bill"]["total_paise"] == 22700 and d["bill"]["is_void"] is False and d["void"] is None
    assert sorted(l["discount_paise"] for l in d["lines"]) == [900, 1500]
    assert d["payments"][0]["method"] == "cash" and d["bill"]["discount_approved_by_name"] == "Meena"
    d3 = client.get(f"/api/v1/reports/bills/{b3['id']}", headers=owner_h).json()
    assert d3["void"]["reason"] == "Wrong table billed" and d3["void"]["approved_by"] == "Meena"
    assert client.get(f"/api/v1/reports/bills/{new_id()}", headers=owner_h).status_code == 404
