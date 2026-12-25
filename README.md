# Actualist

**A native, local-first iPhone and iPad client for [Actual Budget](https://actualbudget.org/).**

[![Download on the App Store](https://img.shields.io/badge/App%20Store-download-0D96F6)](https://apps.apple.com/app/actualist/id6785973723)
![Platform: iOS 26+](https://img.shields.io/badge/iOS-26%2B-624183)
![UI: SwiftUI](https://img.shields.io/badge/UI-SwiftUI-1F6B64)
![License: GPL v3](https://img.shields.io/badge/license-GPLv3%20with%20App%20Store%20Exception-2F6FEB)

**Download:** [App Store](https://apps.apple.com/app/actualist/id6785973723) ·
[TestFlight beta](https://testflight.apple.com/join/HDG6PcGX) ·
[actualist.app](https://actualist.app) ·
[Source](https://github.com/sporez/actualist)

Actualist connects directly to a normal Actual sync server, imports your budget
to a local SQLite database, and renders from that local copy. It is designed for
quick, repeated budget review on iPhone and iPad, with native SwiftUI navigation
and iOS Liquid Glass controls.

> [!CAUTION]
> **Actualist changes your real financial data.** Before using it, export and
> verify
> [a backup of every budget you use with it](https://actualbudget.org/docs/backup-restore/backup/).
> Do not rely on Actualist as the only copy of your data.

## App Preview

<p align="center">
  <img src="screenshots/IMG_3425.PNG" width="23%" alt="Actualist monthly budget screen">
  <img src="screenshots/IMG_3426.PNG" width="23%" alt="Actualist spending transaction feed">
  <img src="screenshots/IMG_3427.PNG" width="23%" alt="Actualist accounts screen">
  <img src="screenshots/IMG_3428.PNG" width="23%" alt="Actualist reports dashboard">
</p>

<p align="center"><sub>Budget · Spending · Accounts · Reports<br>Screenshots use sample values.</sub></p>

## Features

- Envelope and tracking budgets, category assignments and organization,
  rollover, templates, notes, and overspending review. Move Money and
  Hold / Release for Next Month are available for envelope budgets.
- Searchable transaction feeds with All, Uncategorized, Uncleared, Cleared,
  and Reconciled status filters, plus create, edit, delete, categorize,
  split, transfer, and eligible undo actions. Select several transactions to
  clear, categorize, or delete them together, duplicate them, or merge
  them. Swipe right on a transaction row to mark it cleared or uncleared; a
  reconciled one asks before unlocking. Save a filter and reuse it later.
- Share a transaction from the transaction editor or by pressing and holding
  it. Messages shows a card with its payee, amount, and date, and the link
  opens that transaction in Actualist on another device with the same budget.
- From an account, open **… → Import / Export**. The App Store version has
  **Import CSV…** for CSV and TSV files. **Import Transactions…**
  (TestFlight 1.0.3) has the options below. It lets you choose a start date,
  and skip a match or add it as a separate transaction. Either way you review
  the import before saving. **You can’t undo an entire import.**
  Use **Export CSV…** in the same menu to export the transactions in view.
  - **CSV and TSV** remember columns and date and amount formats for each
    account. For an Actual export, check **Import Settings → Category**.
    Automatic matching can pick `Category_Group` because it appears before
    `Category`. Select `Category` to import individual categories.
  - **OFX and QFX** use bank transaction IDs for matching. A missing posting
    date stops the entire import.
  - **QIF** lets you choose a date format and keeps the original amount signs
    unless you turn on **Flip Amounts**. Entries without a date or a readable
    amount are skipped.
  - **CAMT.053 XML** uses the bank’s debit and credit indicators. An invalid
    date, amount, or direction stops the import and identifies the first
    affected transaction.
  - For OFX, QFX, QIF and CAMT.053, you can swap payees and memos.
- Schedules in the Budget actions menu: create, edit, skip, complete, delete,
  and post them, and turn a transaction into a schedule.
- Accounts with on-budget, off-budget, and closed balances, plus notes. Add,
  rename, close, reopen, and reconcile accounts, and delete empty ones. Delete an
  account together with its transactions from **Close Account** (TestFlight
  1.0.3). Show a running balance on an account's transactions. Manage groups
  when your Actual server supports them.
- iPad sidebar, category details, and up to five budget months side by side.
  Compact layouts can use Swipe Between Months for full-width transitions.
- History in the Budget ⋯ menu shows up to the last 25 money-flow changes on
  this device (assignments, moves, templates, and transaction changes), with
  review and undo for the most recent eligible one. Note and cleared-flag edits
  appear alongside them without using up a slot.
- Reports for net worth, cash flow, spending, and budget comparisons, plus a
  Report Explorer with filters and transaction drilldown.
- Switch budgets from the Budget ⋯ menu (TestFlight 1.0.3) or under Settings →
  Budget & Data → Change Budget. When your server has no budgets, create a new
  one or import a budget ZIP as a new budget. Export the open budget as a ZIP
  under Settings → Budget & Data.
- One-tap Bank Sync for SimpleFIN, Enable Banking and linked Apple Wallet accounts.
- Payee and rule management under Settings → Budget & Data, and a repair tool
  for split transactions and transfers (TestFlight 1.0.3).
- Widgets for account balances, category balances, the month overview, items
  that need attention, recent transactions, net worth, and quick actions.
  Configure them through Apple's **Edit Widget** controls.
- An Apple Watch app with the month's spending, category balances, accounts and
  recent transactions, plus complications. Log a transaction from your wrist,
  also while your iPhone is locked. Out of reach, the watch keeps it and your
  iPhone saves it later.
- Shortcuts and Siri, themes that can follow your phone's light or dark
  setting, sample-value privacy, and background refresh.
  Turn on **Allow Logging While Locked** under Settings → Privacy &
  Notifications to let Log Transaction, Log Transfer and Import Transaction
  from Text run on a locked iPhone, for example from an automation. Every
  other action still asks you to unlock.
- Offline changes that sync when your server is reachable, optional budget
  encryption, OpenID sign-in, and custom request headers.

Envelope budgets show **Budgeted / Available** and **To Budget**. Tracking
budgets show **Budgeted / Balance** for expenses and **Budgeted / Received** for
income, with **Projected Savings** for current/future months and **Saved** or
**Overspent** for past months. Tracking expense balances reset monthly unless
rollover is enabled.

Tap **To Budget** to hold unassigned money for next month or review releasing
held money back to the selected month. If To Budget is hidden at zero, use
**Hold / Release** in the Budget actions menu. Holding reduces this month's
To Budget without changing bank balances or category assignments; the money
is available in the following month.

Add or edit templates from a category or Settings → Templates. Saving a template
changes its setup; **Apply Template** previews and assigns the money separately.
The preview switches between filling empty categories and overwriting existing
assignments, showing funding needed, resulting category balances, priorities,
and any shortfall before either action is confirmed. An open review stays in
place when you return to the app while its values are refreshed.

The transaction editor offers a full date calendar and uses more of the
available sheet height on iPad. Choosing a payee, category, or date does not
reopen a dismissed amount keyboard.

## Requirements

- An iPhone or iPad running iOS/iPadOS 26 or later. The Apple Watch app needs
  watchOS 26 and a paired iPhone.
- A running [Actual Budget server](https://actualbudget.org/docs/install/), unless
  you only open the bundled demo from onboarding.
- Network access from the device to that server. If the server is available only
  through a VPN, Tailscale, or another private network, connect the device to that
  network first.
- Your Actual server password, or OpenID if the server is configured for it.
- For an encrypted budget, the separate budget encryption password.

App Store and TestFlight builds correspond to `testflight/v<version>-b<build>`
source tags. Features described here reflect the current source. Items marked
TestFlight are not in the App Store version yet.

## Connecting to Your Server

1. Enter your Actual server URL and sign in with its password or OpenID.
2. Choose a synced budget and enter its separate encryption password if needed.
3. Keep Actualist open until the initial import finishes.

Use HTTPS for remote servers. Trusted local HTTP connections are allowed but
unencrypted. If you use a VPN or Tailscale, connect the device first. If sign-in
fails, check that the server opens in Safari and that you are using the server
password rather than the budget encryption password.

Settings opens from the Budget gear button or the iPad sidebar. Proxy headers
can be configured during onboarding or under **Connection & Sync → Custom
Headers**, with separate Keychain-stored values for primary and fallback servers.
Header-only login is not supported; use password or OpenID.

## Data Safety

Keep Actual exports and compare important totals with the official client when
you start using Actualist. Read recovery confirmations before reimporting or erasing data.

Local budgets and pending changes are excluded from device backups. **Unsynced
changes are lost if the app or local data is removed, or the device is lost.**
Before erasing or replacing a device, connect and confirm **Waiting to Upload: Nothing**
in Settings. Synced changes can be restored from your Actual server.

Under **Settings → Budget & Data → Bank Sync**, choose **Link Apple Wallet**
on a supported device. Choose which accounts to share and a budget account
for each one. Imports start at link time unless you turn on **Include last
14 days**. Links stay on this device. Imported activity becomes part of your
budget and syncs to your Actual server if you use sync. Anyone who shares
the budget can see it. Unlinking stops future imports and keeps past entries.

**Sync All** downloads and saves changes for linked accounts. To sync just
one, choose **Bank Sync Now** in that account’s **…** menu. **Background
Bank Sync** is off by default. When enabled, it includes linked Wallet
accounts during background refresh. iOS controls when refresh runs.
Background SimpleFIN downloads run at most every 4 hours, or less often if
your budget's bank sync interval is longer.

## Current Limitations

- Bank Sync downloads SimpleFIN transactions through your Actual server or a
  key saved on this device. Enable Banking requires a server connection set
  up in the Actual web app. Transactions from other bank providers arrive
  through regular budget sync after another client imports them.
- Split a file larger than 10 MB before importing it. In TestFlight 1.0.3 one
  import takes up to 2,500 transactions on or after the start date. If more
  remain, choose a later date or split the file.
- The Rules editor supports common conditions and actions, including split
  allocations. Formula and template actions, Set Payee Name, Set Transfer,
  and split definitions the editor cannot preserve remain read-only.
- Template definitions written in a category note stay view-only. Unsupported
  newer fields, schedule formulas or splits, and cleanup templates are not
  available for editing here, so their stored definition is not rewritten.

## Reporting Bugs

[Open an issue](https://github.com/sporez/actualist/issues/new) with your app/server
versions, device, and steps to reproduce. Attach **Settings → Support → Share
Diagnostic Report** when useful. Keep credentials and personal financial data
out of reports and screenshots.

If an action appears to damage data, stop repeating it and preserve your backup.
Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Privacy

Actualist has no advertising, tracking, analytics SDK, or developer-operated
backend. It connects to your chosen Actual Budget server (and its fallback, if
set), to your OpenID provider if you sign in that way, and, if you configure a
SimpleFIN setup token, directly to the SimpleFIN bridge.
A shared transaction goes only where you send it, and its link never sends the
transaction to the website.
See the full [Privacy Policy](PRIVACY.md) for its local storage, TestFlight, and
bug-reporting disclosures.

## Building From Source

You will need macOS, Xcode 26 or later, and an iOS 26 simulator or device.

```sh
git clone https://github.com/sporez/actualist.git
cd actualist
open Actualist.xcodeproj
```

Resolve Swift packages in Xcode, select the `Actualist` scheme, and run the app.

By default the simulator helper uses an iPhone 17 Pro simulator on the iOS 26.3
runtime, and creates it when none exists. To pin a specific simulator, copy `scripts/lib/destinations.example.sh`
to `scripts/lib/destinations.sh` and set `ACTUALIST_SIMULATOR_ID` to an ID from
`xcrun simctl list devices available`. Then run:

```sh
scripts/run-ios-simulator.sh --boot
```

See the [development guide](docs/DEVELOPMENT.md) for demo budgets and test commands.

Actualist is an independent community project, not affiliated with or endorsed
by Actual Budget.

## License

Actualist source code is licensed under the
[GNU General Public License version 3 only](LICENSE), with a narrow
[App Store and TestFlight exception](APP_STORE_EXCEPTION.md). Modified versions
may be used and distributed, but a distributed derivative must provide its
corresponding source under GPLv3. The exception permits Apple distribution terms
without removing that source-code obligation.

The GPL does not grant permission to use the Actualist name or branding for a
modified distribution. See [TRADEMARKS.md](TRADEMARKS.md). Third-party software
and Actual Budget attribution are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Copyright © 2026 Neil DeLillo.
