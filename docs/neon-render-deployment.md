# Neon database with a Render API

SmartExtract uses Neon Postgres for drafts, verified documents, and pgvector
layout retrieval. Render hosts the FastAPI service. Supabase remains the
Google-authentication provider; its URL and publishable key are server
configuration values. Never put `DATABASE_URL` or a Supabase service-role key
in Flutter or the public repository.

## Render environment

The Render Blueprint declares these values as dashboard secrets (`sync: false`):

- `DATABASE_URL`: Neon pooled connection string for application traffic.
- `SUPABASE_URL`: the SmartExtract Supabase project URL.
- `SUPABASE_ANON_KEY`: the Supabase publishable/anon key used to validate the
  user's Bearer token.
- `CORS_ORIGINS`: only needed for browser clients; list exact app origins.

Use the Singapore region for Render to match the Neon project. The service is
configured from this repository's `backend/` Dockerfile and checks
`/api/v1/health`.

## Storage behavior

When `DATABASE_URL` is set, the backend uses Neon for draft and verified
documents and for 256-value embeddings. It keeps the database credential on
Render. The app must call the Render API; it must never connect directly to
Neon. Without `DATABASE_URL`, the existing Supabase REST or local SQLite paths
remain available.

The Neon schema is in `backend/migrations/001_pgvector.sql`. It must be applied
before the API is used with Neon. The Neon project created for SmartExtract
already has this migration applied.
