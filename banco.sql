-- Banco do app da igreja (Supabase / Postgres)
-- Colar inteiro em SQL Editor > New query > Run. Pode rodar de novo sem perder dados.

-- ---------- tabelas ----------
create table if not exists public.pessoa(
  id uuid primary key references auth.users(id) on delete cascade,
  nome text not null,
  tel text not null default '',
  papel text not null default 'membro' check (papel in ('pastor','membro')),
  status text not null default 'pendente' check (status in ('pendente','ativo')),
  tema text,
  criado timestamptz not null default now()
);
create table if not exists public.ministerio(
  id text primary key,
  nome text not null,
  descricao text not null default '',
  cor text,
  criado timestamptz not null default now()
);
create table if not exists public.vinculo(
  pessoa uuid not null references public.pessoa(id) on delete cascade,
  min text not null references public.ministerio(id) on delete cascade,
  funcao text not null default 'membro' check (funcao in ('lider','membro')),
  tipo text,
  status text not null default 'pendente' check (status in ('pendente','ativo')),
  perms jsonb not null default '{"agenda":false,"escala":false,"membros":false,"avisos":false,"delegar":false}',
  primary key(pessoa,min)
);
create table if not exists public.setor(
  id text primary key,
  min text not null references public.ministerio(id) on delete cascade,
  nome text not null,
  resp uuid references public.pessoa(id) on delete set null,
  membros uuid[] not null default '{}'
);
create table if not exists public.ferramenta(
  min text not null references public.ministerio(id) on delete cascade,
  tipo text not null,
  primary key(min,tipo)
);
create table if not exists public.musica(
  id text primary key,
  min text not null references public.ministerio(id) on delete cascade,
  titulo text not null,
  artista text not null default '',
  tom text not null default '',
  video text not null default '',
  audio text not null default '',
  letra text not null default '',
  cifra_link text not null default '',
  cifra text not null default ''
);
create table if not exists public.espaco(
  nome text primary key,
  ordem int not null default 0
);
create table if not exists public.evento(
  id text primary key,
  titulo text not null,
  min text not null,            -- id do ministério ou 'geral'
  data date not null,
  ini text not null,
  fim text not null,
  espaco text not null default '',
  obs text not null default '',
  serie text not null default ''
);
create index if not exists evento_data on public.evento(data);
create table if not exists public.area(
  ev text not null references public.evento(id) on delete cascade,
  min text not null references public.ministerio(id) on delete cascade,
  resp uuid references public.pessoa(id) on delete set null,
  status text not null default 'pendente',
  ordem int not null default 0,
  primary key(ev,min)
);
create table if not exists public.escalado(
  ev text not null,
  min text not null,
  pessoa uuid not null references public.pessoa(id) on delete cascade,
  funcao text not null default '',
  status text not null default 'pendente',
  ordem int not null default 0,
  primary key(ev,min,pessoa),
  foreign key(ev,min) references public.area(ev,min) on delete cascade
);
create table if not exists public.repertorio(
  ev text not null references public.evento(id) on delete cascade,
  min text not null references public.ministerio(id) on delete cascade,
  itens jsonb not null default '[]',
  primary key(ev,min)
);
create table if not exists public.aviso(
  id text primary key,
  min text not null,            -- id do ministério ou 'geral'
  texto text not null,
  autor uuid references public.pessoa(id) on delete set null,
  data date not null default current_date,
  criado timestamptz not null default now()
);

-- ---------- quem sou eu (usadas pelas regras) ----------
create or replace function public.eu_ativo() returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from pessoa where id=auth.uid() and status='ativo') $$;
create or replace function public.eu_pastor() returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from pessoa where id=auth.uid() and papel='pastor' and status='ativo') $$;
create or replace function public.eu_lider(m text) returns boolean language sql stable security definer set search_path=public as
$$ select eu_pastor() or (eu_ativo() and exists(select 1 from vinculo where pessoa=auth.uid() and min=m and status='ativo' and funcao='lider')) $$;
-- função liberada em cascata (agenda, escala, membros, avisos, delegar)
create or replace function public.eu_pode(perm text, m text) returns boolean language sql stable security definer set search_path=public as
$$ select eu_pastor() or (eu_ativo() and exists(
     select 1 from vinculo where pessoa=auth.uid() and min=m and status='ativo'
       and coalesce((perms->>perm)::boolean,false)
       and (perm<>'agenda' or funcao='lider'))) $$;
create or replace function public.eu_resp(e text, m text) returns boolean language sql stable security definer set search_path=public as
$$ select eu_ativo() and exists(select 1 from area where ev=e and min=m and resp=auth.uid()) $$;
create or replace function public.eu_resp_setor(s text) returns boolean language sql stable security definer set search_path=public as
$$ select eu_ativo() and exists(select 1 from setor where id=s and resp=auth.uid()) $$;
create or replace function public.gere_pessoa(p uuid) returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from vinculo v where v.pessoa=p and eu_pode('membros',v.min)) $$;

-- ---------- conta nova: cria a pessoa; a primeira vira liderança geral ----------
create or replace function public.nova_conta() returns trigger language plpgsql security definer set search_path=public as $$
declare primeiro boolean; m text;
begin
  select not exists(select 1 from pessoa) into primeiro;
  insert into pessoa(id,nome,tel,papel,status) values(
    new.id,
    coalesce(nullif(trim(new.raw_user_meta_data->>'nome'),''),'Sem nome'),
    coalesce(new.raw_user_meta_data->>'tel',''),
    case when primeiro then 'pastor' else 'membro' end,
    case when primeiro then 'ativo' else 'pendente' end);
  if not primeiro and jsonb_typeof(new.raw_user_meta_data->'mins')='array' then
    for m in select jsonb_array_elements_text(new.raw_user_meta_data->'mins') loop
      insert into vinculo(pessoa,min) select new.id,m where exists(select 1 from ministerio where id=m) on conflict do nothing;
    end loop;
  end if;
  return new;
end $$;
drop trigger if exists nova_conta on auth.users;
create trigger nova_conta after insert on auth.users for each row execute function public.nova_conta();

-- só a liderança geral muda papel; status só ela ou quem aprova pessoas no ministério
create or replace function public.guarda_pessoa() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null or eu_pastor() then return new; end if;
  new.papel:=old.papel;
  if new.status is distinct from old.status and not (new.status='ativo' and gere_pessoa(new.id)) then new.status:=old.status; end if;
  if new.id<>auth.uid() then new.nome:=old.nome; new.tel:=old.tel; new.tema:=old.tema; end if;
  return new;
end $$;
drop trigger if exists guarda_pessoa on public.pessoa;
create trigger guarda_pessoa before update on public.pessoa for each row execute function public.guarda_pessoa();

-- quem não é liderança geral não se promove nem se aprova no ministério
create or replace function public.guarda_vinculo() returns trigger language plpgsql security definer set search_path=public as $$
declare meu jsonb; k text;
begin
  if auth.uid() is null or eu_pastor() then return new; end if;
  if tg_op='INSERT' then
    new.funcao:='membro'; new.status:='pendente'; new.tipo:=null;
    new.perms:='{"agenda":false,"escala":false,"membros":false,"avisos":false,"delegar":false}';
    return new;
  end if;
  new.funcao:=old.funcao;
  if new.pessoa=auth.uid() then new.status:=old.status; new.perms:=old.perms; new.tipo:=old.tipo; return new; end if;
  -- só libera o que a própria pessoa tem, e nunca o "delegar"
  select perms into meu from vinculo where pessoa=auth.uid() and min=new.min and status='ativo';
  if new.perms is distinct from old.perms then
    if old.funcao='lider' or not coalesce((meu->>'delegar')::boolean,false) then new.perms:=old.perms;
    else
      for k in select jsonb_object_keys(new.perms) loop
        if (new.perms->>k) is distinct from (old.perms->>k) and (k='delegar' or not coalesce((meu->>k)::boolean,false)) then
          new.perms:=jsonb_set(new.perms,array[k],coalesce(old.perms->k,'false'::jsonb));
        end if;
      end loop;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists guarda_vinculo on public.vinculo;
create trigger guarda_vinculo before insert or update on public.vinculo for each row execute function public.guarda_vinculo();

-- ---------- regras de acesso ----------
do $$ declare t text; p record; begin
  foreach t in array array['pessoa','ministerio','vinculo','setor','ferramenta','musica','espaco','evento','area','escalado','repertorio','aviso'] loop
    execute format('alter table public.%I enable row level security',t);
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I',p.policyname,t);
    end loop;
    execute format('create policy ler on public.%I for select to authenticated using (true)',t);
  end loop;
end $$;
-- a tela de criar conta mostra os ministérios antes do login
create policy ler_fora on public.ministerio for select to anon using (true);

create policy mudar on public.pessoa for update to authenticated using (id=auth.uid() or eu_pastor() or gere_pessoa(id)) with check (true);
create policy apagar on public.pessoa for delete to authenticated using (eu_pastor());

create policy criar on public.ministerio for insert to authenticated with check (eu_pastor());
create policy mudar on public.ministerio for update to authenticated using (eu_pastor());
create policy apagar on public.ministerio for delete to authenticated using (eu_pastor());

create policy criar on public.espaco for insert to authenticated with check (eu_pastor());
create policy mudar on public.espaco for update to authenticated using (eu_pastor());
create policy apagar on public.espaco for delete to authenticated using (eu_pastor());

create policy criar on public.ferramenta for insert to authenticated with check (eu_pastor());
create policy apagar on public.ferramenta for delete to authenticated using (eu_pastor());

create policy criar on public.vinculo for insert to authenticated with check (eu_pastor() or (pessoa=auth.uid() and eu_ativo()));
create policy mudar on public.vinculo for update to authenticated using (eu_pastor() or eu_pode('membros',min) or eu_pode('delegar',min));
create policy apagar on public.vinculo for delete to authenticated using (eu_pastor() or eu_pode('membros',min) or pessoa=auth.uid());

create policy criar on public.setor for insert to authenticated with check (eu_lider(min));
create policy mudar on public.setor for update to authenticated using (eu_lider(min) or resp=auth.uid());
create policy apagar on public.setor for delete to authenticated using (eu_lider(min));

create policy criar on public.musica for insert to authenticated with check (eu_lider(min));
create policy mudar on public.musica for update to authenticated using (eu_lider(min));
create policy apagar on public.musica for delete to authenticated using (eu_lider(min));

create policy criar on public.repertorio for insert to authenticated with check (eu_lider(min));
create policy mudar on public.repertorio for update to authenticated using (eu_lider(min));
create policy apagar on public.repertorio for delete to authenticated using (eu_lider(min));

create policy criar on public.evento for insert to authenticated with check (eu_pode('agenda',min));
create policy mudar on public.evento for update to authenticated using (eu_pode('agenda',min));
create policy apagar on public.evento for delete to authenticated using (eu_pode('agenda',min));

create policy criar on public.area for insert to authenticated with check (eu_pode('agenda',min));
create policy mudar on public.area for update to authenticated using (eu_pode('agenda',min) or resp=auth.uid());
create policy apagar on public.area for delete to authenticated using (eu_pode('agenda',min));

create policy criar on public.escalado for insert to authenticated with check (eu_resp(ev,min) or (not eu_pastor() and eu_pode('escala',min)) or eu_pode('agenda',min));
create policy mudar on public.escalado for update to authenticated using (pessoa=auth.uid() or eu_resp(ev,min) or eu_pode('escala',min) or eu_pode('agenda',min));
create policy apagar on public.escalado for delete to authenticated using (eu_resp(ev,min) or eu_pode('escala',min) or eu_pode('agenda',min) or eu_pode('membros',min));

create policy criar on public.aviso for insert to authenticated with check (autor=auth.uid() and eu_pode('avisos',min));
create policy apagar on public.aviso for delete to authenticated using (eu_pastor() or autor=auth.uid());

-- ---------- permissões de acesso pela API ----------
grant usage on schema public to anon, authenticated;
grant select on public.ministerio to anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant execute on all functions in schema public to anon, authenticated;
