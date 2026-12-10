import random

import pytest

from app.billmath import (LineIn, allocate, compute_bill, discount_amount, format_bill_number, fy_for,
                          round_half_up, validate_bill)


def as_payload(res, kind="none", value=0):
    bill = dict(subtotal_paise=res.subtotal_paise, discount_kind=kind, discount_value=value,
                discount_paise=res.discount_paise, taxable_paise=res.taxable_paise, cgst_paise=res.cgst_paise,
                sgst_paise=res.sgst_paise, round_off_paise=res.round_off_paise, total_paise=res.total_paise)
    lines = [dict(id=str(i), qty=l.qty, unit_price_paise=l.unit_price_paise, tax_rate_bp=l.tax_rate_bp,
                  gross_paise=l.gross_paise, discount_paise=l.discount_paise, taxable_paise=l.taxable_paise,
                  tax_paise=l.tax_paise) for i, l in enumerate(res.lines)]
    return bill, lines


@pytest.mark.parametrize("n,d,expected", [(5, 10, 1), (4, 10, 0), (15, 10, 2), (25, 10, 3), (0, 7, 0),
                                          (-5, 10, -1), (12500, 1000, 13), (12499, 1000, 12)])
def test_round_half_up(n, d, expected):
    assert round_half_up(n, d) == expected


def test_odd_paise_cgst_sgst_split():
    # 101.00 at 5% -> tax 505 paise: CGST gets the floor, SGST the extra paisa
    r = compute_bill([LineIn(1, 10100, 500)])
    assert r.lines[0].tax_paise == 505
    assert (r.cgst_paise, r.sgst_paise) == (252, 253)
    assert r.taxable_paise + r.cgst_paise + r.sgst_paise == 10605
    assert (r.total_paise, r.round_off_paise) == (10600, -5)


def test_rounding_half_up_to_rupee():
    r = compute_bill([LineIn(1, 1000, 500)])          # 10.00 + 0.50 = 10.50 -> 11.00
    assert (r.total_paise, r.round_off_paise) == (1100, 50)
    r = compute_bill([LineIn(1, 2990, 0)])            # 29.90 -> 30.00
    assert (r.total_paise, r.round_off_paise) == (3000, 10)
    r = compute_bill([LineIn(1, 2949, 0)])            # 29.49 -> 29.00
    assert (r.total_paise, r.round_off_paise) == (2900, -49)


def test_percent_discount_rounds_half_up_and_flat_is_capped():
    assert discount_amount(125, "percent", 1000) == 13     # 12.5 -> 13
    assert discount_amount(124, "percent", 1000) == 12
    assert discount_amount(5000, "flat", 9000) == 5000     # capped at subtotal
    assert discount_amount(5000, "none", 1234) == 0


def test_discount_allocation_sums_exactly_largest_remainder():
    assert allocate(100, [100, 100, 100]) == [34, 33, 33]  # tie -> earlier line
    assert allocate(10, [1, 1, 1]) == [4, 3, 3]
    assert allocate(7, [50, 30, 20]) == [4, 2, 1]          # 3.5, 2.1, 1.4 -> remainders .5 .1 .4
    parts = allocate(999, [333, 1, 7777, 12345, 5])
    assert sum(parts) == 999


def test_bill_with_discount_allocation():
    # Kachori 3x50 + Chai 3x30, 10% off
    r = compute_bill([LineIn(3, 5000, 500), LineIn(3, 3000, 500)], "percent", 1000)
    assert r.subtotal_paise == 24000 and r.discount_paise == 2400
    assert [l.discount_paise for l in r.lines] == [1500, 900]
    assert [l.tax_paise for l in r.lines] == [675, 405]
    assert (r.cgst_paise, r.sgst_paise) == (539, 541)
    assert (r.total_paise, r.round_off_paise) == (22700, 20)


def test_mixed_tax_rates_per_line_split():
    # tax 5 (5%) and 9 (18%): cgst = floor(5/2)+floor(9/2) = 6, sgst = 14-6 = 8 (not 7/7)
    r = compute_bill([LineIn(1, 100, 500), LineIn(1, 50, 1800)])
    assert [l.tax_paise for l in r.lines] == [5, 9]
    assert (r.cgst_paise, r.sgst_paise) == (6, 8)
    assert r.total_paise == 200 and r.round_off_paise == 200 - 164


def test_validate_bill_accepts_any_line_order_and_rejects_tampering():
    res = compute_bill([LineIn(1, 333, 500), LineIn(2, 333, 1200), LineIn(1, 334, 0)], "flat", 100)
    bill, lines = as_payload(res, "flat", 100)
    assert validate_bill(bill, lines) is None
    assert validate_bill(bill, list(reversed(lines))) is None
    bad = dict(bill, total_paise=bill["total_paise"] + 100)
    assert "total_paise" in validate_bill(bad, lines)
    moved = [dict(l) for l in lines]
    # move one paisa of discount between lines (sum unchanged) -> still caught
    moved[0]["discount_paise"] += 1; moved[0]["taxable_paise"] -= 1
    moved[1]["discount_paise"] -= 1; moved[1]["taxable_paise"] += 1
    assert validate_bill(bill, moved) is not None
    assert validate_bill(bill, []) is not None


def test_random_bills_invariants():
    rng = random.Random(42)
    for _ in range(500):
        lines = [LineIn(rng.randint(1, 5), rng.randint(0, 60000), rng.choice([0, 500, 1200, 1800, 2800]))
                 for _ in range(rng.randint(1, 8))]
        kind = rng.choice(["none", "percent", "flat"])
        value = {"none": 0, "percent": rng.randint(0, 10000), "flat": rng.randint(0, 300000)}[kind]
        r = compute_bill(lines, kind, value)
        assert sum(l.discount_paise for l in r.lines) == r.discount_paise <= r.subtotal_paise
        assert r.taxable_paise == sum(l.taxable_paise for l in r.lines)
        assert r.cgst_paise + r.sgst_paise == sum(l.tax_paise for l in r.lines)
        assert r.total_paise % 100 == 0 and -50 <= r.round_off_paise <= 50
        bill, payload_lines = as_payload(r, kind, value)
        rng.shuffle(payload_lines)
        assert validate_bill(bill, payload_lines) is None


def test_fy_and_bill_number():
    assert fy_for(2026, 12) == "2026-27"
    assert fy_for(2027, 3) == "2026-27"
    assert fy_for(2027, 4) == "2027-28"
    assert fy_for(2099, 4) == "2099-00"
    assert format_bill_number("MRW", "2026-27", 123) == "MRW/2026-27/000123"
