# Receipt printer setup

Bills, kitchen tickets (KOTs) and the day-end report print on 58 mm or 80 mm
thermal paper. How the counter reaches the printer depends on where the app
runs.

| Counter runs as | How it prints | Hindi and ₹ on paper |
|---|---|---|
| Android app, Windows app | Straight to a network printer (IP address, port 9100) | No: Hindi lines are left out, ₹ prints as "Rs" |
| Browser (`/pos`) on a PC, tablet or phone | The browser's print window, to any printer installed on that device | Yes |

Before the first service, press **Settings → Printer → Test print**. The number
line on the test page must fit on one line; if it wraps, choose the other paper
width.

## Network printer (Android or Windows app)

1. Connect the printer to the restaurant's Wi-Fi or router with a cable. Most
   printers print their IP address when you hold the feed button while
   switching them on.
2. Give the printer a fixed IP address in the router, so it does not change
   after a power cut.
3. On the counter: **Settings → Printer**, enter the IP address (add `:port`
   if the printer does not use 9100, for example `192.168.1.50:9100`), choose
   the paper width, press **Save**, then **Test print**.

Bills print by themselves after **Settle & Print**, and KOTs after **Send KOT**.
If the printer cannot be reached, the bill or KOT is still saved and a red
message with **Retry** appears. A KOT that did not print always says so, so the
kitchen is never left without the order.

## Browser counter

Browsers are not allowed to talk to a network printer directly, so the browser
counter prints through the same print window as any web page. Any printer
the PC, tablet or phone has installed works: USB, network or Bluetooth.

1. Install the receipt printer on the device with its driver (Windows) or print
   service app (Android), and print a test page from the device itself.
2. In the counter: **Settings → Printer**, choose the paper width, press
   **Test print**. In the print window choose the receipt printer, set
   **Margins** to *None*, and print.
3. Switch on **Print bills and KOTs automatically** so the print window opens
   after every bill and KOT. Otherwise use the **Print** button on the receipt.

### A network (IP) printer with the browser counter

The browser cannot send to the printer's IP address itself. Install the
printer on the device first, then the browser prints to it like any other:

- **Windows PC**: Settings → Bluetooth & devices → Printers & scanners → Add
  device → *Add manually* → *Add a printer using an IP address* → enter the
  printer's IP (Device type: TCP/IP Device, port 9100, RAW). Install the printer
  maker's driver. The *Generic / Text Only* driver also works but cannot print
  Hindi.
- **Android tablet**: use the Android app instead, which prints straight to the
  IP address. In the browser it needs the printer maker's print service app.

### Printing without the print window (Windows PC)

Chrome can print straight to the default printer:

1. Make the receipt printer the Windows default printer.
2. Change the Chrome shortcut on the desktop to start with the extra option
   `--kiosk-printing`, for example
   `"C:\Program Files\Google\Chrome\Application\chrome.exe" --kiosk-printing https://<your server>/pos/`
3. Close every Chrome window and start Chrome from that shortcut.

Bills and KOTs then print the moment they are saved, like the Android app.

## Not yet supported

- Bluetooth printers paired directly with the Android app (without a print
  service app).
- A separate kitchen printer for KOTs: KOTs and bills go to the same printer.
- Opening the cash drawer.
- Hindi on paper from the Android or Windows app.
