-- Agenda do Matheus — rode uma vez no Supabase: SQL Editor > New query > cole tudo > Run.
-- Horários em minutos desde 00:00 (540 = 09:00, 780 = 13:00, 1230 = 20:30).

create extension if not exists btree_gist;

-- Configuração geral (uma linha só)
create table if not exists public.config (
  id int primary key default 1 check (id = 1),
  horario jsonb not null,                 -- {"0":[540,780], "1":[540,1230], ...}  0 = domingo; dia ausente = fechado
  folga int[] not null default '{3}',     -- dias de folga (3 = quarta); abrem só por dias_extra
  passo int not null default 30 check (passo between 5 and 120),
  dias_antecedencia int not null default 21,
  max_por_telefone int not null default 3,
  max_por_ip_dia int not null default 4,      -- agendamentos pelo site por conexão em 24h
  max_site_por_hora int not null default 15,  -- freio geral: agendamentos pelo site por hora
  cancelar_ate_min int not null default 60 check (cancelar_ate_min >= 0)  -- cliente desmarca sozinho até X min antes
);
insert into public.config (horario) values
  ('{"0":[540,780],"1":[540,1230],"2":[540,1230],"3":[540,1230],"4":[540,1230],"5":[540,1230],"6":[540,1230]}')
on conflict (id) do nothing;

-- Serviços (preço vazio = a combinar; minutos = tempo reservado na agenda)
create table if not exists public.servicos (
  id text primary key,
  nome text not null,
  minutos int not null check (minutos > 0),
  preco numeric(8,2),
  ordem int not null default 0,
  ativo boolean not null default true
);
insert into public.servicos (id, nome, minutos, preco, ordem) values
  ('corte','Corte',30,30,1), ('barba','Barba',30,30,2), ('pigment','Pigmentação',30,30,3),
  ('freestyle','Freestyle',15,15,4), ('sobr','Sobrancelha',15,10,5),
  ('platinado','Platinado',120,null,6), ('luzes','Luzes',90,null,7)
on conflict (id) do nothing;

-- Agendamentos. A regra "exclude" impede dois horários sobrepostos no mesmo dia.
create table if not exists public.agendamentos (
  id bigint generated always as identity primary key,
  dia date not null,
  inicio int not null check (inicio between 0 and 1439),
  fim int not null check (fim > inicio and fim <= 1440),
  servicos text not null check (length(servicos) <= 200),
  valor text not null default '' check (length(valor) <= 60),
  nome text not null check (length(nome) between 1 and 80),
  fone text not null default '' check (fone ~ '^([0-9]{10,13})?$'),
  status text not null default 'marcado' check (status in ('marcado','concluido','faltou','cancelado')),
  origem text not null default 'site' check (origem in ('site','painel')),
  criado_em timestamptz not null default now(),
  ip_hash text,                             -- conexão de origem, embaralhada (só para limitar abuso)
  codigo uuid not null default gen_random_uuid() unique,  -- código secreto do cliente para desmarcar
  cancelado_pelo_cliente boolean not null default false,
  periodo int4range generated always as (int4range(inicio, fim)) stored,
  constraint sem_sobreposicao exclude using gist (dia with =, periodo with &&) where (status in ('marcado','concluido'))
);
create index if not exists agendamentos_dia on public.agendamentos (dia);

-- Bloqueios: pausa, almoço, dia fechado...
create table if not exists public.bloqueios (
  id bigint generated always as identity primary key,
  dia date not null,
  inicio int not null check (inicio between 0 and 1439),
  fim int not null check (fim > inicio and fim <= 1440),
  motivo text not null default '' check (length(motivo) <= 80),
  criado_em timestamptz not null default now()
);
create index if not exists bloqueios_dia on public.bloqueios (dia);

-- Dia de folga que o Matheus resolveu abrir (ex.: uma quarta)
create table if not exists public.dias_extra (
  dia date primary key,
  inicio int not null check (inicio between 0 and 1439),
  fim int not null check (fim > inicio and fim <= 1440)
);

-- Quem pode entrar no painel
create table if not exists public.admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
$$;

-- Segurança: ninguém de fora lê ou mexe nas tabelas; só o admin logado.
alter table public.config       enable row level security;
alter table public.servicos     enable row level security;
alter table public.agendamentos enable row level security;
alter table public.bloqueios    enable row level security;
alter table public.dias_extra   enable row level security;
alter table public.admins       enable row level security;

drop policy if exists admin_tudo on public.config;
drop policy if exists admin_tudo on public.servicos;
drop policy if exists admin_tudo on public.agendamentos;
drop policy if exists admin_tudo on public.bloqueios;
drop policy if exists admin_tudo on public.dias_extra;
drop policy if exists admin_ve on public.admins;
create policy admin_tudo on public.config       for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_tudo on public.servicos     for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_tudo on public.agendamentos for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_tudo on public.bloqueios    for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_tudo on public.dias_extra   for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_ve   on public.admins       for select to authenticated using (user_id = auth.uid());

-- Projetos novos do Supabase não dão acesso automático às tabelas: libera para o usuário logado (as políticas acima filtram só o admin).
grant usage on schema public to authenticated;
grant select on public.admins to authenticated;
grant select, insert, update, delete on public.config, public.servicos, public.agendamentos, public.bloqueios, public.dias_extra to authenticated;
revoke all on public.config, public.servicos, public.agendamentos, public.bloqueios, public.dias_extra, public.admins from anon;

-- agendar agora devolve também o código (muda o tipo de retorno, por isso o drop).
drop function if exists public.agendar(date, int, text[], text, text);
create function public.agendar(p_dia date, p_inicio int, p_servicos text[], p_nome text, p_fone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.config;
  ex public.dias_extra;
  v_n int; v_min int; v_soma numeric; v_comb boolean; v_nomes text; v_valor text;
  v_fim int; v_abre int; v_fecha int; v_dow int; v_id bigint; v_cod uuid;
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
  returning id, codigo into v_id, v_cod;
  return jsonb_build_object('id', v_id, 'codigo', v_cod);
exception when exclusion_violation then
  raise exception 'horario_ocupado';
end $$;

-- O que o cliente vê do próprio horário (sem telefone). Só quem tem o código consegue consultar.
create or replace function public.meu_agendamento(p_codigo uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('codigo', a.codigo, 'dia', a.dia, 'inicio', a.inicio, 'fim', a.fim,
    'servicos', a.servicos, 'valor', a.valor, 'status', a.status,
    'pode_cancelar', a.status = 'marcado'
      and ((a.dia + make_interval(mins => a.inicio - c.cancelar_ate_min)) at time zone 'America/Sao_Paulo') > now())
  from public.agendamentos a, public.config c
  where a.codigo = p_codigo and c.id = 1
$$;

-- Desmarcar pelo site: só com o código, só horário ainda marcado e dentro do prazo.
create or replace function public.cancelar_agendamento(p_codigo uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.agendamentos; c public.config;
begin
  select * into c from public.config where id = 1;
  select * into a from public.agendamentos where codigo = p_codigo for update;
  if not found then raise exception 'nao_encontrado'; end if;
  if a.status = 'cancelado' then raise exception 'ja_cancelado'; end if;
  if a.status <> 'marcado' then raise exception 'ja_passou'; end if;
  if ((a.dia + make_interval(mins => a.inicio - c.cancelar_ate_min)) at time zone 'America/Sao_Paulo') <= now() then
    raise exception 'prazo_cancelamento';
  end if;
  update public.agendamentos set status = 'cancelado', cancelado_pelo_cliente = true where id = a.id;
  return public.meu_agendamento(p_codigo);
end $$;

-- O site também precisa saber o prazo para avisar o cliente.
create or replace function public.agenda_publica(p_de date, p_ate date)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'config', (select jsonb_build_object('horario', horario, 'folga', folga, 'passo', passo, 'dias', dias_antecedencia, 'cancelar_ate', cancelar_ate_min) from config where id = 1),
    'servicos', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'min', minutos, 'preco', preco) order by ordem) from servicos where ativo), '[]'::jsonb),
    'ocupados', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'inicio', inicio, 'fim', fim)) from (
        select dia, inicio, fim from agendamentos where dia between p_de and least(p_ate, p_de + 60) and status in ('marcado','concluido')
        union all
        select dia, inicio, fim from bloqueios where dia between p_de and least(p_ate, p_de + 60)) o), '[]'::jsonb),
    'extras', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'inicio', inicio, 'fim', fim)) from dias_extra where dia between p_de and least(p_ate, p_de + 60)), '[]'::jsonb)
  )
$$;

revoke all on function public.agendar(date, int, text[], text, text) from public;
revoke all on function public.meu_agendamento(uuid) from public;
revoke all on function public.cancelar_agendamento(uuid) from public;
revoke all on function public.agenda_publica(date, date) from public;
grant execute on function public.agendar(date, int, text[], text, text) to anon, authenticated;
grant execute on function public.meu_agendamento(uuid) to anon, authenticated;
grant execute on function public.cancelar_agendamento(uuid) to anon, authenticated;
grant execute on function public.agenda_publica(date, date) to anon, authenticated;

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

-- Depois de criar o login do Matheus (Authentication > Users > Add user), rode trocando o e-mail:
-- insert into public.admins (user_id) select id from auth.users where email = 'email-do-matheus@exemplo.com';
