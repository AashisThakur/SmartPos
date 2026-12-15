# User guide

## Signing in

Tap your name, then enter your 4-digit PIN. The language switch (English / हिन्दी)
is at the top right and stays as you leave it. The sidebar shows only what your
role is allowed to use.

## Captain: taking an order

1. **Tables**: free tables are white; running tables are saffron and show the
   amount so far, the number of guests and how long they have been seated.
2. Tap a table. Set **Guests** with the stepper at the top.
3. Tap dishes to add them. Filter by category on the left, or search in English or
   Hindi. A badge on a dish shows how many are in the order.
4. **Send KOT** sends all new items to the kitchen as one numbered ticket. The
   ticket prints if a printer is set up; tap **KOT** in the confirmation to see it.
5. Items not yet sent can be changed with − / +. To cancel an item the kitchen
   already has, tap ⊗; this needs a manager PIN and a reason.

## Cashier: billing

1. Open the table (or **New takeaway**) and tap **Bill**. Any unsent items are sent
   to the kitchen automatically.
2. **Discount** (optional): choose Percent or Flat and enter a reason. A manager or
   owner approves with their PIN.
3. **Payment**: UPI (QR shown; in the MVP this is a demo QR), Cash (enter the amount
   received; change is calculated) or Card.
4. **Settle & Print** saves the bill with the next bill number, frees the table
   and shows the receipt. Use **Print** for another copy.

## Cashier: online orders

Zomato, Swiggy and WhatsApp orders appear under **Online**, with a sound and a
message at the bottom of the screen. The Online tab shows how many are waiting.

1. **Accept & send KOT** opens the order as a takeaway and prints the KOT,
   headed with the app and its order number. **Reject** asks for a reason.
2. **Food ready** when it is packed, **Picked up** when the rider or customer
   takes it. WhatsApp customers get a message at each step.
3. Bill it like any takeaway. Zomato and Swiggy orders are already paid: choose
   **Zomato** or **Swiggy** as the payment.

The counter must be connected to the server (Settings → Sync).

## Kitchen display

KOTs from every counter appear on a screen in the kitchen, oldest first, each
with a timer that turns amber after 10 minutes and red after 20 (change this
under **Ticket colours**). New tickets beep.

- **Set it up:** on a tablet, TV or PC in the kitchen, open the counter app (or
  `/pos` in a browser) with the restaurant's counter link, sign in as a manager
  and press **Settings → Use as kitchen display**. From then on it opens straight
  to the tickets without anyone signing in. To turn it back into a counter: ⋮ →
  **Leave kitchen display**, then a manager PIN.
- **Cooking:** tap a dish when it is cooked; press **Ready** when the whole
  ticket is done. A ticket cleared by mistake is under **Ready · tap to
  recall** at the bottom. Cancelled dishes show crossed out in red; **Clear**
  removes a ticket whose dishes were all cancelled.
- **Stations:** with several screens (tandoor, kitchen, bar), set **Station** on
  each to the categories it cooks. A ticket is ready for the waiter when every
  station has finished its part.
- **Waiters and cashiers** get a "T4: food ready" message, a green **Ready**
  chip on the table, and **Served** on the order. Zomato, Swiggy and WhatsApp
  orders are marked ready for the customer as soon as the kitchen finishes them.
- Anyone can also look at the **Kitchen** tab on a counter.
- The kitchen screen needs internet (tickets travel through the server, in
  about 3–5 seconds). Keep printing KOTs as a backup. On an Android tablet, set
  the screen timeout to "never"; in a browser the screen stays on by itself.

## Stock

**Stock** shows what is left of each item, low items first, with a number on
the menu when something is running low.

- **Raw materials** (atta, ghee, oil, bottles): **Add stock item**, counted in
  kg, litres or pieces, with a level to warn at.
- **A dish by recipe:** Menu → the box icon next to a dish → **By recipe**, then
  the ingredients for one plate, e.g. 150 g atta and 30 g ghee. Each bill uses
  them up.
- **A counted dish** (cakes, sweets by the piece, bottled drinks): **Count the
  dish**. Optionally **Stop selling at 0**: the counter then shows "6 left" on
  the dish and "Sold out" when none are left. Its ingredients (optional) are
  used when you record a batch with **Made**.
- **Every day:** **Purchase** when goods arrive (quantity, total paid,
  supplier), **Made** for a batch, **Wastage** with a reason (anyone can record
  it), **Count** to correct the records after a physical count (managers; the
  difference is kept in the item's history and the audit log).
- Bills take stock off when they are settled and a voided bill puts it back.
  Zomato, Swiggy and WhatsApp orders are always accepted, even when the dish
  shows sold out.
- Counters share stock through the server, like tables. Offline, each counter
  keeps counting its own sales and catches up when it is back online.

## Manager

- **Bills**: search by bill number or table. Open a bill to reprint it (marked
  "DUPLICATE") or **Void** it (PIN and reason; the bill stays on record marked VOID
  and is excluded from sales).
- **Day End**: the day's first and last bill, gross sales, discounts, CGST and
  SGST, round-off, net sales, payment split, voids and discounts with their reasons.
  Use the arrows to see past days, and **Print day-end report** to print it.
- **Menu**: **Add dish** (English and Hindi name, category, price, veg or
  non-veg) and **Add category** (name and colour). Tap a dish to change it; a new
  price applies to new orders only, and old bills keep theirs (every change is in
  price history and the audit log). Switch a dish off when it runs out, or a whole
  category off to hide all its dishes. Dishes and categories are never deleted.
- **Import from Excel**: in Excel or Google Sheets, copy your menu rows with the
  columns Category, Dish, Hindi name (optional), Price, Veg (veg or non-veg; blank
  means veg) and paste them in. **Check** shows what will be added and changed and
  lists any line it could not read; **Import** applies it. A dish already on the
  menu (same name) gets the sheet's category, price and veg mark; nothing is
  deleted. A CSV file opened in a text editor can be pasted the same way.
- **Tables**: on the floor plan, **Manage tables** adds tables (name, area,
  seats; "T5" with "How many" 3 adds T5, T6 and T7), renames them or switches
  them off. A table with a running order cannot be switched off.
- **Staff**: **Add staff** with a name, role and 4-digit PIN; **Edit staff** to
  change the name, role or PIN (leave the PIN blank to keep it); switch someone
  off when they leave (they disappear from the sign-in screen, their past bills
  stay). Managers manage cashiers and captains; only an owner changes managers
  and owners. Managers and owners need different PINs, because approvals use the
  PIN alone, so promoting someone or switching a manager back on asks for a new
  PIN. Nobody can switch themselves off or change their own role. Changes reach
  the other counters and the web dashboard on the next sync.
- **Audit**: every sensitive action with before/after values. The banner confirms
  the hash chain is intact.

## Owner

- **Dashboard**: net sales, bills, average bill, guests, discounts and voids; sales
  trend; sales by hour; payment split; top dishes; staff performance; category
  share. Ranges: Today, Yesterday, 7 days, 30 days.
- **Owner web dashboard** (server): the same numbers across all devices and
  outlets, from any browser.
- **Settings**: GST rate (0 / 5 / 12 / 18 %), printer and paper width
  (58 / 80 mm) with **Test print** (see [PRINTING.md](PRINTING.md)), server connection (**Change connection** takes a new counter
  key without losing unsent bills), and **Restaurant details**: the name,
  address, phone, GSTIN, FSSAI number and bill prefix printed on bills. Demo
  data can only be generated on a device that is not connected to a server.

## On a phone

The counter works on a phone too. The menu moves to a bar at the bottom
(**More** holds the screens that do not fit). On the order screen, dishes fill
the screen and the bar at the bottom shows the running total: tap it to see the
order, send the KOT or bill. Tablets and PCs keep the side menu.

## Offline

Billing does not need the internet. The top bar shows the sync state. If the
device has not synced for 4 days, a banner asks you to connect. Each device holds
a reserve of bill numbers, so it can keep billing for at least 5 days offline.

---

# 10-minute pitch demo script

Setup: open the web build (or the Windows app) on a large screen; keep the server
dashboard open in a second tab.

| Min | Show | Say |
|---|---|---|
| 0–1 | Login screen, switch to हिन्दी and back | "Every staff member signs in with a PIN. Hindi or English, per counter." |
| 1–3 | Sign in as **Suresh (captain)**, open **T1**, add 2 Marwari Thali, 4 Bajre ki Roti and 2 Chaas, then **Send KOT** | "The captain orders; the kitchen gets a numbered KOT. Note: no internet needed." |
| 3–5 | Sign out, sign in as **Ravi (cashier)**, open T1, **Bill**, 10 % discount (asks for Meena's PIN 2222), UPI, **Settle & Print** | "The discount needed a manager. GST is split into CGST and SGST, rounded to the rupee, with a gap-free bill number." |
| 5–6 | **Bills**, open that bill, **Void** (PIN 2222, reason) | "Bills can never be edited, only voided with a reason and an approver." |
| 6–7 | Sign in as **Meena**, open **Audit** | "Every sensitive action, who approved it, before and after, in a tamper-evident chain." |
| 7–8 | **Day End** | "The closing report the owner usually builds by hand, in one tap." |
| 8–10 | Sign in as **Ashish (owner)**, open **Dashboard**, then the **web dashboard** tab | "Peak hours, best dishes, which cashier gives the most discounts: on the counter and in the owner's browser, on laptop or tablet." |

The demo links in the root README jump straight to any of these screens.
