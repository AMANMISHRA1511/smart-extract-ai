create extension if not exists vector with schema extensions;
create table if not exists public.document_drafts (
 owner uuid not null references auth.users(id) on delete cascade,
 id uuid not null, revision integer not null check(revision>0), stage text not null,
 payload jsonb not null, updated_at timestamptz not null default now(), primary key(owner,id)
);
create table if not exists public.verified_documents (
 owner uuid not null references auth.users(id) on delete cascade,
 id uuid not null, revision integer not null check(revision>0), payload jsonb not null,
 approved_at timestamptz not null default now(), primary key(owner,id)
);
create index if not exists verified_category_idx on public.verified_documents(owner,((payload->>'document_type')));
create index if not exists verified_payload_idx on public.verified_documents using gin(payload);
create table if not exists public.document_embeddings (
 owner uuid not null, document_id uuid not null, model_version text not null,
 embedding extensions.vector(256) not null, layout jsonb not null,
 primary key(owner,document_id,model_version),
 foreign key(owner,document_id) references public.verified_documents(owner,id) on delete cascade
);
alter table public.document_drafts enable row level security;
alter table public.verified_documents enable row level security;
alter table public.document_embeddings enable row level security;
create policy drafts_read on public.document_drafts for select using(auth.uid()=owner);
create policy verified_read on public.verified_documents for select using(auth.uid()=owner);
create policy embeddings_read on public.document_embeddings for select using(auth.uid()=owner);
-- All final writes are through the backend, never directly from the client.
create or replace function public.approve_document(p_owner uuid,p_id uuid,p_revision int,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare old verified_documents; d document_drafts; t timestamptz;
begin
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||p_id::text,0));
 select * into old from verified_documents where owner=p_owner and id=p_id;
 if found then
  if old.revision=p_revision and old.payload=p_payload then return jsonb_build_object('id',p_id,'revision',p_revision,'fields',p_payload,'approved_at',old.approved_at); end if;
  raise sqlstate '23505' using message='Already approved';
 end if;
 select * into d from document_drafts where owner=p_owner and id=p_id;
 if found and d.revision>p_revision then raise sqlstate '23505' using message='Draft revision stale'; end if;
 insert into verified_documents(owner,id,revision,payload) values(p_owner,p_id,p_revision,p_payload) returning approved_at into t;
 delete from document_drafts where owner=p_owner and id=p_id;
 return jsonb_build_object('id',p_id,'revision',p_revision,'fields',p_payload,'approved_at',t);
end $$;
revoke all on function public.approve_document(uuid,uuid,int,jsonb) from public,anon,authenticated;
grant execute on function public.approve_document(uuid,uuid,int,jsonb) to service_role;
create or replace function public.retrieve_layouts(p_owner uuid,p_embedding extensions.vector(256),p_limit int default 5)
returns table(document_id uuid, layout jsonb, similarity double precision)
language sql stable security invoker set search_path=public,extensions as $$
select e.document_id,e.layout,1-(e.embedding <=> p_embedding)
from document_embeddings e where e.owner=p_owner and e.model_version='smart-pattern-1'
order by e.embedding <=> p_embedding limit least(greatest(p_limit,1),20)
$$;
revoke all on function public.retrieve_layouts(uuid,extensions.vector,int) from public,anon,authenticated;
grant execute on function public.retrieve_layouts(uuid,extensions.vector,int) to service_role;
