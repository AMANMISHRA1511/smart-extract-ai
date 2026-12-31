# Neon database with a Render API

SmartExtract uses Neon Postgres for drafts, verified documents, and pgvector
layout retrieval. Render hosts the FastAPI service. Native Flutter sign-in
uses Google ID tokens verified by the API against the configured Web OAuth
client ID. No Supabase Auth configuration is required. Never put
`DATABASE_URL` or OAuth client secrets in Flutter or the public repository.

## Render environment

The Render Blueprint declares these values as dashboard secrets (`sync: false`):

- `DATABASE_URL`: Neon pooled connection string for application traffic.
- `GOOGLE_OAUTH_CLIENT_ID`: the Google Web OAuth client ID used as
  `GOOGLE_SERVER_CLIENT_ID` in the Flutter build. Google verifies the signed
  token's issuer, expiry, and audience.
- `CORS_ORIGINS`: only needed for browser clients; list exact app origins.

Use the Singapore region for Render to match the Neon project. The service is
configured from this repository's `backend/` Dockerfile and checks
`/api/v1/health`.

## Storage behavior

When `DATABASE_URL` is set, the backend uses Neon for draft and verified
documents and for 256-value embeddings. It keeps the database credential on
Render. Build Flutter with `--dart-define=API_BASE_URL=<Render service URL>`
and `--dart-define=GOOGLE_SERVER_CLIENT_ID=<Google Web OAuth client ID>`. The
app must call the Render API; it must never connect directly to Neon. Without
`DATABASE_URL`, the existing Supabase REST or local SQLite paths remain
available.

The Neon schema is in `backend/migrations/001_pgvector.sql`. It must be applied
before the API is used with Neon. The Neon project created for SmartExtract
already has this migration applied.

## Google OAuth setup

Create a Google OAuth Web application client for SmartExtract. Set its client
ID as `GOOGLE_OAUTH_CLIENT_ID` in Render and pass the same ID to Flutter as
`GOOGLE_SERVER_CLIENT_ID`. For Android, create an Android OAuth client for
application ID `com.smartextract.smart_extract_ai` and register the SHA-1 of
the signing certificate used to build the app. Use the debug certificate for
local debug builds and the release certificate for published builds. No
Google client secret is needed by the mobile app or API.

Build the Android app with:

```sh
flutter build apk --release \
  --dart-define=API_BASE_URL=https://smart-extract-ai-fr8l.onrender.com \
  --dart-define=GOOGLE_SERVER_CLIENT_ID=<Google-Web-client-ID>
```
