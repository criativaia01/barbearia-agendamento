-- Migração 03 — último horário às 20:00 e busca do horário pelo WhatsApp.
-- Rode uma vez no Supabase: SQL Editor > New query > cole tudo > Run. Pode rodar de novo sem problema.
-- Rode ANTES de publicar a versão nova do site.

-- Quem fechava às 20:00 passa a fechar às 20:30 (1230): cabe um serviço de 30 min começando às 20:00.
-- Dias com outro fechamento (domingo) ficam como estão.
update public.config set horario = (
  select jsonb_object_agg(key, case when value ->> 1 = '1200' then jsonb_build_array(value -> 0, 1230) else value end)
  from jsonb_each(horario)
) where id = 1;

-- Registro das buscas, só para limitar abuso (conexão embaralhada; apagado depois de 1 dia).
create table if not exists public.buscas (
  id bigint generated always as identity primary key,
  ip_hash text,
  criado_em timestamptz not null default now()
);
create index if not exists buscas_criado on public.buscas (criado_em);
alter table public.buscas enable row level security;
revoke all on public.buscas from anon, authenticated;

-- O cliente trocou de aparelho ou navegador: acha o próprio horário pelo WhatsApp.
-- Qualquer pessoa pode digitar um número, então devolve só dia, hora e serviço: sem nome, sem valor e sem o código que desmarca.
create or replace function public.buscar_horarios(p_fone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_ip text := btrim(split_part(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-forwarded-for', ''), ',', 1));
  v_iph text;
  v_agora timestamp := now() at time zone 'America/Sao_Paulo';
begin
  p_fone := regexp_replace(coalesce(p_fone, ''), '\D', '', 'g');
  if length(p_fone) in (12, 13) and left(p_fone, 2) = '55' then p_fone := substr(p_fone, 3); end if;
  if length(p_fone) not in (10, 11) then raise exception 'fone_invalido'; end if;

  v_iph := case when v_ip <> '' then md5('agenda-matheus:' || v_ip) end;
  delete from public.buscas where criado_em < now() - interval '1 day';
  if (v_iph is not null and (select count(*) from public.buscas b where b.ip_hash = v_iph and b.criado_em > now() - interval '1 hour') >= 10)
     or (select count(*) from public.buscas b where b.criado_em > now() - interval '1 hour') >= 120 then
    raise exception 'muitas_buscas';
  end if;
  insert into public.buscas (ip_hash) values (v_iph);

  -- compara DDD + 8 últimos dígitos: acha mesmo se um dos lados está com 55 na frente ou sem o 9
  return coalesce((
    select jsonb_agg(jsonb_build_object('dia', a.dia, 'inicio', a.inicio, 'servicos', a.servicos) order by a.dia, a.inicio)
    from public.agendamentos a
    cross join lateral (select case when length(a.fone) in (12, 13) and left(a.fone, 2) = '55' then substr(a.fone, 3) else a.fone end as f) n
    where a.status = 'marcado'
      and a.dia + make_interval(mins => a.fim) > v_agora
      and n.f <> '' and left(n.f, 2) || right(n.f, 8) = left(p_fone, 2) || right(p_fone, 8)
  ), '[]'::jsonb);
end $$;
revoke all on function public.buscar_horarios(text) from public;
grant execute on function public.buscar_horarios(text) to anon, authenticated;
