# Online orders: Zomato, Swiggy and WhatsApp

What the demo shows, what it would take to go live, what it costs and what
can go wrong. Prices and rules were checked in December 2026; anything marked
*unverified* needs confirming before it goes into a quote.

## The demo

Everything below works today on the demo restaurant (code `MARWAR`).

1. Open the owner dashboard and press **Online orders** in the menu (or go to
   `/online-demo.html`).
2. Open the counter at `/pos/` in a second window or on the tablet, sign in as
   a cashier and go to **Online**.
3. Press **New Zomato order** or **New Swiggy order**, or order on the
   WhatsApp phone on the left of the demo page, e.g. "2 dal baati aur 1 chaas",
   then "haan".
4. The counter rings and shows the order. **Accept & send KOT** opens it as a
   takeaway order and prints the kitchen ticket, headed `ZOMATO ZO-482113`
   with the customer's note.
5. **Food ready**, then **Picked up**. The WhatsApp customer gets a message at
   each step; the demo board shows what Zomato or Swiggy would be told
   (accepted, rider on the way, picked up).
6. Settle the order as usual. Zomato and Swiggy orders offer **Paid on Zomato**
   as the payment, so nothing is collected at the counter; it shows as "Paid
   online" in reports.
7. Switch the phone to **Owner (Munim)** and ask "Aaj ki sale kitni hui?",
   "Zomato se kitne order aaye?", "Is hafte sabse zyada discount kisne diya?".

**AI on or off.** With `ANTHROPIC_API_KEY` set on the server, Claude answers
both chats (model `claude-opus-5-5`, changeable with `MARWAR_AI_MODEL`). Without
the key, or if the AI service fails, a simple keyword engine answers instead,
so the demo never breaks; the header of the demo page shows which one is
running. The AI only reads the menu and reports and creates online orders. It
cannot touch bills, payments or the audit log.

**What is simulated:** Zomato and Swiggy orders come from the buttons, not
from Zomato or Swiggy; the WhatsApp phone is a web page, not WhatsApp; riders
and online payments are made up; online orders use the restaurant's own menu
prices. Test orders can only be created for the demo restaurant
(`MARWAR_ONLINE_DEMO=all` allows every restaurant, `off` none).

### How it fits together

```
Zomato / Swiggy ──webhook──┐
WhatsApp (Meta) ──webhook──┼──► server: online_orders (new)
Demo buttons / phone ──────┘          │
                                      ▼  counter polls every 5–10 s
                         Counter: Accept ──► takeaway order + KOT (on the device)
                                      │      bill numbers stay on the device
                                      ▼
                     ready / picked up ──► customer on WhatsApp, or the aggregator
```

Accepting is atomic on the server, so two counters never both take an order.
The server never creates bills: bill numbering stays gap-free on the devices.

## Going live: what each channel needs

### WhatsApp ordering and the owner agent

- **Meta setup:** a Meta business account for Marwar POS, business
  verification, a Meta app with App Review for `whatsapp_business_messaging`
  and `whatsapp_business_management`, and registration as a Tech Provider.
  Restaurants connect their own number through Embedded Signup (build on v4;
  v2 and v3 were switched off in October 2026).
- **Per restaurant:** a WhatsApp number, a verified business (GST certificate,
  PAN or Udyam), an approved display name, and a card on file with Meta for
  message charges. A number already used in the WhatsApp Business app can be
  kept ("coexistence"), with limits: broadcast lists become read-only and
  catalog/orders in the app stop working. *Unverified for India.*
- **To build:** the webhook that receives messages and the call that sends
  replies (the agent itself is done); message templates for updates after the
  24-hour window; opt-in records; one owner number per restaurant for the
  Munim chat; a way for staff to take over a chat.
- **New numbers start at 250 customers a day**, rising to 2,000 after business
  verification, then automatically.

### Zomato and Swiggy

- **Zomato** has a self-serve POS developer platform (since September 2024):
  sign up, API documentation and live testing. Current eligibility rules and
  timelines were not public; ask during sign-up.
- **Swiggy** has no public POS programme that we found. Integrations go
  through Swiggy's partner team. *Unverified: contact Swiggy.*
- **Or go through a middleware** that already has both: UrbanPiper lists
  $119 per outlet a month (US price list); Indian pricing is reported at
  ₹3,000–6,000 a month (*unverified*). One integration covers both apps and
  more (ONDC, Magicpin).
- **To build either way:** the incoming-order webhook (the counter side is
  done), accept within the aggregator's time limit with auto-reject, menu sync
  (dishes, aggregator prices, switching a dish off when it runs out, opening
  hours), cancellations and refunds, rider status, and reconciliation of the
  weekly payout against our records.

## Costs

### For Marwar POS (one-time development)

Rough estimates for one developer, assuming the demo code is kept:

| Work | Estimate |
|---|---|
| WhatsApp live: Meta app and review, Embedded Signup, webhook, sending, templates, opt-in, staff takeover | 3–4 weeks, plus Meta review time |
| Zomato through its developer platform | 4–6 weeks, including their testing and sign-off |
| Swiggy direct | Unknown until Swiggy shares its process |
| Both through a middleware instead | 2–3 weeks |
| GST on aggregator orders (see below), aggregator payout report | 1 week |
| Menu sync to aggregators: prices, out-of-stock, hours | 2 weeks |

### Running costs per restaurant per month

Assumptions: 300 WhatsApp orders a month, 8 bot messages per order, owner asks
3 questions a day. Meta's rates are for India, before 18% GST, in effect since
October 2026. AI estimates are per token, not measured; ₹88 per US dollar.

| Item | Cost | Notes |
|---|---|---|
| WhatsApp service replies | First 1,000 a month free, then ₹0.115 each: about ₹160 for 2,400 messages | Customers writing to the restaurant is free |
| WhatsApp marketing (offers) | ₹0.86 per message | Only with the customer's opt-in |
| BSP instead of going direct (optional) | ₹1,500–3,000 a month plus a 10–26% markup per message | AiSensy, Interakt, WATI; Twilio adds $0.005 per message |
| AI for customer orders, Claude Opus 5.5 | About ₹7–25 per order, so ₹2,100–7,500 | Depends on menu size and prompt caching; Claude Sonnet 5.5 is about half, Claude Haiku 5.5 under ₹1 per order (needs testing for accuracy) |
| AI for the owner, Claude Opus 5.5 | About ₹5–7 per question, so ₹450–650 | |
| Zomato and Swiggy through middleware | ₹3,000–6,000 or about $119 per outlet | Not needed with a direct integration |
| Hosting | No change at this volume | |

**What it costs the restaurant on the aggregators** (their cost, but it shapes
what they will pay us): commission of 18–25% typically (reports range from 8%
to 35%), plus 18% GST on the commission, about 2% payment-gateway fee and
distance fees. A one-time onboarding fee is reported anywhere from free to
₹15,000 (*unverified*). ONDC commissions are reported at 10–11%, but its food
volumes are uncertain.

**Pricing idea:** WhatsApp ordering is the strongest pitch, because each order
that moves from Zomato to WhatsApp saves the restaurant 20% or more. A ₹1,000
order saved from commission pays for months of the add-on.

## Challenges and risks

- **GST on Zomato and Swiggy orders.** Since 1 January 2022 the aggregators
  collect and pay the 5% GST on restaurant food ordered through them
  (section 9(5) of the CGST Act). The restaurant must not charge it again.
  Today the counter adds GST to every bill, so aggregator orders need their
  own bill type and their own line in GST reports before going live.
- **Prices differ by channel.** Restaurants usually charge more on Zomato and
  Swiggy. The demo uses the counter's menu prices; live orders must keep the
  aggregator's prices and discounts.
- **Accept time limits.** Aggregators auto-cancel orders not accepted within a
  few minutes and penalise slow restaurants. The counter must ring loudly and
  keep ringing; the browser counter cannot ring when its tab is closed.
- **Internet at the counter.** Online orders need internet by nature. The
  counter keeps billing offline, but orders cannot arrive while it is offline.
- **Customer data.** Zomato shares a customer's phone number only with their
  consent (agreed with NRAI, reported November 2025 and March 2026); Swiggy
  was still negotiating. Under the DPDP Act (main duties from about May 2027)
  restaurants need clear consent before WhatsApp marketing, and an easy way to
  withdraw it.
- **Meta's AI rules.** Since 15 January 2026, general-purpose AI assistants are
  banned from the WhatsApp Business API; bots for one business's orders and
  support are allowed. Both agents stay strictly about the restaurant. Meta
  decides what counts as general-purpose.
- **AI mistakes.** The agent can only order dishes that are on the menu, at
  menu prices, and must confirm before placing an order; the restaurant
  accepts every order at the counter. Owner answers use only report numbers.
  Hindi, Hinglish and English conversations should still be tested with real
  customers before launch.
- **Two counters, one order:** handled; the second counter is told someone else
  took it.
- **Platform dependence.** Aggregator APIs and terms can change at short
  notice; a middleware reduces the work but adds a monthly fee and a third
  party.

## Suggested order

1. WhatsApp ordering live for the pilot restaurant: saves commission and has
   the clearest selling story.
2. Owner agent on WhatsApp, with the day-end summary every night.
3. GST handling for aggregator orders, then Zomato (or a middleware), then
   Swiggy.

## Sources

- Meta WhatsApp pricing, messaging limits, Tech Provider and coexistence
  documentation: developers.facebook.com (pages current December 2026); India
  rates from watsberry.com (1 October 2026).
- BSP prices: third-party comparisons, October 2026; Twilio's pricing page.
- Zomato POS developer platform: YourStory, September 2024.
- Commissions and fees: StartupTalky, Inc42 (2025–2026).
- ONDC: ondc.org; Outlook Business (2025).
- Zomato phone-number consent: Inc42 and Business Today, November 2025.
- DPDP Rules: YourStory, November 2025.
- Meta AI chatbot policy: respond.io (updated October 2026).
