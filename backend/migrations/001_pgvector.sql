-- SmartExtract AI RAG storage for Neon PostgreSQL.
-- Apply using the database owner connection. The app keeps authentication in
-- Supabase; owner_id is the verified Supabase user UUID stored as text here.

CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS document_drafts (
    owner_id text NOT NULL,
    id uuid NOT NULL,
    revision integer NOT NULL CHECK (revision > 0),
    stage text NOT NULL,
    payload jsonb NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, id)
);

CREATE TABLE IF NOT EXISTS verified_documents (
    owner_id text NOT NULL,
    id uuid NOT NULL,
    revision integer NOT NULL CHECK (revision > 0),
    payload jsonb NOT NULL,
    approved_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, id)
);

CREATE INDEX IF NOT EXISTS verified_documents_category_idx
    ON verified_documents (owner_id, (payload ->> 'document_type'));
CREATE INDEX IF NOT EXISTS verified_documents_payload_idx
    ON verified_documents USING gin (payload);

CREATE TABLE IF NOT EXISTS document_embeddings (
    owner_id text NOT NULL,
    document_id uuid NOT NULL,
    model_version text NOT NULL,
    embedding vector(256) NOT NULL,
    layout jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, document_id, model_version),
    FOREIGN KEY (owner_id, document_id)
        REFERENCES verified_documents (owner_id, id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS document_embeddings_cosine_idx
    ON document_embeddings USING hnsw (embedding vector_cosine_ops);

CREATE OR REPLACE FUNCTION retrieve_layouts(
    p_owner_id text,
    p_embedding vector(256),
    p_limit integer DEFAULT 5
)
RETURNS TABLE (document_id uuid, layout jsonb, similarity double precision)
LANGUAGE sql STABLE
AS $$
    SELECT e.document_id, e.layout, 1 - (e.embedding <=> p_embedding)
    FROM document_embeddings AS e
    WHERE e.owner_id = p_owner_id
      AND e.model_version = 'smart-pattern-1'
    ORDER BY e.embedding <=> p_embedding
    LIMIT LEAST(GREATEST(p_limit, 1), 20)
$$;
