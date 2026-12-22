-- ============================================================================
-- Construtora Axial — controle "OS × DTS"
-- Rode DEPOIS do 07-motivo-sem-foto.sql. É repetível.
--
-- POR QUE EXISTE
-- A pergunta é: "existe OS executada sem DTS?". As OSs vivem no sistema da Iguá
-- (Oracle Field Service), não aqui. Uma rotina no PC do administrador já coleta
-- essas OSs todo dia para o controle de prazo; agora ela também envia para cá
-- as visitas das equipes, e o painel admin cruza com as DTS.
--
-- QUEM DECIDE SE A VISITA EXIGE DTS É O SCRIPT DO PC, NÃO O BANCO NEM O APP.
-- A regra (concluído exige; morador ausente só exige quando o parecer diz que o
-- serviço continua outro dia; solicitação indevida não exige) depende de ler o
-- parecer da equipe, e essa leitura já existe no script do controle de visitas
-- improdutivas. Ela chega pronta na coluna `exige`. Manter a regra em um lugar
-- só evita que o painel e a planilha discordem.
--
-- O QUE NÃO VEM DA IGUÁ, DE PROPÓSITO
-- Endereço do morador e nome do técnico ficam de fora. Endereço de morador é
-- dado pessoal de terceiro (LGPD), e bairro basta para a cobrança.
-- O PARECER vem (pedido do administrador em 22/12/2026: é ele que diz se a
-- equipe trabalhou), mas limpo pelo script do PC antes do envio — sem o
-- cabeçalho de endereço e sem nome, telefone e CPF do morador. Só o admin lê.
--
-- COMO O SCRIPT GRAVA SEM SENHA DE ADMIN
-- Por uma chave própria, que só serve para chamar importar_visitas_os(). Ela
-- não lê nada, não toca em DTS/PT e não apaga. O banco guarda só o hash
-- (sha256); a chave em si fica num arquivo no PC, fora do repositório. Se vazar,
-- o pior caso é alguém bagunçar este controle — a coleta seguinte reescreve.
-- ============================================================================

begin;

create table if not exists public.visitas_os (
  id_atividade  bigint primary key,           -- id da atividade no sistema da Iguá
  os            text not null,                -- como a Iguá grava: 5694534, R5694534, 5482922/1
  equipe        text not null,                -- RIO470T, RIO716T...
  data          date not null,                -- dia programado
  status        text,                         -- concluído | não concluído | pendente...
  motivo        text,                         -- Morador Ausente | Solicitação Indevida...
  exige         text not null check (exige in ('exige','conferir','nao_exige','aberta')),
  servico       text,
  bairro        text,
  tempo_h       numeric,                      -- do início ao fechamento, em horas
  parecer       text,                         -- texto da equipe, já limpo (ver acima)
  atualizado_em timestamptz not null default now()
);

-- Para quem rodou a primeira versão deste arquivo, que não tinha o parecer.
alter table public.visitas_os add column if not exists parecer text;

create index if not exists visitas_os_data_idx on public.visitas_os (data);

alter table public.visitas_os enable row level security;

drop policy if exists visitas_os_admin_le on public.visitas_os;
create policy visitas_os_admin_le on public.visitas_os for select to authenticated
  using (public.e_admin());

-- Só leitura para o admin. Escrita só pela função abaixo.
revoke all on public.visitas_os from anon, authenticated;
grant select on public.visitas_os to authenticated;

-- ---------------------------------------------------------------- chaves
-- Ninguém lê esta tabela pela API: sem policy e sem grant. Só a função consulta.
create table if not exists public.chaves_importacao (
  nome       text primary key,
  hash       text not null,                   -- sha256 hex da chave
  criada_em  timestamptz not null default now()
);
alter table public.chaves_importacao enable row level security;
revoke all on public.chaves_importacao from anon, authenticated;

commit;

-- ---------------------------------------------------------------- importação
create or replace function public.importar_visitas_os(p_chave text, p_visitas jsonb)
returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_n integer;
begin
  if p_chave is null or not exists (
       select 1 from public.chaves_importacao k
        where k.nome = 'visitas_os'
          and k.hash = encode(extensions.digest(p_chave, 'sha256'), 'hex')) then
    raise exception 'chave de importação inválida' using errcode = '42501';
  end if;

  -- Teto por chamada: o script manda em lotes. Sem teto, uma chave vazada
  -- encheria o banco num pedido só.
  if jsonb_typeof(p_visitas) <> 'array' or jsonb_array_length(p_visitas) > 1000 then
    raise exception 'lote inválido (lista de até 1000 visitas)';
  end if;

  insert into public.visitas_os (id_atividade, os, equipe, data, status, motivo,
                                 exige, servico, bairro, tempo_h, parecer, atualizado_em)
  select (v->>'id')::bigint,
         left(upper(trim(v->>'os')), 20),
         left(v->>'equipe', 30),
         (v->>'data')::date,
         left(v->>'status', 30),
         left(nullif(v->>'motivo',''), 60),
         v->>'exige',
         left(nullif(v->>'servico',''), 120),
         left(nullif(v->>'bairro',''), 60),
         nullif(v->>'tempo_h','')::numeric,
         left(nullif(v->>'parecer',''), 1500),
         now()
    from jsonb_array_elements(p_visitas) as v
   where nullif(v->>'id','') is not null
     and nullif(trim(v->>'os'),'') is not null
     and (v->>'data')::date between date '2026-01-01' and current_date + 30
  on conflict (id_atividade) do update set
         os = excluded.os, equipe = excluded.equipe, data = excluded.data,
         status = excluded.status, motivo = excluded.motivo, exige = excluded.exige,
         servico = excluded.servico, bairro = excluded.bairro, tempo_h = excluded.tempo_h,
         parecer = excluded.parecer,
         atualizado_em = now();

  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

revoke all on function public.importar_visitas_os(text, jsonb) from public;
grant execute on function public.importar_visitas_os(text, jsonb) to anon;

-- ---------------------------------------------------------------- a chave
-- NÃO coloque a chave neste arquivo. Ela é gerada no PC e só o hash vem para o
-- banco, por um comando avulso no SQL Editor:
--
--   insert into public.chaves_importacao (nome, hash)
--   values ('visitas_os', '<sha256 hex da chave>')
--   on conflict (nome) do update set hash = excluded.hash, criada_em = now();
--
-- Para trocar a chave (suspeita de vazamento): gere outra no PC e rode o mesmo
-- comando com o hash novo. A antiga para de funcionar na hora.
