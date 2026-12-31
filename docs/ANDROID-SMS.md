# Bank messages on Android (design)

No Android app exists yet. This records what one could do, so the iOS parser and the server contract don't need to change for it.
Policy points below are from general knowledge and were **not checked today**; read Google Play's current SMS and Call Log policy before building.

## Options, in order of preference

| Option | Permission | Google Play |
|---|---|---|
| Paste or share a message into MonLume | None | No special review |
| Read notifications from the messaging app | Notification access, granted in system settings | Sensitive; needs a clear disclosure |
| Read the SMS inbox (`READ_SMS`, `RECEIVE_SMS`) | Restricted permission plus a runtime prompt | Needs a declaration and approval. Money management from SMS has been an accepted exception; approval isn't guaranteed |

Start with paste and share: it matches iOS and needs no approval. Apply for inbox access only once the parser has proved itself on real messages.

## Rules if inbox access is approved

1. Ask only when the user turns the feature on, after a screen saying what is read and why. The app must work fully if they refuse.
2. Read only messages from bank sender IDs the user has ticked. Skip personal numbers without reading the text.
3. Parse on the phone. Never upload, log or store message text. Keep the amount, date, direction, last four digits and a SHA-256 of the message.
4. Refuse OTPs before any other processing, as iOS does.
5. Let the user choose how far back to look (1, 3, 6 or 12 months). Show a preview before adding anything.
6. Turning it off stops reading at once and offers to remove what was added.
7. A sender ID can be faked. A message never overrides a statement, and links are never opened.

## Shared with iOS

- Same outcomes as `BankMessageParser` and `MessagePlanner`. Move the fixtures in `BankMessageTests` to `contracts/` when Android starts, so both apps are tested on the same messages.
- Same server records: `cardTransaction`, `bankTransaction` and `balanceSnapshot`. Message text has no field in the contract, and unknown fields are refused.
- A statement later confirms or replaces what a message added.
