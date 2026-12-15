# Roadmap

Status on 11 Dec 2026. The demo is complete and a new restaurant can be set up
end to end. What remains before the first paying restaurant is mostly hardware,
payments, legal bill details and production hosting: roughly two weeks of work.

Legend: ✅ done · 🟡 partly done · ⏳ to do

## Done

### Counter app: daily flow

| | Feature | Notes |
|---|---|---|
| ✅ | PIN sign-in: tap your name, enter a 4-digit PIN | Each role sees only its own screens |
| ✅ | Floor plan by area | Busy tables show amount, guests and time seated |
| ✅ | Dine-in and takeaway orders | Category filter; search in English or Hindi |
| ✅ | KOT (kitchen ticket) | Numbered per device per day; unsent items go automatically when billing |
| ✅ | Cancelling an item already sent to the kitchen | Manager PIN and reason; audited |
| ✅ | Discount (percent or flat) | Reason and manager approval required |
| ✅ | Payment by UPI, cash (change calculated) or card | 🟡 The UPI QR is a demo code |
| ✅ | GST at 0, 5, 12 or 18 %, CGST/SGST split, round-off | Exact to the paisa; the server re-checks every bill |
| ✅ | Receipt preview, reprint marked "DUPLICATE" | Prints GSTIN and FSSAI number |
| ✅ | Voiding a bill | Manager PIN and reason; the bill stays on record marked VOID |
| ✅ | Hindi and English throughout | Switch at any time |

### Management

| | Feature |
|---|---|
| ✅ | Staff: add, change name, role or PIN, switch off; per-role permissions; PINs never recorded |
| ✅ | Menu: add and edit dishes and categories, prices with history, switch off instead of delete |
| ✅ | Menu import: paste from Excel, Google Sheets or CSV, with a preview before importing |
| ✅ | Tables: add by area (several at once), rename, switch off; busy tables protected |
| ✅ | Restaurant details: name, address, phone, GSTIN (checked), FSSAI, bill prefix (owner only) |
| ✅ | Owner dashboard in the app: sales trend, hours, payment split, top dishes, staff, categories |
| ✅ | End-of-day report, printable |
| ✅ | Audit log with a tamper check |

### Data you can trust

| | Feature |
|---|---|
| ✅ | Bills cannot be changed or deleted, on the device and on the server |
| ✅ | Hash-chained audit log: editing or deleting an entry is detected |
| ✅ | Gap-free bill numbers per outlet and financial year, even offline |
| ✅ | Each restaurant's data separated by database row-level security |

### Offline and sync

| | Feature |
|---|---|
| ✅ | Billing with no internet; each device holds at least 5 days of bill numbers |
| ✅ | Changes queued and sent when online; retries never duplicate |
| ✅ | Shared running tables: every counter sees busy tables within about 10 seconds |
| ✅ | Warning after 4 days without syncing |

### Onboarding, platforms and hosting

| | Feature |
|---|---|
| ✅ | Admin page (`/admin`): create a restaurant, outlet and first owner; counter link and welcome message; new counter key; list with activity |
| ✅ | A counter joins a restaurant from one link; demo data is replaced safely |
| ✅ | A separate counter key for each restaurant |
| ✅ | Android APK (debug-signed; not yet tried on a real phone) |
| ✅ | Counter app in the browser at `/pos` |
| ✅ | Owner web dashboard |
| ✅ | Free hosting on Render and Neon with 60 days of demo data |
| ✅ | Phone layout: bottom navigation, order behind a total bar, full-screen payment (tablets and PCs keep the side menu) |
| ✅ | Printing from the browser counter: straight to Epson network printers (ePOS, tested on a real Epson TM), or through the print window with Hindi and ₹; test print; a failed KOT print is always shown with Retry |
| ✅ | Online orders demo: test Zomato and Swiggy orders and a WhatsApp ordering phone (`/online-demo.html`); the counter accepts, prints the KOT, marks ready and picked up; WhatsApp customers hear back at each step; an owner WhatsApp agent answers sales questions. Claude answers when `ANTHROPIC_API_KEY` is set. Costs and challenges in [ONLINE_ORDERS.md](ONLINE_ORDERS.md) |
| ✅ | Kitchen display: KOTs from every counter on a kitchen tablet, TV or browser, with a running timer that turns amber, then red; tap a dish when it is cooked or Ready for the whole ticket; recall; a station shows only its categories; the counter gets a "food ready" message, a Ready chip on the table and Served on the order; finishing a Zomato, Swiggy or WhatsApp order marks it ready for the customer. Kitchen mode needs no sign-in; a manager PIN leaves it |
| ✅ | Inventory: raw materials (kg, litre or pieces) and counted dishes (cakes, sweets by the piece, bottled drinks); a dish can use a recipe; bills take stock off when settled and voids put it back; purchases with cost and supplier, batches made (using their recipe), wastage with a reason, counts that record the difference; low-stock list and a badge on Stock; a counted dish can stop selling at 0 ("Sold out" and "6 left" on the counter); stock value at the last purchase price. Every change is an insert-only stock move; the server keeps the totals |
| ✅ | Tests: 75 app, 81 server, plus an end-to-end test |
| 🟡 | Windows build exists in the code but was never built or tested |

### The flow that works today

```
You (admin)            Owner                    Captain / Cashier           Owner
create restaurant ──►  opens counter link  ──►  open table, add dishes ──►  web dashboard:
send welcome msg       imports menu, adds       send KOT, bill with         sales, bills,
                       tables and staff         discount, UPI/cash/card     day end, staff,
                                                                            audit log
        └─────────── everything syncs through the server; billing works offline ───────────┘
```

## Before the first paying restaurant (P0)

| # | Item | Status | Why it matters |
|---|---|---|---|
| 1 | Add dishes, categories and tables in the app; menu import | ✅ Done | A restaurant can set itself up |
| 2 | Set up a new restaurant (GSTIN, FSSAI, address, bill prefix, first owner) | ✅ Done | Clients can be onboarded |
| 3 | Real hardware: Android tablet and thermal printer; Bluetooth and USB printing | 🟡 Browser prints to a real Epson TM by IP; LAN printing from the apps; test print | Android app not yet tried on the real printer; no kitchen printer or cash drawer yet |
| 4 | GST-compliant bill: SAC 996331, tax summary, place of supply; Hindi printing as an image | 🟡 GSTIN, FSSAI and "TAX INVOICE" print | Legal requirement for the restaurant |
| 5 | Real UPI: QR with the restaurant's UPI ID and the bill amount | ⏳ | The demo QR cannot take payments. Automatic payment confirmation needs a payment gateway |
| 6 | Production hosting: always-on plan (about ₹600–1,500 a month), daily backups, own domain, error alerts | ⏳ | Free hosting sleeps, has limits and no backups |
| 7 | Security: demo mode off, lock after wrong PINs, lost-device lock-out, per-person admin accounts | 🟡 Separate counter keys done | Today `?demo=1` signs anyone into the demo restaurant |
| 8 | Server-side block on billing the same table twice | ⏳ | Closes the 10-second window between counters |
| 9 | Split bills and split payments (part cash, part UPI) | ⏳ | Very common at restaurant counters |
| 10 | Move and merge tables, move items between tables | ⏳ | An everyday request for captains |

## First few months (P1)

| Item |
|---|
| Shift and cash drawer: opening cash, cash in and out, closing count |
| Optional service charge; packaging and parcel charges (service charge must be optional by law) |
| GST report export (GSTR-1 summary) and Excel export for the accountant |
| Device management: see counters, rename, retire lost ones |
| Play Store release: signing key, app ID, automatic updates |
| Windows build tested on a real PC |
| Staff list and restaurant details on the web dashboard |
| PIN reset for a restaurant with only one owner |
| Several outlets per restaurant |
| Privacy policy and terms; DPDP Act compliance if customer phone numbers are stored |
| Keep GST records for about 6 years |

## Later (P2)

Live Swiggy, Zomato and WhatsApp orders (the demo is built; see
[ONLINE_ORDERS.md](ONLINE_ORDERS.md) for the work, costs and the GST rule for
aggregator orders), customer loyalty, QR menu ordering at the table.
Inventory next steps: food cost per dish and food cost % in the owner
reports, expected vs counted per item over a period, stock on the web
dashboard, low-stock questions for Munim on WhatsApp, purchase units (a
25 kg bag), suppliers and purchase orders, batches and expiry dates. Kitchen display next steps: a printer per station,
average cooking time per dish in the owner reports, an option to stop
printing KOTs once the kitchen trusts the screen, and an Android setting to
keep the tablet screen on (the browser already does).

## Known gaps

- Duplicate dish, category and table names are only checked on the device. Two
  counters adding the same new dish while both are offline end up with two.
- Two counters editing the same running table within about 10 seconds: the
  later change wins.
- Changing the counter key: connected counters keep working until their sign-in
  expires (90 days), then need the new link.

## What sets Marwar POS apart

### Already built

| Feature | Why it is unusual |
|---|---|
| Tamper-evident audit log | Most Indian POS products let owners or staff edit or delete entries without a trace |
| Bills nobody can edit, not even the owner | Mistakes are voided with a reason; strong protection against cashier fraud |
| Gap-free bill numbers offline for days | Many products need internet for numbering or leave gaps, which worry GST auditors |
| Every discount and void tied to a person | Manager PIN and reason, shown in staff reports |
| Hindi-first interface | Hindi dish names and Hindi search, for Tier-2 and Tier-3 towns |
| One app on Android, Windows and the browser | A new counter is set up from one link |
| Menu from Excel in one paste | No re-typing a 100-dish menu |
| Accurate to the paisa, re-checked by the server | No rounding differences between bills and reports |

### Ideas to stand out further

| Idea | Value to the owner |
|---|---|
| Leakage alert: food sent to the kitchen but never billed | Compares kitchen tickets with bills; catches food served "off the books", one of the biggest sources of restaurant losses |
| Fraud alerts: unusually many voids or discounts by one cashier, voids late at night | A WhatsApp message to the owner |
| Day-end summary on WhatsApp, in Hindi | Owners read WhatsApp, not dashboards |
| Bill on WhatsApp with a Google review link | Saves paper, brings more reviews |
| Voice ordering in Hindi for captains ("do dal baati, ek chaas") | Faster at busy times |
| Shared tables over local Wi-Fi without internet | Counters stay in sync when the internet is down |
| Read-only link for the accountant (CA), with the tamper check | Builds trust and speeds up GST filing |
| Rush-hour and festival forecasts from past sales | Helps plan staff and kitchen prep |
| Automatic UPI matching against bank settlements | Catches missing UPI payments |

## Suggested order

1. GST-compliant bill format (P0 #4)
2. Real UPI QR (P0 #5)
3. Hardware and printer testing on the pilot tablet (P0 #3)
4. Security and production hosting (P0 #6, #7, #8)
5. Split bills and table moves (P0 #9, #10), then the pilot restaurant
6. Leakage alert as the first standout feature
