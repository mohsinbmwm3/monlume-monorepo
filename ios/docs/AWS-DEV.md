# Running MonLume against the AWS development backend

Debug builds only. Release builds contain no development configuration. Synthetic data only until the tests below pass.

## One-time configuration

1. Read the stack outputs (your own terminal, your own AWS profile):

       aws cloudformation describe-stacks --stack-name <app-stack> --region us-east-1 --query "Stacks[0].Outputs" --output table

2. In `ios/Config/Dev.xcconfig` set `MONLUME_COGNITO_POOL_ID` (UserPoolId), `MONLUME_COGNITO_CLIENT_ID` (UserPoolClientId) and
   `MONLUME_COGNITO_DOMAIN_HOST` (HostedUiDomain without `https://`). These are public identifiers, not secrets.
3. `cd ios && xcodegen generate`.

The redirect URI is `monlume://auth/callback`, which is what the stack was deployed with.

## Choosing a backend

| Launch | Backend |
|---|---|
| Debug, no arguments, Cognito values filled | AWS dev, real sign-in |
| Debug, `-MonLumeLocalBackend` (optional `-MonLumeLocalIdentity bob`) | Local mock, synthetic identity |
| Cognito values empty, or Release | None; fully local |

## First sign-in

Create the test user in the invite-only pool (`aws cognito-idp admin-create-user`). The hosted UI asks for the temporary
password and then a new one; the app does not handle passwords itself.

## Install on an iPhone

1. Open `ios/MonLume.xcodeproj`, select the MonLume target → Signing & Capabilities → choose your team.
   If Apple refuses the `com.example.monlume` identifier for your team, stop and decide on a new one: it also separates app data and Keychain items.
2. Select your iPhone as the destination, scheme MonLume (Debug). For the first run add `-MonLumeVaultTesting` under Product → Scheme →
   Edit Scheme → Run → Arguments, then Run and create the vault. Later launches from the home screen open the vault without it.
3. On the phone: Settings → General → VPN & Device Management → trust your developer certificate.
   Keep `-MonLumeLocalBackend` off, or the app will look for a server on the phone itself.
4. In MonLume: Settings → Cloud sync → Turn on cloud sync, sign in, then choose what to upload.

## Live checks still to run (not run by the assistant)

Sign-in and temporary password change; token refresh after 10 minutes; relaunch restores the session; sign-out; `/v1/me` 200 signed in;
initial sync, incremental push/pull and conflict resolution across two installs; a second account sees none of the first
account's data; export; cloud wipe then re-consent; records present in DynamoDB; `npm run test:aws` in `backend/`.
