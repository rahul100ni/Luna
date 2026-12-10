# Luna Admin Service

Minimal zero-dependency Node.js admin enforcement gateway for cross-device shared password login, session verification, and privileged `/luna/versions` / `/luna/telemetry` / `/luna/config` operations without Firebase Blaze or owner accounts.

## Endpoints

- `GET /versions` — public unauthenticated release list.
- `GET /admin/status` — `{ configured, passwordVersion }`.
- `POST /admin/setup` — atomic one-time initial password creation (`scrypt`, returns `409 Conflict` once configured or on simultaneous race).
- `POST /admin/login` — shared password verification across all devices with per-device brute-force lockout (`429`) and expiring HMAC-SHA256 tokens bound to `passwordVersion`.
- `POST /admin/change-password` — requires active admin session + `currentPassword`; increments `passwordVersion` and immediately invalidates all sessions across all phones.
- `POST /admin/versions`, `PUT /admin/versions/:id`, `DELETE /admin/versions/:id`, `GET /admin/telemetry`, `GET|PUT /admin/config/ai` — require active `X-Luna-Admin-Token`.

## Recovery If Forgotten

Delete `/luna/admin_internal/credentials` in Firebase Console -> Realtime Database Data viewer, which clears the stored hash so one-time `/admin/setup` can be run again.

## Free Hosting (Vercel Hobby / Render / Any Node Host)

Environment variables:
- `FIREBASE_RTDB_URL`: `https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app`
- `FIREBASE_DATABASE_SECRET` (legacy RTDB secret) OR `FIREBASE_SERVICE_ACCOUNT_JSON` (service account JSON)
- `LUNA_ADMIN_HMAC_SECRET`: random 64-hex signing secret

Then build Luna with:
```bash
flutter build apk --release --split-per-abi --dart-define=LUNA_ADMIN_GATEWAY_URL=https://<your-gateway-host>
```
