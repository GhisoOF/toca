# Temas do toca

Um tema do toca é um JSON (`*.toca-theme.json`). O formato é um superconjunto do
tema do Revite: as cores do Revite ficam com os mesmos nomes, e o resto é extra de TUI.

```json
{
  "format": "toca-theme",
  "version": 1,
  "name": "Arasaka",
  "author": "toca",
  "light": false,
  "colors": {
    "accent": "#ff1f3d",
    "background": "#070708",
    "...": "as 26 variáveis do Revite",
    "border": "#4a0d18",
    "link": null
  },
  "border": "heavy",
  "font": { "family": "JetBrainsMono Nerd Font", "size": 15, "line_height": 120 },
  "glyphs": { "prompt": "▶", "channel-text": "", "...": "..." },
  "layout": { "server-width": 18, "density": "cozy", "...": "..." }
}
```

Campos ausentes ficam com o valor do tema padrão; chaves desconhecidas ou valores
inválidos são ignorados (e contados no aviso de importação).

## Cores do Revite (`colors`)

| chave | onde aparece no toca |
|---|---|
| `accent` | destaque, títulos em foco, seleção, prompt |
| `background` | lista de servidores e fundo geral |
| `foreground` | texto principal |
| `block` | fundo de código e reações |
| `message-box` | campo de mensagem |
| `mention` | realce de mensagens que te mencionam (use alpha) |
| `success` `warning` `error` | estados, modo INSERT, erros |
| `hover` | — (guardado para compatibilidade) |
| `scrollbar-thumb` `scrollbar-track` | barra de rolagem |
| `primary-background` `primary-header` | área do chat |
| `secondary-background` `secondary-header` `secondary-foreground` | listas laterais |
| `tertiary-background` `tertiary-foreground` | spoilers, texto apagado |
| `tooltip` | — |
| `status-online` `status-away` `status-focus` `status-busy` `status-streaming` `status-invisible` | indicadores de status |

Formatos aceitos: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `rgba()`, `hsl()`,
`hsla()` e alguns nomes (`transparent`, `white`…). Ao importar do Revite, gradientes
viram a primeira cor do gradiente.

## Cores de TUI (`colors`, `null` = automático)

`border`, `border-focus`, `title`, `selection-bg`, `selection-fg`, `timestamp`, `link`,
`code-fg`, `quote`, `input-bg`, `statusbar-bg`, `statusbar-fg`, `mode-normal`,
`mode-insert`, `unread`, `cursor`.

Quando `null`, a cor é derivada das cores do Revite (ex.: `border` mistura o fundo do
chat com o texto terciário) — então um tema do Revite importado já fica coerente.

## Borda (`border`)

`single ┌─┐`, `rounded ╭─╮`, `double ╔═╗`, `heavy ┏━┓`, `ascii +-+`, `dashed ┄┆`, `none`.
As bordas são desenhadas à mão (não dependem da fonte), então ficam contínuas com
qualquer altura de linha.

## Glifos (`glyphs`)

`prompt`, `channel-text`, `channel-voice`, `channel-dm`, `channel-group`, `saved-notes`,
`home`, `status-online`, `status-away`, `status-busy`, `status-focus`,
`status-invisible`, `unread`, `mention-badge`, `reply`, `edited`, `attachment`,
`voice-speaking`, `voice-muted`, `voice-deafened`, `selected`, `scroll-thumb`,
`scroll-track`, `typing`.

Cada glifo tem até 16 bytes UTF-8 (emoji e ícones de Nerd Font valem). Caracteres de
controle e de direção bidi são recusados.

## Layout (`layout`)

| chave | valores |
|---|---|
| `server-width` `channel-width` `member-width` | colunas (8–48) |
| `show-servers` `show-channels` `show-members` | bool — painéis à mostra (`Alt+S`/`Alt+H`/`Alt+B`, `Alt+Z` ou as chaves da barra de status mudam e gravam aqui) |
| `density` | `cozy` (cabeçalho + corpo) ou `compact` (uma linha) |
| `timestamp` | `h24`, `h12`, `off` |
| `show-seconds` `group-messages` | bool |
| `gap` | 0–2 colunas entre painéis |
| `padding` | 0–4 |
| `panel-titles` `statusbar` `scrollbar` | bool |
| `opacity` | 30–100 (% da janela; precisa de compositor, ex. picom) |
| `cursor` | `block`, `bar`, `underline` |
| `cursor-blink` `show-blocked` `role-colors` `bold-names` | bool |
| `show-avatars` | bool — avatares 2×1 nas mensagens e membros, ícones dos servidores (sem: números/iniciais) |
| `image-max-rows` | 3–40 — altura máxima (linhas) de uma imagem anexada no chat (padrão 12) |

## Fonte (`font`)

`family` é qualquer nome que o fontconfig entenda (`fc-list : family`), `size` em px
(8–48), `line_height` em % (90–200). Negrito/itálico usam as variantes da família ou
são sintetizados. Emoji usam a fonte de emoji colorida do sistema automaticamente.

## Importar/exportar

No editor (F2 → aba Presets):

| tecla | ação |
|---|---|
| `Enter` | aplicar preset |
| `s` / `Ctrl+S` | salvar o tema atual como preset / sobrescrever |
| `r` | renomear |
| `d` | apagar (só os seus) |
| `i` | importar de arquivo (toca ou Revite, detectado automaticamente) |
| `v` | importar da área de transferência |
| `e` / `E` | exportar para arquivo, formato toca / Revite |
| `c` / `C` | copiar JSON para a área de transferência, formato toca / Revite |
| `u` / `Ctrl+Z` | desfazer |

O formato Revite exportado é o mesmo que o Revite usa em *Configurações → Aparência →
Exportar tema*, então dá para levar um tema feito no toca para o cliente web antigo
(e vice-versa).
