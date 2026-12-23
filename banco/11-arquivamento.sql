-- =====================================================================
-- 11 — ARQUIVAR SEM PERDER O HISTÓRICO (V28 — 23/12/2026)
-- =====================================================================
-- Regra combinada com o administrador: ao excluir documentos antigos para liberar
-- espaço, o HISTÓRICO FICA. O que ocupa o armazenamento são os arquivos (PDF ~1 MB,
-- fotos); o registro e a equipe pesam poucos KB.
--
-- O botão "Arquivar período" do painel apaga só os arquivos dos buckets e marca o
-- documento com arquivado_em (e pdf_path nulo). Registro, equipe, OS, data e equipe
-- da frente continuam no banco — para o filtro por colaborador, o CSV do jurídico,
-- o índice por colaborador e o OS × DTS.
--
-- Foi a exclusão de ago–out/2026 pela lixeira que motivou isto: as visitas da Iguá
-- desses meses existem, as DTS não, e não há como saber se uma equipe fez DTS.
--
-- Não precisa de policy nova: o admin já tem UPDATE em dts/pt (e_admin, ver o 09) e
-- DELETE nos dois buckets. O leitor não arquiva — o banco recusa.
-- =====================================================================

begin;
alter table public.dts add column if not exists arquivado_em timestamptz;
alter table public.pt  add column if not exists arquivado_em timestamptz;
commit;
