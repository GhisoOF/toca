# toca × cliente oficial (for-web)

Comparação feita em 2026-12-13 contra o **for-web 0.18.3** (commit `2943bdc`, de 2026-12-12),
compilado do código-fonte e rodando no Stoat local (`~/stoat-local`). Os dois clientes usaram a
mesma conta de teste (`dono`). As outras contas (`mod`, `alvo`) mandaram mensagens e menções
pela API.

Como testei:

- **Oficial:** `vite preview` em `localhost:4173`, num Firefox headless controlado por WebDriver
  BiDi. O driver e os scripts estão em `~/stoat-local/for-web-driver/`.
- **toca:** build debug no Xvfb, com `HOME=~/stoat-local/toca/home-dono`.

Legenda: ✅ tem · 🟡 parcial · ❌ não tem.

> **Atualização (mesmo dia):** todas as prioridades abaixo foram feitas: não lidas via
> `/sync/unreads`, autocompletar `@ % # :`, notificações do sistema (níveis, silêncio
> sincronizado com o for-web e som), tela de configurações F4, separador de novas /
> spoiler / ir à resposta, busca e fixadas, amigos/bloqueio/grupos, perfil e sessões, e
> gestão de servidor (canais, cargos com permissões, emojis). Em 2026-12-23: seletor de
> emoji (reagir e escrever) e reações clicáveis, com quem reagiu no rodapé do seletor —
> favoritos e frequentes sincronizados ainda não. As tabelas mostram o estado
> **antes** disso. Ainda faltam, entre outros: categorias e ordem, permissões por canal,
> webhooks, embeds com imagem/vídeo, GIFs, LaTeX formatado, pastas de servidores e
> keybinds configuráveis.

---

## Bug encontrado no toca (funciona no oficial)

**Não lidas e menções recebidas com o toca fechado se perdem.** O canal `#regras` tinha 3
mensagens não lidas, 2 delas mencionando o dono. O oficial mostrou o badge; o toca mostrou o
canal como lido e sem menção. Ao vivo funciona: a 3ª menção, que chegou com o toca aberto,
apareceu.

Há duas causas:

1. O `bonfire.zig` conecta com `?version=1&format=json`. No servidor,
   `ReadyPayloadFields::default()` vem com `channel_unreads: false`
   (`crates/core/database/src/events/client.rs`), então o Ready **nunca traz não lidas** e o
   laço em `store.zig:372` não roda. O for-web busca isso à parte com `GET /sync/unreads`
   (`ChannelUnreadCollection.sync`).
2. O `Store.isUnread` devolve `false` quando o canal não tem entrada de leitura. Canal que você
   nunca abriu fica "lido" para sempre. O for-web compara `(last_id ?? "0") < lastMessageId` e
   também trata `mentions.size > 0` como não lido (`Channel.ts:311`).

Conserto: chamar `/sync/unreads` depois do Ready (ou pedir `ready=…&ready=channel_unreads`
repetindo todos os campos) e tratar "sem entrada" como `"0"`.

Detalhe visto no oficial, não é bug do toca: `#regras` digitado no compositor virou o chip
"Canal remoto" na própria mensagem enviada.

---

## 1. Conta e login

| Recurso | Oficial | toca |
|---|---|---|
| Login, MFA (TOTP/recuperação) | ✅ | ✅ |
| Várias contas | ✅ troca rápida | ✅ até 4, troca e janela lado a lado |
| Cadastro, verificar e-mail, esqueci a senha | ✅ | ❌ |
| Trocar username, e-mail e senha | ✅ | ❌ |
| Ativar/remover MFA, códigos de recuperação | ✅ | ❌ |
| Sessões: listar, renomear, encerrar outras | ✅ | ❌ |
| Desativar/excluir conta | ✅ | ❌ |
| Editar perfil (nome de exibição, avatar, banner, bio, pronomes, identidade por servidor) | ✅ | ❌ |
| Meus bots (criar, token, convite, apagar) | ✅ | ❌ |

## 2. Navegação

| Recurso | Oficial | toca |
|---|---|---|
| Servidores, canais, categorias, DMs, notas salvas | ✅ | ✅ |
| Quick switcher Ctrl+K | ✅ | ✅ (busca difusa, prioriza não lidos) |
| Pastas de servidores e reordenar por arrasto | ✅ | ❌ |
| Recolher categorias | ✅ | ❌ |
| Reordenar canais e categorias | ✅ | ❌ |
| Amigos (abas, pedidos, bloqueados), badge de pedidos | ✅ | ❌ |
| Criar grupo, adicionar/remover membros, transferir posse | ✅ | ❌ |
| Discover | 🟡 iframe stt.gg | ✅ nativo (servidores, bots, temas) |
| Entrar por convite com prévia | ✅ | ✅ |
| Criar servidor | ✅ | ❌ |
| Gate 18+ de canal NSFW | ✅ | ❌ |

## 3. Compor mensagens

| Recurso | Oficial | toca |
|---|---|---|
| Autocompletar **@usuário**, **@cargo**, **#canal**, **:emoji:** | ✅ testado: lista ao digitar, vira chip | ❌ (só "mencionar" pelo menu do membro) |
| Seletor de emoji (favoritos, frequentes, do servidor, busca) | ✅ | ❌ (só o prompt de reação `+`) |
| Seletor de GIF (Gifbox) | ✅ | ❌ |
| Responder com menção ligável/desligável, várias respostas | ✅ | 🟡 uma resposta, sempre com menção |
| Editar (↑ edita a última) | ✅ inline | ✅ |
| Anexos: arrastar, colar, vários de uma vez | ✅ carrossel | 🟡 um por vez (arrastar, colar e Ctrl+O funcionam) |
| Rascunho salvo por canal | ✅ | ❌ |
| Envio otimista, "falhou" com tentar de novo | ✅ Retry/Cancel | 🟡 mostra "✗ não enviada", sem retry |
| Indicador de digitação (enviar e mostrar) | ✅ | ✅ |
| Slowmode e "sem permissão para enviar" | ✅ | ❌ |
| Comandos `/` | ❌ | ✅ (`/status`, `/tema`, `/convite`, `/anexar`, `/shrug`…) |

## 4. Exibir mensagens

| Recurso | Oficial | toca |
|---|---|---|
| Markdown, tabelas, citações, listas | ✅ | ✅ |
| Spoiler `‖…‖` | ✅ clica e revela | 🟡 bloco opaco, **sem como revelar** |
| LaTeX `$$…$$` | ✅ KaTeX (testado: x²) | 🟡 texto cru em itálico |
| Destaque de sintaxe em bloco de código, botão copiar | ✅ | ❌ |
| Separador "NOVAS" e barra "Novas mensagens desde…" | ✅ testado | ❌ |
| "Ver mensagens antigas / pular para o presente" | ✅ | ❌ |
| Pular para a mensagem respondida | ✅ | ❌ (só a prévia) |
| Embeds de imagem, vídeo, YouTube, Spotify… | ✅ | ❌ (só texto) |
| Anexo de vídeo, áudio e texto | ✅ players e prévia | ❌ (só nome e tamanho) |
| Visualizador de imagem com zoom e download | ✅ | ❌ |
| GIF/animação | ✅ | ❌ (placeholder) |
| Reações: ver quem reagiu, remover todas | ✅ | 🟡 chips com contagem |
| Selos (bot, webhook, silent, castigado, novo no servidor) | ✅ | 🟡 bot e mascarado |
| Mensagens de bloqueados | ✅ "N mensagens bloqueadas" | ✅ ocultas |
| Avatares, emoji do servidor, imagens inline | ✅ | ✅ (decodificação isolada) |

## 5. Ações em mensagens

| Recurso | Oficial | toca |
|---|---|---|
| Responder, editar, apagar a própria, reagir, copiar texto | ✅ | ✅ |
| **Fixar/desafixar e painel de fixadas** | ✅ | ❌ |
| **Busca de mensagens** (relevância, recente, antigo) | ✅ testado no local | ❌ |
| Marcar como não lida | ✅ | ❌ |
| Apagar mensagem de outros (moderador) | ✅ | ❌ |
| Copiar link da mensagem, denunciar | ✅ | ❌ |
| Abrir/salvar anexo | ✅ | 🟡 abre no navegador com confirmação |

## 6. Notificações e não lidas

| Recurso | Oficial | toca |
|---|---|---|
| **Notificação do sistema** | ✅ testado: título "@mod (#regras, Toca Local)", corpo com o texto | ❌ (só pisca a janela) |
| Sons (mensagem, entrar/sair da call, mute…) | ✅ cada um configurável | ❌ |
| Badges de não lido e menção (canal e servidor) | ✅ | 🟡 só ao vivo; ver o bug acima |
| Nível por servidor/canal: tudo, só menções, nada | ✅ | ❌ |
| Silenciar por 15 min… para sempre | ✅ | ❌ |
| Respeitar Ocupado/Foco | ✅ | ❌ |
| Marcar canal/servidor como lido | ✅ (Shift+Esc no servidor) | ✅ (paleta e menu) |

## 7. Configurações do usuário

O oficial tem uma tela de configurações com estas páginas: Minha conta, Perfil, Sessões, Meus
bots, Comentários, Voz e vídeo, Aparência, Acessibilidade, Notificações, Keybinds, Idioma,
Coisas novas e Avançado. No toca, a configuração fica no `config.json`, no editor de temas (F2)
e na tela de áudio (F3).

| Página do oficial | O que tem | toca |
|---|---|---|
| Voz e vídeo | entrada, saída e câmera; volumes; voz ou PTT; push-to-mute; supressão de ruído (RNNoise), eco e AGC; duplo clique para entrar; qualidade da tela | 🟡 F3: mic, saída, ganho, volume, PTT. Falta: câmera, push-to-mute, supressão de ruído, qualidade da tela |
| Aparência | claro/escuro, cor de destaque, forma do avatar, fontes, tamanho e espaçamento, pacote de emoji | ✅ mais completo (F2: 26+16 cores, bordas, glifos, layout, fonte, presets, importar Revite) |
| Acessibilidade | botão enviar, DMs não lidas na lista de servidores, não animar GIF | ❌ |
| Notificações | desktop, push, sons | ❌ |
| Keybinds | remapear tudo | ❌ (teclas fixas; só a PTT escolhe) |
| Idioma | cerca de 80 idiomas, formato de data, 12/24h | 🟡 só pt-BR; 12/24h no tema |
| Sessões, Meus bots, Perfil, Conta | ver seção 1 | ❌ |
| — | tela geral de configurações | ❌ (instância, mídia e avisos só no JSON) |

## 8. Servidor, canal e moderação

| Recurso | Oficial | toca |
|---|---|---|
| Sair (sem avisar), copiar ID, criar convite | ✅ (convite com validade e máximo de usos) | ✅ (convite simples) |
| Visão geral: editar nome, descrição, ícone, banner, canais de sistema | ✅ | 🟡 só leitura |
| Cargos: criar, cor, hoist, permissões, "ver como cargo" | ✅ | ❌ |
| Atribuir cargos a membro, apelido/identidade | ✅ | ❌ |
| Emojis do servidor (enviar, renomear, apagar) | ✅ | ❌ |
| Convites e banidos (listar, revogar, perdoar) | ✅ | ✅ |
| Castigar, expulsar, banir (com motivo e apagar histórico) | ✅ | ✅ |
| Criar, editar e apagar canal/categoria; permissões por canal; slowmode; NSFW; webhooks | ✅ | ❌ |
| Apagar servidor, pedir listagem no Discover | ✅ | ❌ |
| Lista de membros por cargo hoist | ✅ | ✅ (com gradiente) |
| Perfil: cargos, bio, status | ✅ | ✅ |
| Perfil: banner, badges, datas, amigos/grupos em comum | ✅ | ❌ |

## 9. Voz e vídeo

| Recurso | Oficial | toca |
|---|---|---|
| Entrar, sair, mutar, ensurdecer | ✅ | ✅ |
| Câmera, tela, assistir os outros | ✅ | ✅ (VP8) |
| Som da transmissão de tela | ✅ | ❌ |
| Volume por pessoa, silenciar localmente | ✅ | ✅ |
| PTT global (fora da janela) | ✅ (desktop) | ❌ (só com foco) |
| Supressão de ruído | ✅ | ❌ |
| Sons de entrar/sair/mutar | ✅ | ❌ |
| Escolher câmera | ✅ | ❌ |

## 10. O que o toca tem e o oficial não

- Discover nativo com busca, bots e **temas instaláveis**.
- Editor de temas completo, compatível com o formato do Revite.
- Comandos `/`, modo NORMAL estilo vim (j/k/r/e/d/y/o/p) e paleta de comandos (Ctrl+P).
- Duas contas lado a lado em janelas separadas.
- Confirmação de link mostrando o domínio real e decodificação de mídia isolada em seccomp.
- Leve: 49 MB e 0,7% de CPU.

---

## Prioridades sugeridas

Ordenei pelo que você mais sente no uso diário.

1. **Bug das não lidas/menções** (acima): pequeno e afeta tudo o que vem depois.
2. **Autocompletar @ # :** no campo, com lista navegável. Inserir `<@id>`, `<#id>` e
   `<%id>`, e trocar `:nome:` por emoji.
3. **Notificações do sistema:** `notify-send` via argv ou D-Bus. Nível por servidor/canal
   (tudo, só menções, nada), silenciar com duração, respeitar Ocupado/Foco e som opcional.
   Usa as mesmas chaves `notifications` do sync de configurações do Stoat.
4. **Tela de configurações** (F4?) que junta instância, mídia, notificações, digitação, idioma
   e hora, e linka para F2/F3. Edita o `config.json` por dentro do app.
5. Separador "novas mensagens", revelar spoiler, pular para a resposta.
6. Fixadas e busca (`POST /channels/{id}/search`, com `pinned: true` para as fixadas).
7. Amigos e bloqueio, criar grupo.
8. Editar o próprio perfil e sessões.
9. Gestão de servidor: canais, cargos, emojis.
