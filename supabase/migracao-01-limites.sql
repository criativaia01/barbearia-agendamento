-- Migração 01 — freios contra agendamento em massa.
-- Rode uma vez no Supabase: SQL Editor > New query > cole tudo > Run. Pode rodar de novo sem problema.

alter table public.config add column if not exists max_por_ip_dia int not null default 4;
alter table public.config add column if not exists max_site_por_hora int not null default 15;
alter table public.agendamentos add column if not exists ip_hash text;

-- Agendar pelo site: o servidor confere tudo (horário, folga, bloqueios, preço) antes de gravar.
create or replace function public.agendar(p_dia date, p_inicio int, p_servicos text[], p_nome text, p_fone text)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  c public.config;
  ex public.dias_extra;
  v_n int; v_min int; v_soma numeric; v_comb boolean; v_nomes text; v_valor text;
  v_fim int; v_abre int; v_fecha int; v_dow int; v_id bigint;
  v_ip text := btrim(split_part(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-forwarded-for', ''), ',', 1));
  v_iph text;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_agora int := extract(hour from (now() at time zone 'America/Sao_Paulo'))::int * 60 + extract(minute from (now() at time zone 'America/Sao_Paulo'))::int;
begin
  select * into c from public.config where id = 1;
  p_nome := btrim(coalesce(p_nome, ''));
  p_fone := regexp_replace(coalesce(p_fone, ''), '\D', '', 'g');
  if length(p_nome) not between 1 and 80 then raise exception 'nome_invalido'; end if;
  if length(p_fone) not between 10 and 13 then raise exception 'fone_invalido'; end if;

  select count(*), sum(minutos), sum(preco), bool_or(preco is null), string_agg(nome, ' + ' order by ordem)
    into v_n, v_min, v_soma, v_comb, v_nomes
    from public.servicos where ativo and id = any (p_servicos);
  if v_n = 0 or v_n <> (select count(distinct s) from unnest(p_servicos) s) then raise exception 'servico_invalido'; end if;

  if p_inicio % c.passo <> 0 then raise exception 'horario_invalido'; end if;
  v_fim := p_inicio + ceil(v_min::numeric / c.passo)::int * c.passo;
  if p_dia < v_hoje or p_dia > v_hoje + c.dias_antecedencia then raise exception 'dia_invalido'; end if;
  if p_dia = v_hoje and p_inicio < v_agora + 20 then raise exception 'horario_passado'; end if;

  v_dow := extract(dow from p_dia)::int;
  select * into ex from public.dias_extra where dia = p_dia;
  if found then
    v_abre := ex.inicio; v_fecha := ex.fim;
  elsif v_dow = any (c.folga) then
    raise exception 'dia_folga';
  else
    v_abre := (c.horario -> v_dow::text ->> 0)::int;
    v_fecha := (c.horario -> v_dow::text ->> 1)::int;
  end if;
  if v_abre is null or p_inicio < v_abre or v_fim > v_fecha then raise exception 'fora_do_horario'; end if;

  if exists (select 1 from public.bloqueios b where b.dia = p_dia and int4range(b.inicio, b.fim) && int4range(p_inicio, v_fim)) then
    raise exception 'horario_ocupado';
  end if;
  if (select count(*) from public.agendamentos a where a.fone = p_fone and a.status = 'marcado' and a.dia >= v_hoje) >= c.max_por_telefone then
    raise exception 'limite_telefone';
  end if;
  -- freios contra agendamento em massa (números inventados)
  v_iph := case when v_ip <> '' then md5('agenda-matheus:' || v_ip) end;
  if v_iph is not null and (select count(*) from public.agendamentos a where a.ip_hash = v_iph and a.origem = 'site' and a.criado_em > now() - interval '24 hours') >= c.max_por_ip_dia then
    raise exception 'limite_ip';
  end if;
  if (select count(*) from public.agendamentos a where a.origem = 'site' and a.criado_em > now() - interval '1 hour') >= c.max_site_por_hora then
    raise exception 'muitos_pedidos';
  end if;

  v_valor := case
    when v_comb and coalesce(v_soma, 0) > 0 then 'R$ ' || to_char(v_soma, 'FM999990') || ' + a combinar'
    when v_comb then 'a combinar'
    else 'R$ ' || to_char(v_soma, 'FM999990') end;

  insert into public.agendamentos (dia, inicio, fim, servicos, valor, nome, fone, ip_hash)
  values (p_dia, p_inicio, v_fim, v_nomes, v_valor, p_nome, p_fone, v_iph)
  returning id into v_id;
  return v_id;
exception when exclusion_violation then
  raise exception 'horario_ocupado';
end $$;

revoke all on function public.agendar(date, int, text[], text, text) from public;
grant execute on function public.agendar(date, int, text[], text, text) to anon, authenticated;
