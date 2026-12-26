# Agenda do Matheus — como colocar no ar

São dois endereços:

- `index.html`: o site onde o cliente agenda.
- `admin.html`: o painel do Matheus, protegido por login.

A agenda fica guardada no **Supabase**, que tem plano gratuito.

Enquanto o `config.js` estiver vazio, o site roda em **modo demonstração**: os horários ocupados são inventados e o pedido só vai pelo WhatsApp.

## 1. Criar o banco (uns 10 minutos)

1. Crie uma conta em https://supabase.com e clique em **New project**.
   - Região: *South America (São Paulo)*.
   - Guarde a senha do banco.
2. Vá em **SQL Editor > New query**. Cole todo o arquivo `supabase/schema.sql` e clique em **Run**.
   - Já tinha o banco de antes? Rode só as migrações que faltam, em ordem: `supabase/migracao-01-limites.sql`, `supabase/migracao-02-cancelar.sql`, `supabase/migracao-03-horario-e-busca.sql`.
3. Crie o login do Matheus em **Authentication > Users > Add user > Create new user**.
   - Use o e-mail dele e uma senha.
   - Marque *Auto Confirm User*.
4. Volte ao **SQL Editor** e rode o comando abaixo, trocando pelo e-mail dele:
   ```sql
   insert into public.admins (user_id) select id from auth.users where email = 'email-do-matheus@exemplo.com';
   ```
5. Em **Authentication > Sign In / Providers**, desligue **Allow new users to sign up**. Assim ninguém mais cria conta.
6. Em **Project Settings > API**, copie a *Project URL* e a chave *anon public*. Cole as duas no `config.js`.

## 2. Publicar o site

Qualquer hospedagem de site estático serve. Por exemplo:

- **Netlify Drop**: arraste a pasta inteira em https://app.netlify.com/drop.
- **Vercel**.
- **GitHub Pages**.

Depois de publicado, o painel fica em `seu-endereco/admin.html`. Vale o Matheus salvar esse endereço na tela inicial do celular.

## Instalar o painel como app

O painel pode ser instalado no celular como um app. Ele ganha ícone na tela inicial, abre em tela cheia e carrega rápido mesmo com internet fraca.

- **Android (Chrome):** entre no painel e toque em **Instalar** na faixa amarela do topo. Se a faixa não aparecer, use o menu ⋮ e depois **Instalar app**.
- **iPhone (Safari):** toque em **Compartilhar** e depois em **Adicionar à Tela de Início**.

A instalação só funciona com o site publicado em `https://`. Todas as hospedagens citadas acima já usam.

## 3. No dia a dia (painel)

- **Pausa agora**: bloqueia os próximos 30 min ou 1h. Serve para o almoço quando der tempo.
- **Bloquear**: em qualquer horário livre, com motivo opcional. **Liberar** desfaz.
- **+ Cliente**: marca quem pediu pelo WhatsApp ou chegou sem horário.
- **Atendido / Faltou / Cancelar**: cancelar libera o horário no site e abre o WhatsApp do cliente com um aviso pronto.
- **Quarta (folga)**: por padrão o cliente só vê "pedir encaixe". Se o Matheus for atender, ele toca em **Abrir este dia**, escolhe o horário, e os clientes passam a ver os horários livres.
- O painel se atualiza sozinho a cada minuto.

## Mudar preços, serviços ou horário

Pelo Supabase, em **Table Editor**:

- **servicos**: nome, preço e tempo reservado (`minutos`). Preço vazio aparece como "a combinar". Para tirar um serviço do site, desmarque `ativo`.
- **config**:
  - `horario`: minutos desde meia-noite por dia da semana, sendo 0 o domingo (540 = 9h, 780 = 13h, 1230 = 20h30). O serviço precisa terminar até o fechamento: fechando 20h30, o último corte começa às 20h.
  - `folga`: dias de folga (3 = quarta).
  - `dias_antecedencia`: até quantos dias à frente o cliente pode agendar.
  - `max_por_telefone`: quantos horários futuros um mesmo número pode ter.
  - `cancelar_ate_min`: até quantos minutos antes do horário o cliente pode desmarcar sozinho pelo site (padrão 60). Depois disso, o site manda ele falar pelo WhatsApp.

## Segurança

- O site público só enxerga quais horários estão ocupados. Nome e telefone dos clientes só aparecem no painel, com o login do Matheus.
- O banco confere tudo antes de gravar: horário dentro do expediente, folga, bloqueios, preço calculado no servidor e dois clientes no mesmo horário.
- A busca de horário pelo WhatsApp mostra só dia, hora e serviço, sem nome e sem desmarcar, e tem limite de tentativas por conexão.
- Cada número pode ter no máximo 3 horários marcados ao mesmo tempo.
