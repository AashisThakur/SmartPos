"""Per-device audit hash-chain verification (contract formula)."""
from __future__ import annotations

from typing import Any, Dict, List

from .util import audit_hash, iso


def entry_hash(e: Dict[str, Any]) -> str:
    created = e.get("created_at_raw") or iso(e["created_at"])
    return audit_hash(e["prev_hash"], str(e["id"]), e["action"], e["entity"], str(e["entity_id"]),
                      created, e.get("after_json"))


def verify_entries(entries: List[Dict[str, Any]]) -> Dict[str, Any]:
    """Walk the chain from GENESIS following prev_hash links.

    Detects: rows whose content no longer matches their hash, forks (two rows
    claiming the same predecessor) and orphans (rows whose predecessor is
    missing or was altered).
    """
    n = len(entries)
    if n == 0:
        return {"ok": True, "entries": 0, "verified": 0, "head_hash": None, "broken_at": None}
    by_prev: Dict[str, List[Dict[str, Any]]] = {}
    for e in entries:
        by_prev.setdefault(e["prev_hash"], []).append(e)
    order_index = {str(e["id"]): i for i, e in enumerate(entries)}  # entries come sorted by created_at

    def broken(e, reason, last_good=None):
        return {"ok": False, "entries": n, "verified": verified, "head_hash": last_hash,
                "broken_at": {"id": str(e["id"]), "index": order_index[str(e["id"])],
                              "created_at": iso(e["created_at"]), "action": e["action"],
                              "entity": e["entity"], "entity_id": str(e["entity_id"]), "reason": reason,
                              "last_good_id": last_good}}

    cur = "GENESIS"
    last_hash = None
    last_good = None
    verified = 0
    visited = set()
    while True:
        nxt = by_prev.get(cur, [])
        if not nxt:
            break
        if len(nxt) > 1:
            nxt = sorted(nxt, key=lambda e: order_index[str(e["id"])])
            return broken(nxt[1], "fork: two entries share the same prev_hash", last_good)
        e = nxt[0]
        if str(e["id"]) in visited:
            return broken(e, "cycle in chain", last_good)
        if entry_hash(e) != e["hash"]:
            return broken(e, "hash mismatch: entry was altered after it was written", last_good)
        visited.add(str(e["id"]))
        verified += 1
        last_good = str(e["id"])
        last_hash = cur = e["hash"]
    if verified < n:
        orphan = next(e for e in entries if str(e["id"]) not in visited)
        reason = ("first entry does not start at GENESIS" if verified == 0
                  else "prev_hash does not match any preceding entry (entry missing or altered before it)")
        return broken(orphan, reason, last_good)
    return {"ok": True, "entries": n, "verified": verified, "head_hash": last_hash, "broken_at": None}


def load_device_entries(cur, device_id: str) -> List[Dict[str, Any]]:
    cur.execute("""SELECT id::text, action, entity, entity_id, after_json, created_at, created_at_raw,
                          prev_hash, hash
                   FROM audit_log WHERE device_id = %s ORDER BY created_at, id""", (device_id,))
    return [dict(r) for r in cur.fetchall()]
