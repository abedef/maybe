# Perhaps

A native macOS version of the [Maybe](https://github.com/maybe-finance/maybe) personal finance app.
Everything runs on your Mac: the calculations are written in Swift, the data is one SQLite file, and
there is no server and no account. It needs macOS 27 or later.

Perhaps is based on Maybe Finance. It was rewritten in Swift starting in December 2026, and is under the same [AGPLv3 license](../LICENSE) as Maybe. It is not affiliated with or
endorsed by Maybe Finance Inc. "Maybe" is a trademark of Maybe Finance Inc., so the app has its own name.

![Dashboard](docs/screenshots/dashboard.png)

| Transactions | Budgets | Investments |
| --- | --- | --- |
| ![Transactions](docs/screenshots/transactions.png) | ![Budgets, in dark mode](docs/screenshots/budgets-dark.png) | ![An investment account](docs/screenshots/account-investment.png) |

## Build and run

With Xcode 27:

```sh
cd macos
swift run Perhaps         # run from source
swift test                # run the tests
./build-app.sh      # make dist/Perhaps.app
```

Without more, the app is signed for local use only, and iCloud is off in it. `./setup-signing.sh`, once per Mac, gets
a development profile for the team in `identity.sh` that covers what `Perhaps.entitlements` lists. Giving the
app to other people needs a Developer ID and notarization, `aps-environment` set to `production`, and the database
layout deployed to production in the CloudKit Console.

Three environment variables help while developing:

- `PERHAPS_FOLDER` keeps the ledger in another folder, so your own data stays out of it.
- `PERHAPS_SCREENSHOTS` fills the app with demo data, saves a picture of each screen to that folder and quits.
- `PERHAPS_ASK` asks Claude that question, prints the answer or the whole error and quits. It works only together with
  `PERHAPS_FOLDER`, fills an empty folder with demo data, and uses the same access as the chat, so it is billed.

## Your data

The ledger is `~/Library/Application Support/Perhaps/Ledger.sqlite`. Settings > Data makes backups,
exports CSV and JSON in Maybe's format, and brings in the `all.ndjson` file of a Maybe export.

Apart from iCloud, if you turn it on, network requests are made only when they are needed. Exchange rates come from
frankfurter.dev when you use more than one currency, and are asked for by currency code and date. Daily
prices of the coins in your crypto accounts come from Coinbase, and are asked for by ticker and date.

The chat is off until you turn it on. What you type goes to Anthropic as it is. When Claude wants something from the
ledger, the app finds it on the Mac, shows exactly what would be sent, and sends it only if you allow it: once, always, or
only the transactions you pick. Settings > Claude has the choices per account and kind of data: Ask (the default), Always or
Never. An account set to Never is left out of totals and net worth too. Taking a permission back also keeps earlier answers
that relied on it from being sent again. Without asking, Claude learns only the type of each account, under a label such as
"Savings #2", and its name once you set some of its data to Always. Claude can't change the ledger. Chats and choices are
saved in the ledger file.

![The app asks before sending transactions to Claude, with sample data](docs/screenshots/chat-permission-rows.png)

## Importing bank files

File > Import File reads the transaction files of these banks without any setup: RBC, TD, Scotiabank, BMO, CIBC,
National Bank, Desjardins, Tangerine, Simplii, EQ Bank and PC Financial. RBC's credit card layout was checked against
a real file. The others come from published descriptions, so check the first import against the bank's website. An RBC file can hold all your accounts at once.

- The account you pick is remembered by the last four digits of its number. Some files, such as TD's, don't say which
  account they are from, so the app asks unless the rows overlap with one of your accounts.
- For any other file you match the columns once. The next file with the same columns uses the same setup.
- Rows that are in the account already are left out, and you can turn them back on. A row matches a transaction of the
  same amount on the same day, or up to three days apart if the names are alike or one came from a PDF and the other
  from a CSV. The side of a transfer you added by hand matches up to four days apart. Other rows of the same amount within three days are pointed out but still imported.

Statements can also be PDFs: bank accounts of RBC, CIBC and Scotiabank, and credit cards of RBC and CIBC. They are read
on the Mac: PDFKit gives the text and its positions, and Vision reads scanned pages. Nothing is sent anywhere. The app
checks that the rows lead from the statement's opening balance to its closing balance. If they don't, it says so and asks
again before it imports them. Only RBC's credit card layout was checked against a real statement. The others were built
from published descriptions and tried on invented statements.

## Claude

The app calls the Claude API through [App Attest](https://platform.claude.com/docs/en/manage-claude/app-attest):
Apple confirms that a copy is genuine, and Anthropic gives it a short-lived token. There is no key in the app.
This works only in a build signed by the team in `identity.sh`, and all of its use is billed to that team's
Anthropic workspace. To make one, run `./setup-signing.sh` once per Mac, then `./build-app.sh`. It also needs a Mac
with a Secure Enclave, Full Security and System Integrity Protection. `Perhaps.entitlements` lists what the app asks
Apple for. Other builds need the user's own API key, in Settings > Claude. The chat uses Claude Opus 5.5, because Opus 5.6
works only in workspaces with 30-day data retention.

![A chat with Claude, with sample data](docs/screenshots/chat.png)

## Shortcuts

Perhaps has actions for the Shortcuts app, Spotlight and Siri, in place of the Rails app's web API: Get
Accounts, Get Net Worth, and Find, Add, Edit and Delete Transaction. From a script, make a shortcut with one
of them and use `shortcuts run "Its Name"`. They need the built app, not `swift run`.

## iCloud

Settings > iCloud keeps the ledger the same on all your Macs and shares it with people you invite. It needs a
build signed with the iCloud entitlement; other builds work without it.

- The ledger file stays complete on every Mac. `Sync.sqlite`, next to it, only remembers what iCloud has.
- iCloud holds one record per row, in one zone. A row's contents are in an encrypted field.
- Edits merge field by field. If two people change the same field, the last one to sync wins. Deleting wins
  over editing.
- Chats, and what Claude may see, stay on each Mac.
- Exchange rates, including ones entered by hand, and downloaded prices are not synced.
- Joining a ledger replaces the one on the Mac, after copying it aside as `Before iCloud ….sqlite`.
- If the app is signed for another iCloud container, sync turns itself off and the ledger stays. Turning it on
  again uploads the ledger to the new container.

`LedgerCore/Sync.swift` decides what to send and how to merge, and is tested without iCloud.
`Perhaps/CloudSync.swift` moves the records.

## How it is organized

- `Sources/LedgerCore` has no interface code. `Book` is everything the user entered. `Store` saves it.
  `Snapshot` works out balances, holdings and reports from a book, and none of that is stored.
- `Sources/Perhaps` is the SwiftUI app. `AppModel.perform` is the one way to change the book: it applies
  the change to a copy, saves it, then shows it, and makes it undoable.
- `Tests/LedgerCoreTests` holds cases taken from the Rails tests, with their expected numbers.

As in the Rails app, a negative amount is money coming into an account.

## What is not here

Bank connections through Plaid, and billing. There is no sign-in: the Mac's iCloud account is all that sync and
sharing need.
Maybe's price and rate provider, Synth, has closed. Exchange rates and crypto prices have new sources (see
above). Stock prices come from your trades and from prices you enter, as does a coin whose ticker you
also trade in an investment account, because some funds share a coin's ticker.

## Differences from the Rails app

- A payment matched to a loan account counts as a loan payment, so it stays in spending.
- Trades in another currency convert at the rate of the day of the price, not today's.
- A day without a rate uses the last earlier one. If a pair has no rate at all, amounts count 1:1 and
  the app shows a warning.
- Medians and averages leave out inactive accounts.
- A budget category's usual month includes its subcategories.
- Average cost is weighted by the number of shares.
- Transactions dated before an account's opening balance move the opening balance back.
- An import skips transactions that are in the account already, and remembers its column setup for the next file.
- Importing accounts reads a negative debt as an amount owed. Mint amounts take their direction from the
  type column.
- Search covers names, notes and merchants, and tickers on an account's page.
- Trades have no "exclude" switch. In the Rails app it has no effect, because reports leave trades out anyway.
- Editing a trade also updates its name, unless you renamed it.
- The chat uses Claude instead of OpenAI. It can also look up holdings and budgets.
- Updating the balance of a cash account corrects its opening balance, as in the Rails app, but you can choose to
  record the balance on that day instead.
- Budgets show income and spending by category for months without a budget too.
- Exports leave out transfers, rules and prices, as in the Rails app. A backup in Settings > Data has everything.
- Rules run on new and imported transactions, or when you ask.
