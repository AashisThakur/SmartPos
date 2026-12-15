"""Online orders (Zomato, Swiggy, WhatsApp) and the WhatsApp agents."""
import json
import uuid
from types import SimpleNamespace

import pytest

from app import agent
from tests.conftest import ITEMS, new_device


def _new_order(client, owner_h, channel="zomato"):
    r = client.post("/api/v1/demo/online-orders", json={"channel": channel}, headers=owner_h)
    assert r.status_code == 200, r.text
    return r.json()


def test_aggregator_order_flow_accept_once_ready_picked_up(client, owner_h, device_h):
    o = _new_order(client, owner_h)
    assert o["channel"] == "zomato" and o["status"] == "new" and o["paid_online"]
    assert o["external_id"].startswith("ZO-")
    # names, prices and GST come from the restaurant's own menu
    for line in o["items"]:
        menu = next(i for i in ITEMS.values() if i["id"] == line["item_id"])
        assert (line["name"], line["unit_price_paise"]) == (menu["name"], menu["price_paise"])
    assert o["total_paise"] % 100 == 0 and o["total_paise"] >= o["subtotal_paise"]

    listed = client.get("/api/v1/online-orders", headers=device_h).json()
    assert any(x["id"] == o["id"] for x in listed["orders"]) and listed["demo"] is True

    order_id = str(uuid.uuid4())
    r = client.post(f"/api/v1/online-orders/{o['id']}/accept", json={"order_id": order_id}, headers=device_h)
    assert r.status_code == 200, r.text
    assert (r.json()["status"], r.json()["order_id"]) == ("accepted", order_id)

    # a second counter is too late
    _, other_h = new_device(client, "Counter 2")
    r = client.post(f"/api/v1/online-orders/{o['id']}/accept", json={"order_id": str(uuid.uuid4())}, headers=other_h)
    assert r.status_code == 409

    for action in ("ready", "picked_up"):
        r = client.post(f"/api/v1/online-orders/{o['id']}/{action}", json={}, headers=device_h)
        assert r.status_code == 200, r.text
    done = r.json()
    assert done["status"] == "picked_up"
    assert [e["status"] for e in done["timeline"]] == ["new", "accepted", "ready", "picked_up"]
    assert "rider" in done["timeline"][2]["note"]


def test_accept_needs_a_counter_and_reject_needs_a_reason(client, owner_h, device_h):
    o = _new_order(client, owner_h, "swiggy")
    r = client.post(f"/api/v1/online-orders/{o['id']}/accept", json={"order_id": str(uuid.uuid4())}, headers=owner_h)
    assert r.status_code == 400
    assert client.post(f"/api/v1/online-orders/{o['id']}/reject", json={}, headers=device_h).status_code == 400
    r = client.post(f"/api/v1/online-orders/{o['id']}/reject", json={"reason": "Kitchen closing"}, headers=device_h)
    assert r.status_code == 200 and r.json()["reject_reason"] == "Kitchen closing"
    assert client.post(f"/api/v1/online-orders/{o['id']}/ready", json={}, headers=device_h).status_code == 409


def test_other_restaurants_cannot_see_orders_or_use_the_demo(client, owner_h, shk_owner_h, shk_device_h):
    o = _new_order(client, owner_h)
    assert client.post("/api/v1/demo/online-orders", json={"channel": "zomato"}, headers=shk_owner_h).status_code == 403
    assert client.get("/api/v1/demo/whatsapp/customer", headers=shk_owner_h).status_code == 403
    seen = client.get("/api/v1/online-orders", headers=shk_device_h).json()["orders"]
    assert all(x["id"] != o["id"] for x in seen)
    assert client.post(f"/api/v1/online-orders/{o['id']}/ready", json={}, headers=shk_device_h).status_code == 404


def test_menu_matching_understands_hinglish_quantities():
    menu = [{"id": i["id"], "name": i["name"], "name_hi": i.get("name_hi") or "", "price_paise": i["price_paise"],
             "tax_rate_bp": i["tax_rate_bp"], "is_veg": True, "category": ""} for i in ITEMS.values()]
    got = [(m["name"], q) for m, q in agent.match_items("2 dal baati aur ek chaas de do", menu)]
    assert got == [("Dal Baati Churma", 2), ("Masala Chaas", 1)]
    got = [(m["name"], q) for m, q in agent.match_items("teen bajre ki roti, 1 ghewar", menu)]
    assert got == [("Bajre ki Roti", 3), ("Ghewar", 1)]
    assert agent.match_items("मावा कचौरी 4", menu)[0][0]["name"] == "Mawa Kachori"
    assert agent.rupees(12345600) == "₹1,23,456" and agent.rupees(5050) == "₹50.50"


@pytest.fixture()
def no_ai(monkeypatch):
    monkeypatch.setattr(agent, "ai_enabled", lambda: False)


def test_whatsapp_customer_orders_without_ai_and_hears_back(client, owner_h, device_h, no_ai):
    client.post("/api/v1/demo/whatsapp/customer/reset", headers=owner_h)
    menu = client.post("/api/v1/demo/whatsapp/customer", json={"text": "Namaste, menu?"}, headers=owner_h).json()
    assert "Dal Baati Churma" in menu["replies"][0] and menu["ai"] is False
    cart = client.post("/api/v1/demo/whatsapp/customer", json={"text": "2 dal baati aur 1 chaas"}, headers=owner_h).json()
    assert "2 × *Dal Baati Churma*" in cart["replies"][0] and "Total: ₹599" in cart["replies"][0]
    placed = client.post("/api/v1/demo/whatsapp/customer", json={"text": "haan"}, headers=owner_h).json()
    assert "restaurant ko bhej diya" in placed["replies"][0]

    wa = next(o for o in client.get("/api/v1/online-orders", headers=device_h).json()["orders"]
              if o["channel"] == "whatsapp" and o["status"] == "new")
    assert wa["external_id"].startswith("WA-") and not wa["paid_online"] and wa["total_paise"] == 59900
    client.post(f"/api/v1/online-orders/{wa['id']}/accept", json={"order_id": str(uuid.uuid4())}, headers=device_h)
    transcript = client.get("/api/v1/demo/whatsapp/customer", headers=owner_h).json()["transcript"]
    assert transcript[-1]["from"] == "bot" and "confirm ho gaya" in transcript[-1]["text"]
    assert [m["from"] for m in transcript[:2]] == ["customer", "bot"]


def test_whatsapp_owner_asks_for_sales_without_ai(client, owner_h, no_ai):
    r = client.post("/api/v1/demo/whatsapp/owner", json={"text": "Is hafte ki sale kitni hui?"}, headers=owner_h)
    assert r.status_code == 200, r.text
    assert "Pichhle 7 din" in r.json()["replies"][0] and "Net sale" in r.json()["replies"][0]


class _Block(SimpleNamespace):
    def model_dump(self, **_):
        return {k: v for k, v in vars(self).items()}


class _FakeClaude:
    """Replays a scripted conversation: Claude fills the cart, then answers."""

    def __init__(self, item_id):
        self.calls = []
        self.script = [
            SimpleNamespace(stop_reason="tool_use", content=[
                _Block(type="tool_use", id="tu_1", name="update_cart",
                       input={"items": [{"item_id": item_id, "qty": 2, "note": "kam teekha"}]})]),
            SimpleNamespace(stop_reason="end_turn", content=[
                _Block(type="text", text="2 *Dal Baati Churma* cart mein. Total *₹546*. Confirm karein?")]),
        ]
        self.beta = SimpleNamespace(messages=SimpleNamespace(create=self._create))

    def _create(self, **kw):
        self.calls.append(json.loads(json.dumps(kw, default=str)))
        return self.script.pop(0)


def test_whatsapp_customer_with_claude_uses_the_cart_tool(client, owner_h, monkeypatch):
    fake = _FakeClaude(ITEMS["Dal Baati Churma"]["id"])
    monkeypatch.setattr(agent, "ai_enabled", lambda: True)
    monkeypatch.setattr(agent, "_claude", lambda: fake)
    client.post("/api/v1/demo/whatsapp/customer/reset", headers=owner_h)
    r = client.post("/api/v1/demo/whatsapp/customer", json={"text": "do dal baati, kam teekha"}, headers=owner_h)
    assert r.status_code == 200, r.text
    assert r.json()["replies"] == ["2 *Dal Baati Churma* cart mein. Total *₹546*. Confirm karein?"]

    first, second = fake.calls
    assert first["model"] == agent.MODEL and "Dal Baati Churma" in first["system"]
    assert {t["name"] for t in first["tools"]} == {"update_cart", "view_cart", "place_order", "order_status"}
    # the tool result went back with the cart and its total including GST
    result = second["messages"][-1]["content"][0]
    assert result["type"] == "tool_result" and result["tool_use_id"] == "tu_1" and not result["is_error"]
    cart = json.loads(result["content"])
    assert cart["items"][0]["qty"] == 2 and cart["items"][0]["note"] == "kam teekha" and cart["total"] == "₹546"


def test_claude_failure_falls_back_to_the_simple_engine(client, owner_h, monkeypatch):
    def boom(**_):
        raise RuntimeError("API down")
    monkeypatch.setattr(agent, "ai_enabled", lambda: True)
    monkeypatch.setattr(agent, "_claude", lambda: SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(create=boom))))
    r = client.post("/api/v1/demo/whatsapp/owner", json={"text": "aaj ki sale"}, headers=owner_h)
    assert r.status_code == 200 and "Net sale" in r.json()["replies"][0]
