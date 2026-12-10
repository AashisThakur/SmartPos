"""Bill maths — must be bit-for-bit identical to the device (SYNC_CONTRACT.md).

All amounts are integer paise, all rates integer basis points. No floats anywhere.

1. gross = qty * unit_price_paise per line; subtotal = sum(gross)
2. discount: percent -> round_half_up(subtotal * bp / 10000); flat -> value; capped at subtotal
3. allocate discount to lines proportionally to gross using largest remainder
   (ties broken by line order: earlier line first)
4. per line: taxable = gross - line_discount; tax = round_half_up(taxable * tax_rate_bp / 10000)
5. cgst = sum(floor(tax / 2)); sgst = sum(tax) - cgst
6. raw = taxable_total + cgst + sgst; total = raw rounded to nearest 100 (half up);
   round_off = total - raw
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable, List, Optional, Sequence


def round_half_up(numerator: int, denominator: int) -> int:
    """Round numerator/denominator to the nearest integer, halves away from zero."""
    if denominator <= 0:
        raise ValueError("denominator must be positive")
    if numerator >= 0:
        return (2 * numerator + denominator) // (2 * denominator)
    return -((2 * -numerator + denominator) // (2 * denominator))


def fy_for(year: int, month: int) -> str:
    """Indian financial year label (April–March), e.g. 2026-12 -> '2026-27'."""
    start = year if month >= 4 else year - 1
    return f"{start}-{(start + 1) % 100:02d}"


def format_bill_number(prefix: str, fy: str, bill_no: int) -> str:
    return f"{prefix}/{fy}/{bill_no:06d}"


@dataclass
class LineIn:
    qty: int
    unit_price_paise: int
    tax_rate_bp: int


@dataclass
class LineOut:
    qty: int
    unit_price_paise: int
    tax_rate_bp: int
    gross_paise: int
    discount_paise: int
    taxable_paise: int
    tax_paise: int


@dataclass
class BillTotals:
    subtotal_paise: int
    discount_paise: int
    taxable_paise: int
    cgst_paise: int
    sgst_paise: int
    round_off_paise: int
    total_paise: int
    lines: List[LineOut] = field(default_factory=list)


def discount_amount(subtotal: int, kind: str, value: int) -> int:
    if kind == "none" or kind is None:
        return 0
    if value < 0:
        raise ValueError("discount value must be >= 0")
    if kind == "percent":
        if value > 10000:
            raise ValueError("percent discount above 100%")
        d = round_half_up(subtotal * value, 10000)
    elif kind == "flat":
        d = value
    else:
        raise ValueError(f"unknown discount kind {kind!r}")
    return min(d, subtotal)


def allocate(total: int, weights: Sequence[int]) -> List[int]:
    """Largest-remainder allocation of `total` proportionally to `weights`.

    Parts always sum exactly to `total`. Ties on the remainder go to the
    earlier index.
    """
    s = sum(weights)
    if total == 0 or s == 0:
        return [0] * len(weights)
    floors = [total * w // s for w in weights]
    rems = [total * w % s for w in weights]
    left = total - sum(floors)
    order = sorted(range(len(weights)), key=lambda i: (-rems[i], i))
    for i in order[:left]:
        floors[i] += 1
    return floors


def compute_bill(lines: Iterable[LineIn], discount_kind: str = "none", discount_value: int = 0) -> BillTotals:
    lines = list(lines)
    for ln in lines:
        if ln.qty <= 0:
            raise ValueError("qty must be positive")
        if ln.unit_price_paise < 0:
            raise ValueError("unit price must be >= 0")
        if not 0 <= ln.tax_rate_bp <= 10000:
            raise ValueError("tax rate out of range")
    gross = [ln.qty * ln.unit_price_paise for ln in lines]
    subtotal = sum(gross)
    disc = discount_amount(subtotal, discount_kind or "none", int(discount_value or 0))
    parts = allocate(disc, gross)
    out: List[LineOut] = []
    cgst = 0
    tax_total = 0
    for ln, g, d in zip(lines, gross, parts):
        taxable = g - d
        tax = round_half_up(taxable * ln.tax_rate_bp, 10000)
        cgst += tax // 2
        tax_total += tax
        out.append(LineOut(ln.qty, ln.unit_price_paise, ln.tax_rate_bp, g, d, taxable, tax))
    sgst = tax_total - cgst
    taxable_total = subtotal - disc
    raw = taxable_total + cgst + sgst
    total = round_half_up(raw, 100) * 100
    return BillTotals(subtotal, disc, taxable_total, cgst, sgst, total - raw, total, out)


# ---------------------------------------------------------------------------
# Validation of a bill pushed by a device (order of lines is unknown to the
# server, so the discount allocation is checked order-independently).
# ---------------------------------------------------------------------------
BILL_FIELDS = ("subtotal_paise", "discount_paise", "taxable_paise", "cgst_paise",
               "sgst_paise", "round_off_paise", "total_paise")


def validate_bill(bill: dict, lines: Sequence[dict]) -> Optional[str]:
    """Return None if `bill` + `lines` obey the contract maths, else an error string."""
    if not lines:
        return "bill has no bill_lines (push a bill and its lines in the same batch)"
    try:
        for ln in lines:
            q, up, rate = int(ln["qty"]), int(ln["unit_price_paise"]), int(ln["tax_rate_bp"])
            g = q * up
            if int(ln["gross_paise"]) != g:
                return f"line {ln.get('id')}: gross_paise {ln['gross_paise']} != qty*unit_price {g}"
            d = int(ln.get("discount_paise") or 0)
            if not 0 <= d <= g:
                return f"line {ln.get('id')}: discount_paise out of range"
            if int(ln["taxable_paise"]) != g - d:
                return f"line {ln.get('id')}: taxable_paise != gross - discount"
            t = round_half_up((g - d) * rate, 10000)
            if int(ln["tax_paise"]) != t:
                return f"line {ln.get('id')}: tax_paise {ln['tax_paise']} != expected {t}"
        gross = [int(ln["gross_paise"]) for ln in lines]
        subtotal = sum(gross)
        expected_disc = discount_amount(subtotal, bill.get("discount_kind") or "none",
                                        int(bill.get("discount_value") or 0))
        line_disc = [int(ln.get("discount_paise") or 0) for ln in lines]
        if sum(line_disc) != expected_disc:
            return f"line discounts sum to {sum(line_disc)}, expected {expected_disc}"
        # largest-remainder check, independent of line order
        if subtotal > 0 and expected_disc > 0:
            floors = [expected_disc * g // subtotal for g in gross]
            rems = [expected_disc * g % subtotal for g in gross]
            bumped = []
            for i, d in enumerate(line_disc):
                if d not in (floors[i], floors[i] + 1):
                    return f"line discount {d} is not a largest-remainder share"
                if d == floors[i] + 1:
                    bumped.append(i)
            if bumped:
                min_bumped = min(rems[i] for i in bumped)
                max_unbumped = max((rems[i] for i in range(len(gross)) if i not in bumped), default=-1)
                if max_unbumped > min_bumped:
                    return "discount allocation does not follow largest-remainder rule"
        taxes = [int(ln["tax_paise"]) for ln in lines]
        cgst = sum(t // 2 for t in taxes)
        sgst = sum(taxes) - cgst
        taxable = subtotal - expected_disc
        raw = taxable + cgst + sgst
        total = round_half_up(raw, 100) * 100
        expected = dict(subtotal_paise=subtotal, discount_paise=expected_disc, taxable_paise=taxable,
                        cgst_paise=cgst, sgst_paise=sgst, round_off_paise=total - raw, total_paise=total)
    except (KeyError, TypeError, ValueError) as e:
        return f"invalid bill data: {e}"
    for k, v in expected.items():
        if int(bill.get(k) if bill.get(k) is not None else -10**18) != v:
            return f"{k} {bill.get(k)} != recomputed {v}"
    return None
