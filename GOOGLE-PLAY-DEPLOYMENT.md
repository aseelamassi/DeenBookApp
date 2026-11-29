# DeenBook – Google Play readiness (2026-11-29)

## Deployment order
1. Back up production SQL Server and test on a separate staging database. Do not run deletion tests on real shops.
2. From backend root:
   dotnet restore DeenBook.slnx
   dotnet build DeenBook.slnx
   dotnet test DeenBook.slnx
   dotnet ef database update --project src/DeenBook.Infrastructure --startup-project src/DeenBook.Api
   Use your existing production connection securely on the deployment machine; verify the migration `20261129150000_AddPrivacyAndDeletion` applied and the seed row exists.
3. Publish the API and Admin with their existing settings. Both must connect to the same database. Check HTTPS certificates and public access.
4. Verify public endpoints anonymously:
   - https://api-deenbook.runasp.net/api/privacy-policy
   - https://deenbook-admin.runasp.net/privacy-policy
   - https://deenbook-admin.runasp.net/delete-account
   These are intended post-deployment URLs, not verified live. Admin site fetch returned 502 during this work.
5. Sign into Admin; review policy title/body, support phone, developer identity, data sharing and actual retention/backup periods; correct them before release. Save. Confirm API and public website reflect changes. Flutter will fetch updated policy when reopened and show a labeled cached copy offline.
6. Use `Build-GooglePlay.ps1` in Flutter root (or `flutter build appbundle --release --dart-define=PLAY_CONSUMPTION_ONLY=true`). Existing manual payments remain in the ordinary/non-Play build only; Play build provides free trial and access to existing entitlements without external purchase prompts. If you need purchase/renewal from the Play app, implement Play Billing and server verification first. No change to existing package ID, minSdk, targetSdk, application configuration, or prices. Existing signing key is required. Increase versionCode if 7 already uploaded.
7. Verify signed AAB on devices and Play Console (including 16 KB page sizes), run `flutter analyze` and `flutter test`. No Flutter/.NET SDK available here, so builds and tests were not executed.

## Deletion operation (important)
- User can request deletion from the public form with account credentials, accessible from sign-in, registration, drawer, locked account screens and offline-expiry screen. Support phone is fallback. Requests are written to AccountDeletionRequests. No deletion is automatically triggered on form submission.
- Admin -> Account deletion requests: verify ownership and scope, check legal retention, warn owner about irreversible loss and allow export where appropriate. Only then use Purge with explicit confirmation and DELETE. Full-shop purge deletes shop, workers, ledger entries (including voided entries), parties, products, invoice photos, receipts, payments, activation requests, audit rows and sessions. Worker purge removes account/sessions and structured identity references while preserving shop ledger. Review any free text, logs, exports, third-party copies and backups separately. No automatic backup purge or remote device wipe is implemented.
- If legal retention requires keeping records, do not use full-shop purge; handle selectively according to a documented legal retention policy. Complete only after actual user deletion and associated data cleanup/retention verification. Request row then removed. Completion does not itself delete account data.
- Test all operations on disposable shops (owner & worker), validate isolation and rollback, duplicate requests, bad password and CSRF, sign-in after deletion, and offline-device behavior. Ensure actual retention process and notification to requester. Never test purge on a production customer.
- Offline device data may remain on disconnected devices; provide clear instructions for device data removal and verify treatment of backup copies before claiming complete erasure.

## Play Console checklist
- Privacy policy URL and deletion URL as above, after testing public accessibility.
- Data safety: assess actual collection and sharing (names, phone numbers, user IDs, business/financial records, images/receipts, support, diagnostics, optional microphone via system recognizer, hosting and any third-party SDK); do not blindly select 'no data collected'. Confirm actual speech provider behavior.
- App access: supply reviewer working owner login with valid entitlement, and instructions for review. No production customer credentials.
- Content rating, target audience, financial features declaration as applicable, ads declaration, store listing, signed AAB, testing requirements.
- For new personal developer accounts created after 13 Nov 2023, closed test minimum 12 opted-in testers for 14 consecutive days.
- Google Play does not guarantee acceptance; the changes are source implementation, not certification.
