# Setting up a new restaurant

From an empty server to the first bill, in about 30 minutes. You need the
admin key, and the restaurant owner needs a tablet, PC or phone with a browser
(or the Android app).

## 1. Create the restaurant (you, 2 minutes)

1. Open `https://<your server>/admin` and enter the admin key. On Render it is
   the `MARWAR_ADMIN_KEY` value on the service's **Environment** page. The
   page stays switched off while that setting is missing or shorter than 12
   characters.
2. Fill in **New restaurant**:
   - **Restaurant name**: the brand, printed at the top of every bill.
   - **Code**: what the owner types to sign in to the dashboard, for example
     `ANNAPURNA`. Leave it blank to make one from the name.
   - **Bill prefix**: starts every bill number (`ANP/2026-27/000001`). Leave it
     blank to use the first letters of the code.
   - **Outlet**: name, address and phone as they should print on bills; GST
     rate (5 % for most restaurants); GSTIN and FSSAI licence number if the
     owner has them now (they can add them later). The GSTIN is checked for
     typing mistakes.
   - **First owner**: the owner's name and a 4-digit PIN of their choice.
3. Press **Create restaurant**. The green panel shows what to hand over:
   - the **counter link**, which connects a counter in one tap;
   - the **restaurant code** and **counter key**, for typing into the Android
     app instead;
   - the **owner dashboard** address.

   **Copy welcome message** puts all of it, plus the first steps, into one
   message for WhatsApp or email. The PIN is not in it: tell the owner
   separately or let them choose it with you.

The **All restaurants** list shows every restaurant with its staff, dishes,
tables, counters, bills and when a counter was last online. Use it to see
whether a new restaurant has actually started. **Counter link** shows the
handover details again.

## 2. Connect the counters (owner, 2 minutes per counter)

- **Browser** (any tablet or PC): open the counter link. The counter joins the
  restaurant and shows the sign-in screen with the owner's name.
- **Android app**: **Settings → Sync**, enter the server address, restaurant code
  and counter key, then **Connect**. (Sign in as the demo owner, Ashish / 1111,
  to reach Settings on a fresh install.)

Connecting replaces the demo restaurant on that device with the real one. Demo
bills are removed; nothing on the server is touched. Every counter of the
restaurant uses the same link.

## 3. Set up the restaurant (owner, 20 minutes)

Sign in on a counter as the owner, then:

1. **Menu → Import from Excel**: paste the menu (Category, Dish, Hindi name,
   Price, Veg), press **Check**, then **Import**. Or add dishes one by one.
2. **Tables → Manage tables**: add tables by area, for example `T1` with
   *How many* 10 in "Main Hall".
3. **Staff → Add staff**: managers, cashiers and captains with their PINs.
   Managers and owners need different PINs.
4. **Settings → Restaurant details**: check the name, address, GSTIN, FSSAI
   number and bill prefix printed on bills. **Settings → Printer**, then
   **Test print**; see [PRINTING.md](PRINTING.md).

Everything syncs to the other counters within about 10 seconds. A test bill
can be voided afterwards (it stays on record as VOID).

## If something goes wrong

| Problem | What to do |
|---|---|
| "Wrong restaurant code or counter key" | Check the link was copied completely. If the key was changed, use the new link from the admin page. |
| A counter link was shared with the wrong person | Admin page → **New key**. The old link stops working for new counters. Counters already connected keep working; when their sign-in expires (90 days) they need the new link. Re-entering the same restaurant code with the new key keeps a counter's unsent bills. |
| The owner forgot their PIN | Another owner can change it under **Staff**. If they are the only owner, contact the Marwar POS team (no self-service reset yet). |
| Demo data on a real restaurant | Not possible: demo sales can only be generated on a device that is not connected to a server. |
