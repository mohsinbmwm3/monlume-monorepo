# Getting real financial data into MonLume

Status on 31 Dec 2026: statement files work, tested with synthetic files only. Gmail, Account Aggregator and bill fetch are designs. No code
in the app contacts any of them.

## How a source plugs in

`FinancialDataProvider` (`ios/MonLume/Data/Import/FinancialDataProvider.swift`) has one job: `fetch` returns `ParsedDocument`s and where they came
from. Everything after that is shared: preview, validation, duplicate detection, reconciliation, saving, origin labels and undo (`ImportPlanner`).

| Source | Status | Blocked by |
|---|---|---|
| Statement files (PDF, CSV) | Built | Checking against real statements |
| Gmail | Design | Google Cloud project; Google's review unless it is for personal use |
| Account Aggregator | Design | A regulated partner |
| Credit card bill fetch | Design | A Bharat Connect (BBPS) operating unit or one of its agent institutions |

## Statement files

- The file is read in memory. Its name, contents and password are never stored. A SHA-256 of the contents is kept to recognise a repeat import.
- Card numbers are cut to the last four digits as soon as text is extracted.
- Import needs the encrypted vault and is refused over demo data.
- The preview compares previous balance plus transactions with the printed total. A mismatch needs explicit consent and is marked unverified.
- Bank transactions, import history and origins stay on the device: the sync contract has no record type for them. Cards, statements, card
  transactions, bank accounts and dated balances do sync.
- `CardStatementFormat.known` holds one entry per issuer. Adding an issuer means adding an entry and a synthetic fixture.
- The formats were written from general knowledge of these layouts, **not from real statements**. For an unrecognised file the app offers its
  layout with names, dates, numbers and amounts removed, which is enough to fix a format without sharing the statement.
- Not supported: Excel files (save as CSV) and scanned PDFs.

## Gmail (design)

**Rules that matter.** Reading message bodies needs `gmail.readonly`, a [restricted scope](https://developers.google.com/workspace/gmail/api/auth/scopes).
`gmail.metadata` can't see bodies or attachments. For a public app, restricted scopes need Google's verification, and an annual independent
security assessment if the data is stored on or passes through a server.
[Personal use by you and a few people you know, and projects in testing, are exempt](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification),
with a warning screen, a user cap and short-lived refresh tokens in testing.

**Flow**
1. The user taps Connect Gmail and sees what will be read: messages from senders they tick.
2. Sign in with Google using PKCE in the system browser, scope `gmail.readonly` only.
3. The phone searches directly, for example `from:(chosen senders) has:attachment filename:pdf newer_than:60d`. MonLume's server is never involved.
4. Matching statements are listed. The user picks which to open and types the password. The normal preview follows.
5. Disconnect revokes the token with Google and deletes it from the Keychain.

**Security.** Refresh token in the Keychain, this device only. Messages and attachments in memory only. No background reading in the first version.
Email content is untrusted: it is parsed as data, links are never followed, and a sender name is not proof of origin.

**You would need to set up:** a Google Cloud project, the Gmail API, an iOS OAuth client for the bundle ID, a consent screen, and for a public
release a home page, privacy policy, demo video and verification.

**Recommendation:** build it for personal use first, on the device only. That avoids the server assessment.

## Account Aggregator (design)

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
Keep data no longer than the consent allows. The sync contract would need a reviewed change to carry bank transactions.

**Check with a partner:** which of your banks are live, and whether your card issuers share credit card data. Don't assume cards are covered.

## Credit card bill fetch (design)

Bharat Connect (BBPS) can return a card's bill amount and due date, and some issuers add the minimum due. Access goes through a Customer
Operating Unit or a certified agent institution ([procedural guidelines](https://www.bharat-connect.com/strapi/uploads/Procedural_Guidelines_BBPS_June_24_V4_1_1e6f44afdd.pdf)).
It is built for paying bills, not for monitoring. Search results also mention a 2024 NPCI circular limiting storage and display of fetched
card bills; confirm its current text with a partner before designing storage. It returns no transactions, so statements remain necessary.
