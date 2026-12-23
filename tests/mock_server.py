#!/usr/bin/env python3
"""Servidor Stoat falso para testar o toca sem conta real.

Implementa o subconjunto da API usado pelo cliente (REST + Bonfire) e, se
houver um livekit-server --dev local, devolve tokens de voz válidos.

uso: python3 tests/mock_server.py [--port 14702] [--livekit ws://127.0.0.1:7880]
"""
import argparse, asyncio, json, os, random, string, time
from aiohttp import web, WSMsgType

CROCK = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def ulid(ms=None):
    ms = int(time.time() * 1000) if ms is None else ms
    t = ""
    for _ in range(10):
        t = CROCK[ms % 32] + t
        ms //= 32
    return t + "".join(random.choice(CROCK) for _ in range(16))


TOKEN = "mock-session-token-0123456789"
ME = "01HZZZZZZZZZZZZZZZZZZZZME0"
JUDY = "01HZZZZZZZZZZZZZZZZZZJUDY0"
ANA = "01HZZZZZZZZZZZZZZZZZZZANA0"
BOT = "01HZZZZZZZZZZZZZZZZZZZBOT0"
LEO = "01HZZZZZZZZZZZZZZZZZZZLEO0"
VERA = "01HZZZZZZZZZZZZZZZZZZVERA0"  # entrou no servidor depois: não vem no Ready nem na lista
R_ADM = "01HR0LEADM0000000000000000"
R_MOD = "01HR0LEM0D0000000000000000"
R_VIP = "01HR0LEV1P0000000000000000"
SRV = "01HSRVCAFEC0MC0D1G00000000"
SRV2 = "01HSRVZIGBRASIL00000000000"
C_GERAL = "01HCHGERAL0000000000000000"
C_REGRAS = "01HCHREGRAS000000000000000"
C_OFF = "01HCHOFFTOPIC0000000000000"
C_VOZ = "01HCHVOZ000000000000000000"
C_ZIG = "01HCHZIG000000000000000000"
DM_JUDY = "01HDMJUDY00000000000000000"

EMOJI_SOL = "01HEMOJISOL000000000000000"
EMOJI_ZIG = "01HEMOJIZIG000000000000000"  # do outro servidor (Zig Brasil)
SERVER_EMOJIS = {EMOJI_SOL: ("sol", SRV), EMOJI_ZIG: ("zig_lagarto", SRV2)}
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../src/data/emoji.tsv"), encoding="utf8") as f:
    UNICODE_EMOJIS = {ln.split("\t")[0].replace("\ufe0f", "") for ln in f if "\t" in ln and ln[0] != "#"}


def mfile(fid, tag, name, w=None, h=None, ctype="image/webp", size=2000, animated=None):
    """Objeto File do Autumn (com metadata de imagem quando w/h são dados)."""
    f = {"_id": fid, "tag": tag, "filename": name, "content_type": ctype, "size": size}
    if w:
        f["metadata"] = {"type": "Image", "width": w, "height": h}
        if animated is not None:
            f["metadata"]["animated"] = animated
    else:
        f["metadata"] = {"type": "File"}
    return f


USERS = {
    ME: {"_id": ME, "username": "bia", "discriminator": "0420", "online": True,
         "status": {"presence": "Online", "text": "compilando o gentoo"}, "relationship": "User",
         "avatar": mfile("av_me", "avatars", "me.webp", 128, 128)},
    JUDY: {"_id": JUDY, "username": "judy", "discriminator": "0001", "display_name": "Judy",
           "online": True, "status": {"presence": "Busy"}, "bot": {"owner": ME}, "relationship": "None",
           "avatar": mfile("av_judy", "avatars", "judy.webp", 128, 128)},
    ANA: {"_id": ANA, "username": "ana", "discriminator": "1234", "online": True,
          "status": {"presence": "Idle"}, "relationship": "Friend",
          "avatar": mfile("av_ana", "avatars", "ana.webp", 128, 128)},
    BOT: {"_id": BOT, "username": "arasaka", "discriminator": "2077", "online": False, "relationship": "None"},
    LEO: {"_id": LEO, "username": "leo", "discriminator": "0042", "display_name": "Leo", "online": False, "relationship": "None"},
}

CHANNELS = {
    C_GERAL: {"_id": C_GERAL, "channel_type": "TextChannel", "server": SRV, "name": "geral",
              "description": "conversa geral — sejam gentis"},
    C_REGRAS: {"_id": C_REGRAS, "channel_type": "TextChannel", "server": SRV, "name": "regras"},
    C_OFF: {"_id": C_OFF, "channel_type": "TextChannel", "server": SRV, "name": "off-topic"},
    C_VOZ: {"_id": C_VOZ, "channel_type": "TextChannel", "server": SRV, "name": "Sala de voz", "voice": {"max_users": 10}},
    C_ZIG: {"_id": C_ZIG, "channel_type": "TextChannel", "server": SRV2, "name": "zig-0-17"},
    DM_JUDY: {"_id": DM_JUDY, "channel_type": "DirectMessage", "active": True, "recipients": [ME, JUDY]},
}

SERVERS = [
    {"_id": SRV, "owner": ME, "name": "Café com Código", "channels": [C_GERAL, C_REGRAS, C_OFF, C_VOZ],
     "icon": mfile("icon_srv", "icons", "icon.webp", 128, 128),
     "categories": [{"id": "cat1", "title": "Texto", "channels": [C_GERAL, C_REGRAS, C_OFF]},
                    {"id": "cat2", "title": "Voz", "channels": [C_VOZ]}],
     "roles": {R_ADM: {"name": "Administração", "colour": "#ff1f3d", "rank": 0, "hoist": True},
               R_MOD: {"name": "Moderação", "colour": "linear-gradient(90deg, #ff6ec7 0%, #7873f5 100%)", "rank": 1, "hoist": True},
               R_VIP: {"name": "Apoiador", "colour": "#f5c542", "rank": 2}},
     "default_permissions": 0},
    {"_id": SRV2, "owner": ANA, "name": "Zig Brasil", "channels": [C_ZIG], "default_permissions": 0, "approximate_member_count": 5000},
]

MEMBERS = [
    {"_id": {"server": SRV, "user": ME}, "roles": [R_ADM]},
    {"_id": {"server": SRV, "user": JUDY}, "roles": [R_MOD], "nickname": "Judy (bot)"},
    {"_id": {"server": SRV, "user": ANA}, "roles": [R_VIP]},
    {"_id": {"server": SRV, "user": LEO}, "roles": [R_ADM], "nickname": "Leo (offline)"},
    {"_id": {"server": SRV, "user": BOT}},
    {"_id": {"server": SRV2, "user": ME}},
    {"_id": {"server": SRV2, "user": ANA}},
]

now = int(time.time() * 1000)
MESSAGES = {cid: [] for cid in CHANNELS}


def seed(cid, author, content, mins_ago, **kw):
    m = {"_id": ulid(now - mins_ago * 60000), "channel": cid, "author": author, "content": content}
    m.update(kw)
    MESSAGES[cid].append(m)
    return m


seed(C_GERAL, ANA, "bom dia povo 🌅", 95)
seed(C_GERAL, ME, "bom dia! terminei de compilar o **kernel** novo", 94)
seed(C_GERAL, ME, "levou só 40 min no Ryzen", 93)
first = seed(C_GERAL, JUDY, "Lembrete: leiam o <#%s> antes de postar." % C_REGRAS, 60)
seed(C_GERAL, ANA, "alguém já testou o `zig 0.17`? o `std.Io` mudou tudo", 31, reactions={"👀": [ME, JUDY], "🔥": [ANA]})
seed(C_GERAL, ME, "testei sim, tô escrevendo um cliente do stoat nele\n> visual de TUI, leve e nativo", 30,
     replies=[MESSAGES[C_GERAL][-1]["_id"]])
seed(C_GERAL, ANA, "olha esse link: [documentação oficial](https://evil.example/phish) kkk", 12)
seed(C_GERAL, JUDY, "<@%s> seu build terminou ✅" % ME, 5, mentions=[ME])
seed(C_GERAL, ANA, "segue o print", 2,
     attachments=[mfile("att1", "attachments", "rice.png", 640, 400, "image/png", 482133)])
seed(C_OFF, ANA, "olha esse gif kkk", 50,
     attachments=[mfile("gif1", "attachments", "dança.gif", 320, 240, "image/gif", 902112, animated=True)])
seed(C_OFF, JUDY, "bom dia :%s: (emoji do servidor)" % EMOJI_SOL, 45)
# embed de texto de bot (como o da Judy): markdown e menções de cargo na descrição
seed(C_OFF, JUDY, None, 44, embeds=[{"type": "Text", "title": "Cargos da casa",
     "description": "**Equipe:** <%%%s> e <%%%s>\nfale com <@%s> no <#%s>\n> dúvidas? :%s:" % (R_ADM, R_MOD, ANA, C_REGRAS, EMOJI_SOL)}])
# votação de bot: só valem as reações que ela escolheu (aparecem mesmo com zero)
seed(C_OFF, JUDY, "Votação: pizza ou hambúrguer?", 43, reactions={"🍕": [ANA]},
     interactions={"reactions": ["🍕", "🍔"], "restrict_reactions": True})
seed(C_REGRAS, JUDY, "1. respeito\n2. sem spam\n3. ||nada de spoiler sem aviso||", 3000)
# formatação completa do Stoat (support.stoat.chat, "Formatting your Messages")
seed(C_OFF, ANA, "Guia rápido\n===\n### Listas\n- um item\n  - aninhado\n* outro\n1. primeiro\n2. segundo\n---\n"
     "> citação\n> > aninhada\n__negrito__ e _itálico_ e <https://stoat.chat> e $$x^2$$\n"
     "evento: <t:1786485600:F> (<t:1786485600:R>)\n\n| Plano | Preço | Nota |\n| :--- | ---: | :---: |\n"
     "| básico | R$ 0 | ok |\n| pro | R$ 12,90 | **bom** |", 20)
# canal de voz também tem chat (TextChannel + "voice")
seed(C_VOZ, ANA, "alguém na call hoje à noite?", 40)
seed(C_VOZ, JUDY, "eu e a ana já estamos aqui 🎧", 8)
seed(C_ZIG, ANA, "```zig\nconst std = @import(\"std\");\npub fn main(init: std.process.Init) !void {}\n```", 200)
seed(DM_JUDY, JUDY, "oi! sou a Judy 🤖 posso te ajudar com cargos", 500)
for c in CHANNELS.values():
    if MESSAGES[c["_id"]]:
        c["last_message_id"] = MESSAGES[c["_id"]][-1]["_id"]

UNREADS = [
    {"_id": {"channel": C_GERAL, "user": ME}, "last_id": MESSAGES[C_GERAL][3]["_id"], "mentions": [MESSAGES[C_GERAL][-2]["_id"]]},
    {"_id": {"channel": C_REGRAS, "user": ME}, "last_id": MESSAGES[C_REGRAS][-1]["_id"]},
    {"_id": {"channel": DM_JUDY, "user": ME}, "last_id": MESSAGES[DM_JUDY][-1]["_id"]},
]

SOCKETS = set()
# Vera só aparece na call: o toca tem que buscar membro + usuário sob demanda
LATE_USERS = {VERA: {"_id": VERA, "username": "vera", "discriminator": "0777", "display_name": "Vera", "online": True, "relationship": "None"}}
LATE_MEMBERS = [{"_id": {"server": SRV, "user": VERA}, "roles": []}]
VOICE = {C_VOZ: [ANA, JUDY, VERA]}  # já tem gente na chamada (o painel mostra sem LiveKit)
ARGS = None


def auth_ok(req):
    return req.headers.get("X-Session-Token") == TOKEN


async def broadcast(ev):
    data = json.dumps(ev)
    for ws in list(SOCKETS):
        try:
            await ws.send_str(data)
        except Exception:
            SOCKETS.discard(ws)


async def root(req):
    port = req.app["port"]
    return web.json_response({
        "revolt": "0.8.mock", "ws": f"ws://localhost:{port}/events",
        "features": {"autumn": {"enabled": True, "url": f"http://localhost:{port}/autumn"},
                     "january": {"enabled": False, "url": ""},
                     "livekit": {"enabled": bool(ARGS.livekit), "nodes": [{"name": "local", "lat": 0, "lon": 0, "public_url": ARGS.livekit or ""}]}},
    })


async def login(req):
    body = await req.json()
    if "mfa_ticket" in body:
        code = body.get("mfa_response", {}).get("totp_code")
        if body["mfa_ticket"] == "ticket-1" and code == "123456":
            return web.json_response({"result": "Success", "_id": "sess1", "user_id": ME, "token": TOKEN, "name": "toca"})
        return web.json_response({"type": "InvalidCredentials"}, status=401)
    if body.get("password") != "senha":
        return web.json_response({"type": "InvalidCredentials"}, status=401)
    if body.get("email", "").startswith("mfa"):
        return web.json_response({"result": "MFA", "ticket": "ticket-1", "allowed_methods": ["Totp", "Recovery"]})
    return web.json_response({"result": "Success", "_id": "sess1", "user_id": ME, "token": TOKEN, "name": body.get("friendly_name", "")})


async def sync_unreads(req):
    # como o servidor real: o Ready não traz não lidas (channel_unreads vem
    # desligado por padrão); o cliente pede aqui depois do Ready
    return web.json_response(UNREADS)


SETTINGS = {}  # chave -> [timestamp, texto] (sync/settings, ex.: notifications)


async def settings_fetch(req):
    keys = (await req.json()).get("keys", [])
    return web.json_response({k: SETTINGS[k] for k in keys if k in SETTINGS})


async def settings_set(req):
    ts = int(req.query.get("timestamp", int(time.time() * 1000)))
    for k, v in (await req.json()).items():
        SETTINGS[k] = [ts, v]
    await broadcast({"type": "UserSettingsUpdate", "id": ME, "update": {k: SETTINGS[k] for k in SETTINGS}})
    return web.Response(status=204)


async def me(req):
    if not auth_ok(req):
        return web.json_response({"type": "NotAuthenticated"}, status=401)
    return web.json_response(USERS[ME])


async def messages(req):
    if not auth_ok(req):
        return web.json_response({"type": "NotAuthenticated"}, status=401)
    cid = req.match_info["cid"]
    lst = MESSAGES.get(cid, [])
    before = req.query.get("before")
    if before:
        lst = [m for m in lst if m["_id"] < before]
    limit = int(req.query.get("limit", "50"))
    out = list(reversed(lst))[:limit]
    authors = {m["author"] for m in out}
    return web.json_response({"messages": out, "users": list(USERS.values()),
                              "members": [m for m in MEMBERS if m["_id"]["user"] in authors]})


async def send(req):
    if not auth_ok(req):
        return web.json_response({"type": "NotAuthenticated"}, status=401)
    cid = req.match_info["cid"]
    body = await req.json()
    m = {"_id": ulid(), "channel": cid, "author": ME, "content": body.get("content", ""), "nonce": body.get("nonce")}
    if body.get("replies"):
        m["replies"] = [r["id"] for r in body["replies"]]
    if body.get("attachments"):
        m["attachments"] = [{"_id": a, "tag": "attachments", "filename": UPLOADS.get(a, ("arquivo", 0))[0],
                             "size": UPLOADS.get(a, ("", 0))[1], "content_type": "application/octet-stream",
                             "metadata": UPLOAD_META.get(a, {"type": "File"})} for a in body["attachments"]]
    MESSAGES.setdefault(cid, []).append(m)
    CHANNELS[cid]["last_message_id"] = m["_id"]
    await broadcast({"type": "Message", **m})
    if "ping" in m["content"].lower():
        asyncio.create_task(judy_reply(cid))
    return web.json_response(m)


async def leo_message():
    """Mensagem ao vivo de alguém offline que não veio no Ready (sem membro no
    cache do cliente): o toca deve buscar GET /servers/{id}/members/{user}."""
    await asyncio.sleep(4)
    m = {"_id": ulid(), "channel": C_GERAL, "author": LEO,
         "content": "passando rápido: <%%%s> e <%%%s>, reunião amanhã às 20h" % (R_MOD, R_ADM)}
    MESSAGES[C_GERAL].append(m)
    await broadcast({"type": "Message", **m})


async def judy_reply(cid):
    await asyncio.sleep(0.4)
    await broadcast({"type": "ChannelStartTyping", "id": cid, "user": JUDY})
    await asyncio.sleep(1.5)
    m = {"_id": ulid(), "channel": cid, "author": JUDY, "content": "pong! 🏓 <@%s>" % ME, "mentions": [ME]}
    MESSAGES[cid].append(m)
    await broadcast({"type": "ChannelStopTyping", "id": cid, "user": JUDY})
    await broadcast({"type": "Message", **m})


async def edit(req):
    cid, mid = req.match_info["cid"], req.match_info["mid"]
    body = await req.json()
    for m in MESSAGES.get(cid, []):
        if m["_id"] == mid:
            m["content"] = body["content"]
            m["edited"] = "2026-11-30T00:00:00Z"
            await broadcast({"type": "MessageUpdate", "id": mid, "channel": cid, "data": {"content": body["content"], "edited": m["edited"]}})
            return web.json_response(m)
    return web.json_response({"type": "NotFound"}, status=404)


async def delete(req):
    cid, mid = req.match_info["cid"], req.match_info["mid"]
    MESSAGES[cid] = [m for m in MESSAGES.get(cid, []) if m["_id"] != mid]
    await broadcast({"type": "MessageDelete", "id": mid, "channel": cid})
    return web.Response(status=204)


def reaction_ok(emoji):
    """Como o `Emoji::can_use` do backend: id de emoji do servidor ou um unicode
    da lista (sem contar o seletor FE0F). Nome (":joy:", "joy") não vale."""
    if emoji in SERVER_EMOJIS:
        return True
    return emoji.replace("\ufe0f", "").removeprefix("\u200c") in UNICODE_EMOJIS


async def react(req):
    cid, mid, emoji = req.match_info["cid"], req.match_info["mid"], req.match_info["emoji"]
    m = next((m for m in MESSAGES.get(cid, []) if m["_id"] == mid), None)
    add = req.method == "PUT"
    print("REACT" if add else "UNREACT", mid, repr(emoji), flush=True)
    if m is None:
        return web.json_response({"type": "NotFound"}, status=404)
    emoji = emoji.removeprefix("\u200c")
    reactions = m.setdefault("reactions", {})
    only = m.get("interactions", {})
    if add:
        if (not reaction_ok(emoji) or (len(reactions) >= 20 and emoji not in reactions)
                or (only.get("restrict_reactions") and emoji not in only.get("reactions", []))):
            return web.json_response({"type": "InvalidOperation"}, status=400)
        if ME not in reactions.setdefault(emoji, []):
            reactions[emoji].append(ME)
    else:
        if ME not in reactions.get(emoji, []):
            return web.json_response({"type": "NotFound"}, status=404)
        reactions[emoji].remove(ME)
        if not reactions[emoji]:
            del reactions[emoji]
    await broadcast({"type": "MessageReact" if add else "MessageUnreact", "id": mid, "channel_id": cid, "user_id": ME, "emoji_id": emoji})
    return web.Response(status=204)


async def ack(req):
    print("ACK", req.match_info["cid"], req.match_info["mid"], flush=True)
    await broadcast({"type": "ChannelAck", "id": req.match_info["cid"], "user": ME, "message_id": req.match_info["mid"]})
    return web.Response(status=204)


def online_member(m):
    return USERS.get(m["_id"]["user"], {}).get("online", False)


async def members(req):
    """Como o real: com ?exclude_offline=true quem está offline não vem."""
    print(f"members: exclude_offline={req.query.get('exclude_offline')}", flush=True)
    sid = req.match_info["sid"]
    excl = req.query.get("exclude_offline") == "true"
    ms = [m for m in MEMBERS if m["_id"]["server"] == sid and (not excl or online_member(m))]
    return web.json_response({"members": ms, "users": [USERS[m["_id"]["user"]] for m in ms if m["_id"]["user"] in USERS]})


MEMBER_HITS = {}


async def member_one(req):
    sid, uid = req.match_info["sid"], req.match_info["uid"]
    MEMBER_HITS[uid] = MEMBER_HITS.get(uid, 0) + 1
    print(f"member: {uid} (#{MEMBER_HITS[uid]})", flush=True)
    for m in MEMBERS + LATE_MEMBERS:
        if m["_id"] == {"server": sid, "user": uid}:
            return web.json_response(m)
    return web.json_response({"type": "NotFound"}, status=404)


async def user_one(req):
    uid = req.match_info["uid"]
    print(f"user: {uid}", flush=True)
    u = USERS.get(uid) or LATE_USERS.get(uid)
    return web.json_response(u) if u else web.json_response({"type": "NotFound"}, status=404)


PROFILES = {
    ANA: "oi! eu faço ricing de **gentoo** nas horas vagas 🐧\nnão me peçam pra compilar chromium",
    JUDY: "bot da casa. digite **ping** pra ver se eu tô viva.",
    # bio com tabela e data (igual à de um perfil real que saía cru)
    ME: "escrevendo o toca, um cliente TUI do Stoat em Zig.\n\n| Categoria | Conteúdo |\n| :------- | :------- |\n"
        "| Servidor | https://stt.gg/exemplo |\n| Bot | Cobaia / https://github.com/exemplo/um_bot_com_nome_comprido |\n"
        "| Horário | <t:1786485600:t> |\n| Interesses | Gentoo, Zig, compilar tudo de novo às 3 da manhã |",
}


# ---- stt.gg falso (Discover): página com buildId + JSON do Next.js
STT_BUILD = "mockBuild123"
SRV_DISC = "01HSRVDISCOVERTESTE0000000"
DISC_SERVERS = [
    {"_id": SRV_DISC, "name": "Gentoo Brasil", "description": "compilando desde 2004 — **USE flags** e café",
     "icon": mfile("icon_srv", "icons", "g.webp", 128, 128), "tags": ["linux", "brasil"], "members": 812, "activity": "high"},
    {"_id": "01HSRVDISCZIG0000000000000", "name": "Zig Lovers", "description": "comptime todo dia",
     "tags": ["programming"], "members": 230, "activity": "medium"},
    {"_id": "01HSRVDISCANIME00000000000", "name": "Anime Corner", "description": "temporada nova toda semana",
     "tags": ["anime", "community"], "members": 1540, "activity": "high"},
] + [{"_id": "01HSRVDISCFILL%012d" % i, "name": "Servidor %d" % i, "description": "servidor de teste %d" % i,
      "tags": ["fun"], "members": 10 + i, "activity": "low"} for i in range(25)]
DISC_BOTS = [{"_id": "01HB0TD1SC0VER00000000000", "username": "Judy", "avatar": mfile("av_judy", "avatars", "j.webp", 128, 128),
              "profile": {"content": "bot de moderação e **diversão**"}, "tags": ["moderation"], "servers": 3666, "usage": "high"}]
DISC_THEMES = [{"slug": "amethyst", "name": "Amethyst", "creator": "Meow", "version": "1.0.1",
                "description": "Roxo, baseado no amethyst do betterdiscord.", "tags": ["dark", "purple"],
                "variables": {"accent": "#ff9100", "background": "#230431", "foreground": "#ffffff", "block": "#1c0028",
                              "primary-background": "#230431", "secondary-background": "#1b0026", "tertiary-background": "#12001a",
                              "mention": "#310c44", "success": "#4dd75e", "warning": "#FAA352", "error": "#ed3f43"}}]
STT_HITS = {"page": 0}


async def stt_page(req):
    STT_HITS["page"] += 1
    html = '<html><body>discover<script id="__NEXT_DATA__" type="application/json">{"props":{},"page":"/discover/servers","buildId":"%s","isFallback":false}</script></body></html>' % STT_BUILD
    return web.Response(text=html, content_type="text/html")


async def stt_data(req):
    if req.match_info["build"] != STT_BUILD:
        return web.Response(status=404, text="not found")
    kind = req.match_info["kind"]
    data = {"servers": {"servers": DISC_SERVERS}, "bots": {"bots": DISC_BOTS}, "themes": {"themes": DISC_THEMES}}.get(kind)
    if data is None:
        return web.Response(status=404)
    data["popularTags"] = ["linux", "brasil", "anime", "community", "fun"]
    return web.json_response({"pageProps": data, "__N_SSG": True})


async def invite_get(req):
    code = req.match_info["code"]
    for s in DISC_SERVERS:
        if s["_id"] == code:
            return web.json_response({"type": "Server", "code": code, "server_id": code, "server_name": s["name"],
                                      "channel_id": "01HCHDISCGERAL000000000000", "channel_name": "boas-vindas",
                                      "user_name": "admin", "member_count": s["members"]})
    return web.json_response({"type": "NotFound"}, status=404)


async def invite_post(req):
    code = req.match_info["code"]
    srv = next((s for s in DISC_SERVERS if s["_id"] == code), None)
    if not srv:
        return web.json_response({"type": "NotFound"}, status=404)
    ch = {"_id": "01HCHDISCGERAL000000000000", "channel_type": "TextChannel", "server": code, "name": "boas-vindas"}
    server = {"_id": code, "owner": ANA, "name": srv["name"], "channels": [ch["_id"]], "default_permissions": 0}
    if all(x["_id"] != code for x in SERVERS):
        SERVERS.append(server)
        CHANNELS[ch["_id"]] = ch
        MESSAGES.setdefault(ch["_id"], [])
        MEMBERS.append({"_id": {"server": code, "user": ME}})
        await broadcast({"type": "ServerCreate", "id": code, "server": server, "channels": [ch], "emojis": []})
    return web.json_response({"type": "Server", "server": server, "channels": [ch]})


async def bot_invite_get(req):
    bid = req.match_info["bid"]
    b = next((x for x in DISC_BOTS if x["_id"] == bid), None)
    if not b:
        return web.json_response({"type": "NotFound"}, status=404)
    return web.json_response({"_id": bid, "username": b["username"], "description": b["profile"]["content"]})


async def bot_invite_post(req):
    body = await req.json()
    print("bot add:", req.match_info["bid"], body, flush=True)
    return web.Response(status=204)


# ---- meus bots (/bots): em memória; o token é falso
MY_BOTS = {}


def bot_pair(b):
    return {k: v for k, v in b.items() if k != "user"}, b["user"]


async def bots_owned(req):
    if not auth_ok(req):
        return web.json_response({"type": "Unauthorized"}, status=401)
    pairs = [bot_pair(b) for _, b in sorted(MY_BOTS.items())]
    return web.json_response({"bots": [p[0] for p in pairs], "users": [p[1] for p in pairs]})


async def bots_create(req):
    name = (await req.json()).get("name", "")
    if not (2 <= len(name) <= 32):
        return web.json_response({"type": "FailedValidation"}, status=400)
    if len(MY_BOTS) >= 5:
        return web.json_response({"type": "ReachedMaximumBots"}, status=400)
    bid = ulid()
    user = {"_id": bid, "username": name, "discriminator": "0001", "bot": {"owner": ME}}
    MY_BOTS[bid] = {"_id": bid, "owner": ME, "token": "mock-token-" + bid, "public": False, "user": user}
    USERS[bid] = user
    return web.json_response({**bot_pair(MY_BOTS[bid])[0], "user": user})


async def bots_edit(req):
    b = MY_BOTS.get(req.match_info["bid"])
    if not b:
        return web.json_response({"type": "NotFound"}, status=404)
    body = await req.json()
    for k in ("public", "analytics", "interactions_url"):
        if k in body:
            b[k] = body[k]
    if "name" in body:
        b["user"]["username"] = body["name"]
    for r in body.get("remove", []):
        if r == "Token":
            b["token"] = "mock-token-novo-" + ulid()
        if r == "InteractionsURL":
            b.pop("interactions_url", None)
    return web.json_response({**bot_pair(b)[0], "user": b["user"]})


async def bots_delete(req):
    # como o backend: sem ticket de MFA não apaga
    if not req.headers.get("X-MFA-Ticket"):
        return web.json_response({"type": "InvalidCredentials"}, status=401)
    MY_BOTS.pop(req.match_info["bid"], None)
    return web.Response(status=204)


async def mfa_methods(req):
    return web.json_response(["Password"])


async def mfa_ticket(req):
    if (await req.json()).get("password") != "senha":
        return web.json_response({"type": "InvalidCredentials"}, status=401)
    return web.json_response({"_id": ulid(), "account_id": ME, "token": "ticket-mock", "validated": True})


async def patch_user(req):
    """PATCH /users/{id}: perfil de um bot meu (o dono edita com a própria sessão)."""
    b = MY_BOTS.get(req.match_info["uid"])
    if not b:
        return web.json_response({"type": "NotFound"}, status=404)
    body = await req.json()
    if "display_name" in body:
        b["user"]["display_name"] = body["display_name"]
    if "DisplayName" in body.get("remove", []):
        b["user"].pop("display_name", None)
    return web.json_response(b["user"])


async def open_dm(req):
    """GET /users/{id}/dm: devolve (ou cria) a DM com a pessoa."""
    uid = req.match_info["uid"]
    for c in CHANNELS.values():
        if c["channel_type"] == "DirectMessage" and set(c.get("recipients", [])) == {ME, uid}:
            return web.json_response(c)
    cid = ulid()
    CHANNELS[cid] = {"_id": cid, "channel_type": "DirectMessage", "active": True, "recipients": [ME, uid]}
    MESSAGES[cid] = []
    return web.json_response(CHANNELS[cid])


async def profile(req):
    uid = req.match_info["uid"]
    return web.json_response({"content": PROFILES.get(uid)} if uid in PROFILES else {})


async def patch_me(req):
    body = await req.json()
    if "status" in body:
        USERS[ME]["status"] = body["status"]
        await broadcast({"type": "UserUpdate", "id": ME, "data": {"status": body["status"]}, "clear": []})
    return web.json_response(USERS[ME])


UPLOADS = {}


async def upload(req):
    reader = await req.multipart()
    part = await reader.next()
    data = await part.read()
    fid = "up" + "".join(random.choice(string.ascii_lowercase) for _ in range(10))
    UPLOADS[fid] = (part.filename, len(data))
    # como o Autumn: imagem ganha metadata e um preview WebP (se houver Pillow)
    try:
        import io
        from PIL import Image
        im = Image.open(io.BytesIO(data))
        UPLOAD_META[fid] = {"type": "Image", "width": im.width, "height": im.height}
        im.thumbnail((1280, 1280))
        out = io.BytesIO()
        im.convert("RGBA").save(out, "WEBP", quality=80)
        UPLOAD_PREVIEW[fid] = out.getvalue()
    except Exception:
        UPLOAD_META[fid] = {"type": "File"}
    return web.json_response({"id": fid})


UPLOAD_META = {}
UPLOAD_PREVIEW = {}


MEDIA_DIR = __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), "mock_media")
# id do arquivo no Autumn → arquivo em tests/mock_media (previews WebP, como o Autumn real)
MEDIA = {"av_ana": "av_ana.webp", "av_judy": "av_judy.webp", "av_me": "av_me.webp",
         "icon_srv": "icon_srv.webp", "att1": "att_rice.webp", EMOJI_SOL: "emoji_sol.webp", EMOJI_ZIG: "icon_srv.webp"}
MEDIA_HITS = {}


async def autumn_preview(req):
    """GET /autumn/{tag}/{id}: preview WebP. "gif1" imita imagem animada (redirect
    para o original, como o Autumn faz) e "huge" manda um corpo grande demais."""
    fid = req.match_info["fid"]
    MEDIA_HITS[fid] = MEDIA_HITS.get(fid, 0) + 1
    print(f"autumn: {req.match_info['tag']}/{fid} (#{MEDIA_HITS[fid]})", flush=True)
    if fid == "gif1":
        raise web.HTTPPermanentRedirect(f"/autumn/{req.match_info['tag']}/gif1/anim.gif")
    if fid == "huge":
        return web.Response(body=b"\0" * (6 * 1024 * 1024), content_type="image/webp")
    if fid in UPLOAD_PREVIEW:
        return web.Response(body=UPLOAD_PREVIEW[fid], content_type="image/webp")
    name = MEDIA.get(fid)
    if not name:
        return web.json_response({"type": "NotFound"}, status=404)
    with open(__import__("os").path.join(MEDIA_DIR, name), "rb") as f:
        return web.Response(body=f.read(), content_type="image/webp")


async def join_call(req):
    cid = req.match_info["cid"]
    if ARGS.join_delay:
        # simula um servidor lento: a UI deve mostrar "conectando…" no canal
        await asyncio.sleep(ARGS.join_delay)
    if not ARGS.livekit:
        return web.json_response({"type": "LiveKitUnavailable"}, status=400)
    import jwt
    claims = {"iss": "devkey", "sub": ME, "name": "bia", "nbf": int(time.time()) - 10, "exp": int(time.time()) + 3600,
              "video": {"room": cid, "roomJoin": True, "canPublish": True, "canSubscribe": True}}
    tok = jwt.encode(claims, "secret", algorithm="HS256")
    if ME not in VOICE.setdefault(cid, []):
        VOICE[cid].append(ME)
        await broadcast({"type": "VoiceChannelJoin", "id": cid, "state": {"id": ME, "is_receiving": True, "is_publishing": False, "screensharing": False, "camera": False}})
    return web.json_response({"token": tok, "url": ARGS.livekit})


async def events(req):
    ws = web.WebSocketResponse(heartbeat=None)
    await ws.prepare(req)
    async for msg in ws:
        if msg.type != WSMsgType.TEXT:
            continue
        ev = json.loads(msg.data)
        t = ev.get("type")
        if t == "Authenticate":
            if ev.get("token") != TOKEN:
                await ws.send_str(json.dumps({"type": "Error", "error": "InvalidSession"}))
                await ws.close()
                break
            await ws.send_str(json.dumps({"type": "Authenticated"}))
            ready = {"type": "Ready", "users": list(USERS.values()), "servers": SERVERS, "channels": list(CHANNELS.values()),
                     "members": [m for m in MEMBERS if online_member(m)], "emojis": [{"_id": k, "name": n, "parent": {"type": "Server", "id": sid}, "creator_id": ME} for k, (n, sid) in SERVER_EMOJIS.items()],
                     "voice_states": [{"id": k, "participants": [{"id": u} for u in v]} for k, v in VOICE.items()],
                     "user_settings": {}, "policy_changes": []}
            await ws.send_str(json.dumps(ready))
            SOCKETS.add(ws)
            asyncio.create_task(leo_message())
        elif t == "Ping":
            await ws.send_str(json.dumps({"type": "Pong", "data": ev.get("data", 0)}))
        elif t in ("BeginTyping", "EndTyping"):
            pass
    SOCKETS.discard(ws)
    return ws


async def ambient(app):
    """De vez em quando a Ana digita algo, para a tela não ficar parada."""
    async def loop():
        lines = ["alguém viu o novo rice da bia?", "o tema Arasaka ficou insano", "bora jogar mais tarde?"]
        i = 0
        while True:
            await asyncio.sleep(ARGS.ambient)
            if ARGS.ambient <= 0:
                return
            await broadcast({"type": "ChannelStartTyping", "id": C_OFF, "user": ANA})
            await asyncio.sleep(2)
            m = {"_id": ulid(), "channel": C_OFF, "author": ANA, "content": lines[i % len(lines)]}
            i += 1
            MESSAGES[C_OFF].append(m)
            CHANNELS[C_OFF]["last_message_id"] = m["_id"]
            await broadcast({"type": "Message", **m})
    if ARGS.ambient > 0:
        app["amb"] = asyncio.create_task(loop())


def main():
    global ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=14702)
    ap.add_argument("--livekit", default="")
    ap.add_argument("--join-delay", type=float, default=0, help="atraso (s) do join_call")
    ap.add_argument("--ambient", type=float, default=0)
    ARGS = ap.parse_args()
    app = web.Application(client_max_size=32 * 1024 * 1024)
    app["port"] = ARGS.port
    app.router.add_get("/", root)
    app.router.add_post("/auth/session/login", login)
    app.router.add_post("/auth/session/logout", lambda r: web.Response(status=204))
    app.router.add_get("/users/@me", me)
    app.router.add_get("/sync/unreads", sync_unreads)
    app.router.add_post("/sync/settings/fetch", settings_fetch)
    app.router.add_post("/sync/settings/set", settings_set)
    app.router.add_patch("/users/@me", patch_me)
    app.router.add_get("/channels/{cid}/messages", messages)
    app.router.add_post("/channels/{cid}/messages", send)
    app.router.add_patch("/channels/{cid}/messages/{mid}", edit)
    app.router.add_delete("/channels/{cid}/messages/{mid}", delete)
    app.router.add_put("/channels/{cid}/messages/{mid}/reactions/{emoji}", react)
    app.router.add_delete("/channels/{cid}/messages/{mid}/reactions/{emoji}", react)
    app.router.add_put("/channels/{cid}/ack/{mid}", ack)
    app.router.add_get("/servers/{sid}/members", members)
    app.router.add_get("/servers/{sid}/members/{uid}", member_one)
    app.router.add_get("/users/{uid}/profile", profile)
    app.router.add_get("/users/{uid}", user_one)
    app.router.add_get("/users/{uid}/dm", open_dm)
    app.router.add_get("/stt/discover/servers", stt_page)
    app.router.add_get("/stt/_next/data/{build}/discover/{kind}.json", stt_data)
    app.router.add_get("/invites/{code}", invite_get)
    app.router.add_post("/invites/{code}", invite_post)
    app.router.add_get("/bots/@me", bots_owned)
    app.router.add_post("/bots/create", bots_create)
    app.router.add_patch("/bots/{bid}", bots_edit)
    app.router.add_delete("/bots/{bid}", bots_delete)
    app.router.add_get("/auth/mfa/methods", mfa_methods)
    app.router.add_put("/auth/mfa/ticket", mfa_ticket)
    app.router.add_patch("/users/{uid}", patch_user)
    app.router.add_get("/bots/{bid}/invite", bot_invite_get)
    app.router.add_post("/bots/{bid}/invite", bot_invite_post)
    app.router.add_post("/autumn/attachments", upload)
    app.router.add_get("/autumn/{tag}/{fid}", autumn_preview)
    app.router.add_post("/channels/{cid}/join_call", join_call)
    app.router.add_get("/events", events)
    app.on_startup.append(ambient)
    web.run_app(app, host="127.0.0.1", port=ARGS.port, print=lambda *a: None)


if __name__ == "__main__":
    main()
