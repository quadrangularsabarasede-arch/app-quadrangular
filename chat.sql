-- ============================================================
-- Conversa da liderança (rodar uma vez no SQL Editor do Supabase)
-- Duas salas: 'geral' (só liderança geral) e 'lideres' (liderança geral + líderes de ministério)
-- ============================================================

create table if not exists public.mensagem(
  id text primary key,
  sala text not null check (sala in ('geral','lideres')),
  autor uuid not null default auth.uid() references public.pessoa(id) on delete cascade,
  tipo text not null default 'texto' check (tipo in ('texto','img','audio')),
  texto text not null default '' check (char_length(texto) <= 4000),
  midia text,
  criado timestamptz not null default now()
);
create index if not exists mensagem_sala_criado on public.mensagem(sala, criado);

-- quem pode entrar em cada sala
create or replace function public.eu_lider() returns boolean language sql stable security definer set search_path=public as
$$ select eu_ativo() and exists(select 1 from vinculo where pessoa=auth.uid() and funcao='lider' and status='ativo') $$;
create or replace function public.eu_sala(s text) returns boolean language sql stable security definer set search_path=public as
$$ select case when s='geral' then eu_pastor() when s='lideres' then eu_pastor() or eu_lider() else false end $$;

alter table public.mensagem enable row level security;
drop policy if exists ver on public.mensagem;
drop policy if exists criar on public.mensagem;
drop policy if exists apagar on public.mensagem;
create policy ver on public.mensagem for select to authenticated using (eu_sala(sala));
create policy criar on public.mensagem for insert to authenticated with check (autor=auth.uid() and eu_sala(sala));
create policy apagar on public.mensagem for delete to authenticated using (eu_sala(sala) and (autor=auth.uid() or eu_pastor()));

grant select, insert, delete on public.mensagem to authenticated;
grant execute on function public.eu_lider() to authenticated;
grant execute on function public.eu_sala(text) to authenticated;

-- fotos e áudios: pasta fechada, um arquivo por mensagem, em chat/<sala>/<id>
insert into storage.buckets(id, name, public, file_size_limit)
values ('chat','chat',false,10485760)
on conflict (id) do nothing;

drop policy if exists chat_ver on storage.objects;
drop policy if exists chat_criar on storage.objects;
drop policy if exists chat_apagar on storage.objects;
create policy chat_ver on storage.objects for select to authenticated
  using (bucket_id='chat' and public.eu_sala((storage.foldername(name))[1]));
create policy chat_criar on storage.objects for insert to authenticated
  with check (bucket_id='chat' and public.eu_sala((storage.foldername(name))[1]));
create policy chat_apagar on storage.objects for delete to authenticated
  using (bucket_id='chat' and public.eu_sala((storage.foldername(name))[1]) and (owner=auth.uid() or public.eu_pastor()));
