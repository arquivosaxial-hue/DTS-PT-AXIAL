-- =====================================================================
-- 10 — EQUIPE NA DTS (V27 — 23/12/2026)
-- =====================================================================
-- Pedido do administrador: filtrar o painel por equipe (RIO470T, RIO716T...).
-- Até aqui a DTS não guardava a equipe — só líder, elaborador e OS, e o nome do
-- líder é digitado de vários jeitos. Duas fontes, nesta ordem de confiança:
--
--   'campo' — o encarregado escolhe a equipe no formulário (app V27 em diante).
--             Nunca é sobrescrita.
--   'os'    — deduzida pelas visitas da Iguá (visitas_os, ver o 08): mesma OS no
--             mesmo dia com UMA equipe só; sem visita no dia, a OS inteira com uma
--             equipe só. Em qualquer outra situação fica sem equipe — chutar entre
--             duas seria pior que deixar em branco. Recalculada a cada coleta, então
--             corrige a si mesma quando a visita chega depois da DTS (o normal: a DTS
--             é do dia, a coleta é da manhã seguinte).
--
-- A ordem de publicação não importa: a função velha ignora o campo 'equipe' que o
-- app novo manda, e o app velho não manda nada. Mas rode ANTES de publicar a V27,
-- porque o filtro do painel consulta a coluna.
--
-- Efeito colateral consciente: importar_visitas_os agora também escreve em dts
-- (só nas duas colunas de equipe, e só nas que não vieram do campo). Se a chave
-- de importação vazar, o estrago possível continua restrito a este controle.
-- =====================================================================

begin;

alter table public.dts add column if not exists equipe text;
alter table public.dts add column if not exists equipe_origem text;
alter table public.dts drop constraint if exists dts_equipe_origem_check;
alter table public.dts add constraint dts_equipe_origem_check
  check (equipe_origem in ('campo','os'));
create index if not exists dts_equipe_idx on public.dts (equipe);

-- Mesma função do 07, com equipe / equipe_origem no insert.
create or replace function public.registrar_dts(
  p_registro jsonb, p_colaboradores jsonb default '[]'::jsonb, p_pdf_path text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_cliente_id text := nullif(p_registro->>'cliente_id','');
  v_os_base    text := nullif(p_registro->>'numero_os_base','');
  v_data       date := nullif(p_registro->>'data_atividade','')::date;
  v_rev        integer := 0;
  v_id         uuid;
  v_numero_os  text;
  v_ja         record;
  -- Equipe escolhida em campo. Texto curto, sem lista no banco: equipe nova da Iguá
  -- entra na constante EQUIPES do app, sem precisar de migração.
  v_equipe     text := left(nullif(trim(p_registro->>'equipe'),''), 20);
begin
  perform public.validar_documento(p_registro, p_colaboradores);

  if v_cliente_id is not null then
    select id, numero_os, revisao into v_ja from public.dts where cliente_id = v_cliente_id;
    if found then
      return jsonb_build_object('id', v_ja.id, 'numero_os', v_ja.numero_os,
                                'revisao', v_ja.revisao, 'ja_existia', true);
    end if;
  end if;

  if v_os_base is not null and v_data is not null then
    perform pg_advisory_xact_lock(hashtext('dts:' || v_os_base || ':' || v_data::text));
    select coalesce(max(revisao) + 1, 0) into v_rev
      from public.dts where numero_os_base = v_os_base and data_atividade = v_data;
  end if;

  v_numero_os := coalesce(v_os_base, p_registro->>'numero_os');
  if v_rev > 0 then
    v_numero_os := v_numero_os || ' Rev.' || lpad(v_rev::text, 2, '0');
  end if;

  insert into public.dts (
    cliente_id, numero_os, numero_os_base, revisao, data_atividade, horario_emissao,
    elaborador, lider_frente, area_setor, atividade, localizacao,
    tipo_equipe, empresa, atividades_criticas, riscos, epis,
    barreiras_controle, barreiras_protecao, barreiras_suporte, outros, status, pdf_path,
    equipe, equipe_origem
  ) values (
    v_cliente_id, v_numero_os, v_os_base, v_rev, v_data,
    nullif(p_registro->>'horario_emissao','')::time,
    p_registro->>'elaborador', p_registro->>'lider_frente', p_registro->>'area_setor',
    p_registro->>'atividade', p_registro->>'localizacao',
    p_registro->>'tipo_equipe', p_registro->>'empresa',
    coalesce(p_registro->'atividades_criticas', '[]'::jsonb),
    coalesce(p_registro->'riscos',              '[]'::jsonb),
    coalesce(p_registro->'epis',                '[]'::jsonb),
    coalesce(p_registro->'barreiras_controle',  '[]'::jsonb),
    coalesce(p_registro->'barreiras_protecao',  '[]'::jsonb),
    coalesce(p_registro->'barreiras_suporte',   '[]'::jsonb),
    coalesce(p_registro->'outros',              '{}'::jsonb),
    coalesce(nullif(p_registro->>'status',''), 'finalizada'),
    p_pdf_path,
    v_equipe, case when v_equipe is null then null else 'campo' end
  ) returning id into v_id;

  if jsonb_typeof(p_colaboradores) = 'array' then
    insert into public.dts_colaborador (dts_id, codigo, nome, ordem, rubricado_em, t_rel_ms, foto_path, foto_motivo)
    select v_id, public.colab_codigo(e.valor), public.colab_nome(e.valor), e.ord - 1,
           public.colab_ts(e.valor), public.colab_trel(e.valor), public.colab_foto(e.valor),
           public.colab_motivo(e.valor)
      from jsonb_array_elements(p_colaboradores) with ordinality as e(valor, ord)
     where nullif(trim(coalesce(public.colab_nome(e.valor),'')), '') is not null;
  end if;

  return jsonb_build_object('id', v_id, 'numero_os', v_numero_os,
                            'revisao', v_rev, 'ja_existia', false);
end;
$$;

-- Deduz a equipe das DTS que não vieram com ela do campo. Devolve quantas mudaram.
create or replace function public.deduzir_equipes()
returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_n integer;
begin
  with v as (
    select regexp_replace(upper(trim(os)), '^R', '') as os, data, equipe
      from public.visitas_os
  ), d as (
    -- mesma chave do chaveOS() do app: sem o R da OS de retorno e sem o " Rev.NN"
    select id, data_atividade,
           regexp_replace(regexp_replace(upper(trim(coalesce(numero_os_base, numero_os))),
                          '\s*REV\.?\s*\d+$', ''), '^R', '') as os
      from public.dts
     where equipe_origem is distinct from 'campo'
  ), calc as (
    select d.id,
           coalesce(
             (select case when count(distinct v.equipe) = 1 then min(v.equipe) end
                from v where v.os = d.os and v.data = d.data_atividade
              having count(*) > 0),
             (select case when count(distinct v.equipe) = 1 then min(v.equipe) end
                from v where v.os = d.os
               and not exists (select 1 from v v2 where v2.os = d.os and v2.data = d.data_atividade))
           ) as equipe
      from d
  )
  update public.dts t
     set equipe = c.equipe,
         equipe_origem = case when c.equipe is null then null else 'os' end
    from calc c
   where t.id = c.id and t.equipe is distinct from c.equipe;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function public.deduzir_equipes() from public, anon, authenticated;

-- Mesma função do 08, chamando a dedução no fim de cada lote.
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
  -- visita nova pode resolver a equipe de DTS que estava sem (ver o 10)
  perform public.deduzir_equipes();
  return v_n;
end;
$$;

-- Primeira dedução, sobre tudo o que já existe.
select public.deduzir_equipes() as dts_com_equipe_deduzida;

commit;
