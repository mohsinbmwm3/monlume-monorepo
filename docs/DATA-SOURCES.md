# Getting real financial data into MonLume

Status on 31 Dec 2026: statement files, Gmail and bank messages are built and tested **with invented data only**. No real statement, email or
message has been read. Supported card issuers: ICICI Amazon Pay, Scapia Federal Bank, HSBC, RBL Bank and SBI Card.

## How a source plugs in

`FinancialDataProvider` (`ios/MonLume/Data/Import/FinancialDataProvider.swift`) has one job: `fetch` returns `ParsedDocument`s and where they came
from. Everything after that is shared: preview, validation, duplicate detection, reconciliation, saving, origin labels and undo (`ImportPlanner`).

| Source | Status | Blocked by |
|---|---|---|
| Statement files (PDF, CSV) | Built | Checking against real statements |
| Gmail | Built, off | A Google client ID from you; Google's review for a public release |
| Bank messages (pasted) | Built | Checking against real messages |

## Statement files

- The file is read in memory. Its name, contents and password are never stored. A SHA-256 of the contents is kept to recognise a repeat import.
- Card numbers are cut to the last four digits as soon as text is extracted.
- Import needs the encrypted vault and is refused over demo data.
- The preview compares previous balance plus transactions with the printed total. A mismatch needs explicit consent and is marked unverified.
- Import history and origins stay on the device. Cards, statements, card transactions, bank accounts and dated balances sync if cloud sync is
  on. Bank transactions sync only after a separate choice in Settings, and only with a server that supports them (not deployed yet).
- `CardStatementFormat.known` holds one entry per issuer. Adding an issuer means adding an entry and a synthetic fixture.
- The formats were written from general knowledge of these layouts, **not from real statements**. For an unrecognised file the app offers its
  layout with names, dates, numbers and amounts removed, which is enough to fix a format without sharing the statement.
- Not supported: Excel files (save as CSV) and scanned PDFs.

## Gmail

Built, and tested only against an invented Gmail. **It has never contacted Google**, and it stays off until a client ID is supplied. Release
builds carry no client ID, so Gmail isn't available in them.

**What it does.** Sign in with Google (separate from the MonLume account), search the last 1, 3, 6 or 12 months for statement attachments from
the banks' addresses, download the PDF or CSV, read it on the phone, match it to a card, and show it for review. Later scans look only for
newer mail. Scans can be cancelled and retried. A locked PDF asks for its password.

**What it doesn't do.** It never asks Google for message text, never writes to the mailbox, never stores a password, message or attachment,
and never sends any of it to MonLume's servers. If cloud sync is on, the *records* made from a statement sync like any other.

**Unchecked assumptions.** The banks' sender addresses in `StatementMail` are from general knowledge. A bank that sends from another address
won't be found until it is added.

### Turning it on for your own use

1. Sign in to [Google Cloud](https://console.cloud.google.com) with the Gmail account you want to read, and create a project.
2. Enable the Gmail API.
3. On the OAuth consent screen choose the **Personal** user type if it is offered. It works only for the account that created the project, and
   [the choice can't be changed later](https://support.google.com/cloud/answer/15549945). With **External / Testing**, add yourself as a test user; access then expires after 7 days.
4. Add the scope `https://www.googleapis.com/auth/gmail.readonly`.
5. Create an OAuth client of type **iOS** with the app's bundle ID. There is no client secret, and none should be put in the app.
6. In `ios/Config/Local.xcconfig` (ignored by Git) add `MONLUME_GOOGLE_CLIENT_ID = <client ID>`, then run `xcodegen generate`.

### Google's rules, read on 31 Dec 2026

| Topic | What it means here |
|---|---|
| Scope | `gmail.readonly` is [restricted](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification). It is the narrowest that can read attachments; `gmail.metadata` can't |
| Permitted uses | Email clients, backup, productivity, and [reporting or monitoring from email that benefits the user](https://developers.google.com/workspace/workspace-api-user-data-developer-policy). **Whether a finance app fits is uncertain**; Google decides at review |
| Limited Use | No ads, sale, credit or lending decisions, or general AI training; people may read the data only in narrow cases; a disclosure statement is required |
| Keeping data | No permanent copies of Google user data. MonLume keeps the statement's figures, not the email. Confirm this reading with Google before a public release |
| Public release | Verified domain, home page, privacy policy, scope verification and a demo video |
| Security assessment | Yearly, if restricted data is accessed from or through a server. The phone talks to Google directly, but **syncing records derived from Gmail to AWS may count**. Ask Google first |
| Own use | A Personal project, and personal use generally, need no verification |

Sign-in uses the system browser with PKCE and [the iOS client's custom URL scheme](https://developers.google.com/identity/protocols/oauth2/native-app).

**Before a public release:** complete verification, publish the Limited Use disclosure, consider App Check, and get Google's answer on synced records.

## Bank messages

Paste or type a bank's SMS under Data sources > Bank messages. The parser reads the amount, direction, date, last four digits and, if present,
the available balance. It refuses OTPs, declined and future payments, and offers. The text isn't stored. A later statement confirms or replaces
what a message added. iOS gives apps no access to the SMS inbox, and MonLume doesn't try to get around that. There is no share extension yet.
Android is covered in [ANDROID-SMS.md](ANDROID-SMS.md).

## Out of scope

MonLume's scope is statement-based: statement files, statements found in Gmail, and bank messages the user pastes. It does not connect to
credit bureaus, Account Aggregators, Bharat Connect (bill fetch), investment providers or payment processing, and the earlier adapter
layer and designs for those were removed on 31 Dec 2026. The app says it isn't connected to any bank.

## Gmail-derived records and cloud sync

Anything read from a Gmail attachment stays on the device, even when cloud sync is on: the source document, statement, transactions,
balances that last came from it, any card or account known only from Gmail, and net worth totals that include them. There is no setting
that uploads them. They are covered by the encrypted backup. This holds until Google's policy on keeping such data on a server is settled
for this app. Once a statement file is imported for the same card or account, that card or account syncs normally.
