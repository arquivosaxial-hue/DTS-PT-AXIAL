-- ============================================================================
-- Construtora Axial — papel "leitor" (V26 — 22/12/2026)
-- Rode DEPOIS do 08-visitas-os.sql. É repetível.
--
-- POR QUE EXISTE
-- Pedido do administrador: um acesso que consulta e baixa tudo (DTS, PT, PDFs,
-- fotos, efetivo, OS × DTS), mas não exclui nem edita nada.
--
-- A TRAVA É DO BANCO, NÃO DA TELA
-- O app esconde os botões de excluir/editar para o leitor, mas isso é cortesia.
-- Quem impede é o Postgres: leitura por public.pode_ler(), escrita só por
-- public.e_admin(). Um leitor que chame a API na mão continua barrado.
--
-- BRECHA FECHADA DE QUEBRA
-- As policies de storage do admin (02 e 05) liberavam gravar, alterar e APAGAR
-- arquivo para qualquer usuário autenticado — sem olhar o papel. Enquanto só
-- existia um login isso não pesava; com um segundo usuário, ele apagaria PDFs.
-- Agora ler exige pode_ler() e mexer exige e_admin().
--
-- COMO DAR O ACESSO A ALGUÉM
--   1. Authentication > Users > Add user > Create new user (com Auto Confirm),
--      senha provisória escolhida por quem cria; a pessoa troca no painel
--      ("alterar senha").
--   2. insert into public.perfis (usuario_id, nome, papel)
--        select id, '<nome>', 'leitor' from auth.users where email = '<e-mail>'
--      on conflict (usuario_id) do update set papel = 'leitor', ativo = true;
-- Para tirar o acesso: update public.perfis set ativo = false where ...
-- ============================================================================

begin;

alter table public.perfis drop constraint if exists perfis_papel_check;
alter table public.perfis add constraint perfis_papel_check check (papel in ('admin','leitor'));

-- Admin também lê: pode_ler() é "admin OU leitor".
create or replace function public.pode_ler() returns boolean
  language sql stable security definer set search_path = public as $fn$
  select exists (
    select 1 from public.perfis
     where usuario_id = auth.uid() and papel in ('admin','leitor') and ativo
  )
$fn$;
revoke all on function public.pode_ler() from public;
grant execute on function public.pode_ler() to authenticated;

-- ---------------------------------------------------------------- DTS e PT
-- O "for all" do 03 vira: select para quem pode ler; insert/update/delete só admin.
drop policy if exists dts_admin_tudo    on public.dts;
drop policy if exists dts_ler           on public.dts;
drop policy if exists dts_admin_insere  on public.dts;
drop policy if exists dts_admin_altera  on public.dts;
drop policy if exists dts_admin_apaga   on public.dts;
create policy dts_ler          on public.dts for select to authenticated using (public.pode_ler());
create policy dts_admin_insere on public.dts for insert to authenticated with check (public.e_admin());
create policy dts_admin_altera on public.dts for update to authenticated using (public.e_admin()) with check (public.e_admin());
create policy dts_admin_apaga  on public.dts for delete to authenticated using (public.e_admin());

drop policy if exists pt_admin_tudo    on public.pt;
drop policy if exists pt_ler           on public.pt;
drop policy if exists pt_admin_insere  on public.pt;
drop policy if exists pt_admin_altera  on public.pt;
drop policy if exists pt_admin_apaga   on public.pt;
create policy pt_ler          on public.pt for select to authenticated using (public.pode_ler());
create policy pt_admin_insere on public.pt for insert to authenticated with check (public.e_admin());
create policy pt_admin_altera on public.pt for update to authenticated using (public.e_admin()) with check (public.e_admin());
create policy pt_admin_apaga  on public.pt for delete to authenticated using (public.e_admin());

drop policy if exists dts_colab_admin on public.dts_colaborador;
drop policy if exists dts_colab_ler   on public.dts_colaborador;
create policy dts_colab_ler on public.dts_colaborador for select to authenticated using (public.pode_ler());
drop policy if exists pt_colab_admin on public.pt_colaborador;
drop policy if exists pt_colab_ler   on public.pt_colaborador;
create policy pt_colab_ler  on public.pt_colaborador  for select to authenticated using (public.pode_ler());

-- ---------------------------------------------------------------- efetivo
drop policy if exists colab_admin        on public.colaboradores;
drop policy if exists colab_ler          on public.colaboradores;
drop policy if exists colab_admin_insere on public.colaboradores;
drop policy if exists colab_admin_altera on public.colaboradores;
drop policy if exists colab_admin_apaga  on public.colaboradores;
create policy colab_ler          on public.colaboradores for select to authenticated using (public.pode_ler());
create policy colab_admin_insere on public.colaboradores for insert to authenticated with check (public.e_admin());
create policy colab_admin_altera on public.colaboradores for update to authenticated using (public.e_admin()) with check (public.e_admin());
create policy colab_admin_apaga  on public.colaboradores for delete to authenticated using (public.e_admin());

-- ---------------------------------------------------------------- OS × DTS
drop policy if exists visitas_os_admin_le on public.visitas_os;
drop policy if exists visitas_os_ler      on public.visitas_os;
create policy visitas_os_ler on public.visitas_os for select to authenticated using (public.pode_ler());

-- ---------------------------------------------------------------- arquivos
drop policy if exists "dts-pdfs admin ler"    on storage.objects;
drop policy if exists "dts-pdfs admin gravar" on storage.objects;
drop policy if exists "dts-pdfs admin mudar"  on storage.objects;
drop policy if exists "dts-pdfs admin apagar" on storage.objects;
create policy "dts-pdfs admin ler"    on storage.objects for select to authenticated
  using (bucket_id = 'dts-pdfs' and public.pode_ler());
create policy "dts-pdfs admin gravar" on storage.objects for insert to authenticated
  with check (bucket_id = 'dts-pdfs' and public.e_admin());
create policy "dts-pdfs admin mudar"  on storage.objects for update to authenticated
  using (bucket_id = 'dts-pdfs' and public.e_admin()) with check (bucket_id = 'dts-pdfs' and public.e_admin());
create policy "dts-pdfs admin apagar" on storage.objects for delete to authenticated
  using (bucket_id = 'dts-pdfs' and public.e_admin());

drop policy if exists "rubricas admin ler"    on storage.objects;
drop policy if exists "rubricas admin gravar" on storage.objects;
drop policy if exists "rubricas admin apagar" on storage.objects;
create policy "rubricas admin ler"    on storage.objects for select to authenticated
  using (bucket_id = 'rubricas' and public.pode_ler());
create policy "rubricas admin gravar" on storage.objects for insert to authenticated
  with check (bucket_id = 'rubricas' and public.e_admin());
create policy "rubricas admin apagar" on storage.objects for delete to authenticated
  using (bucket_id = 'rubricas' and public.e_admin());

commit;
