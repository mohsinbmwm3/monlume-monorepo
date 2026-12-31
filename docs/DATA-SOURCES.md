# Getting real financial data into MonLume

Status on 31 Dec 2026: statement files, Gmail and bank messages are built and tested **with invented data only**. No real statement, email or
message has been read. Account Aggregator has a tested adapter layer but no provider. Bill fetch is a design.

## How a source plugs in

`FinancialDataProvider` (`ios/MonLume/Data/Import/FinancialDataProvider.swift`) has one job: `fetch` returns `ParsedDocument`s and where they came
from. Everything after that is shared: preview, validation, duplicate detection, reconciliation, saving, origin labels and undo (`ImportPlanner`).

| Source | Status | Blocked by |
|---|---|---|
| Statement files (PDF, CSV) | Built | Checking against real statements |
| Gmail | Built, off | A Google client ID from you; Google's review for a public release |
| Bank messages (pasted) | Built | Checking against real messages |
| Account Aggregator | Adapter layer only, not connected | A regulated partner |
| Credit card bill fetch | Design | A Bharat Connect (BBPS) operating unit or one of its agent institutions |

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

## Account Aggregator

**Not connected to any bank.** `AccountAggregator.swift` defines what a provider must supply (consent, accounts, balances and transactions,
revocation) and turns its answers into the same records as a statement. Tests use an invented provider: they cover inactive or expired consent,
dates outside the consent, malformed amounts and repeat fetches. Adding a real provider means writing one `AggregatorConnection` and its screens.

**Eligibility.** Only an entity registered with and regulated by RBI, SEBI, IRDAI or PFRDA can receive data as a Financial Information User
([Sahamati](https://sahamati.org.in/license-types-by-financial-regulators-rbi-sebi-irdai-pfrda/)). MonLume can't join by itself. The realistic route is an
agreement with a regulated firm whose licence covers this use. This needs legal advice before any code.

**Flow**
1. The user chooses banks, a purpose, a date range, how often, and an expiry.
2. MonLume's server asks the partner to raise a consent request. The user approves it in the aggregator's own app or page. MonLume never sees bank credentials or OTPs.
3. The partner receives encrypted data, decrypts it and passes on balances and transactions.
4. They appear as "From your provider", with the bank's own as-of time. Differences from imported statements are shown, not overwritten.
5. The user can pause or revoke. Revoking stops fetches and offers deletion of what was fetched.

**Security.** Partner keys stay on the server, never in the app. Store the consent ID, scope and expiry with each record. Verify signatures and reject replays.
Keep data no longer than the consent allows. The sync contract can now carry bank transactions; whether a consent permits that must be checked per provider.

**Check with a partner:** which of your banks are live, and whether your card issuers share credit card data. Don't assume cards are covered.

## Credit card bill fetch (design)

Bharat Connect (BBPS) can return a card's bill amount and due date, and some issuers add the minimum due. Access goes through a Customer
Operating Unit or a certified agent institution ([procedural guidelines](https://www.bharat-connect.com/strapi/uploads/Procedural_Guidelines_BBPS_June_24_V4_1_1e6f44afdd.pdf)).
It is built for paying bills, not for monitoring. Search results also mention a 2024 NPCI circular limiting storage and display of fetched
card bills; confirm its current text with a partner before designing storage. It returns no transactions, so statements remain necessary.
