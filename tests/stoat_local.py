#!/usr/bin/env python3
"""Prepara uma instância LOCAL do Stoat (self-hosted em Docker, só localhost)
para testar o toca de ponta a ponta: contas, servidor, cargos, canais, voz.

  python3 tests/stoat_local.py setup     # cria tudo (idempotente: reaproveita)
  python3 tests/stoat_local.py homes     # só regrava os HOMEs de teste
  python3 tests/stoat_local.py info      # ids e caminhos
  python3 tests/stoat_local.py readmitir [conta]   # desbane e volta pelo convite

Cada conta ganha um HOME de teste já logado em $STATE/home-<conta>:
  HOME=$STATE/home-dono XDG_CONFIG_HOME= XDG_DATA_HOME= ./zig-out/bin/toca

Nada aqui toca o stoat.chat real. Tokens e senhas ficam em $STATE/contas.json
(0600); STATE padrão: ~/stoat-local/toca (onde está o compose da instância).
"""
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.request

API = os.environ.get("STOAT_API", "http://localhost:8880/api")
STATE = os.path.expanduser(os.environ.get("STOAT_STATE", "~/stoat-local/toca"))
CONTAS = ["dono", "mod", "alvo", "visita"]

# permissões (core/permissions/src/models/channel.rs)
P = {"ManageChannel": 0, "ManageServer": 1, "ManagePermissions": 2, "ManageRole": 3,
     "KickMembers": 6, "BanMembers": 7, "TimeoutMembers": 8, "AssignRoles": 9,
     "ManageNicknames": 11, "ManageMessages": 23}


def bits(*names):
    v = 0
    for n in names:
        v |= 1 << P[n]
    return v


def call(method, path, body=None, token=None, ok=(200, 201, 204)):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(API + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("x-session-token", token)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            raw = r.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        txt = e.read().decode(errors="replace")
        if e.code == 429:  # limite de requisições: espera e tenta de novo
            wait = json.loads(txt).get("retry_after", 1000) / 1000 + 0.2
            time.sleep(min(wait, 30))
            return call(method, path, body, token, ok)
        if e.code in ok:
            return None
        raise SystemExit(f"{method} {path}: HTTP {e.code} {txt[:300]}")


def load():
    try:
        with open(os.path.join(STATE, "contas.json")) as f:
            return json.load(f)
    except FileNotFoundError:
        return {"contas": {}}


def save(st):
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    p = os.path.join(STATE, "contas.json")
    fd = os.open(p + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(st, f, indent=2)
    os.replace(p + ".tmp", p)


def login(c):
    r = call("POST", "/auth/session/login", {"email": c["email"], "password": c["password"], "friendly_name": "toca teste"})
    c["token"], c["user_id"], c["session_id"] = r["token"], r["user_id"], r["_id"]


def conta(st, nome):
    c = st["contas"].get(nome)
    if c is None:
        c = {"email": f"{nome}@toca.local", "password": secrets.token_urlsafe(18)}
        call("POST", "/auth/account/create", {"email": c["email"], "password": c["password"]})
        login(c)
        call("POST", "/onboard/complete", {"username": nome}, c["token"])
        st["contas"][nome] = c
        save(st)
        print(f"conta {nome} criada ({c['user_id']})")
    else:
        try:
            call("GET", "/users/@me", token=c["token"])
        except SystemExit:
            login(c)
            save(st)
    return c


def setup():
    st = load()
    cs = {n: conta(st, n) for n in CONTAS}
    dono = cs["dono"]["token"]
    if "server" not in st:
        r = call("POST", "/servers/create", {"name": "Toca Local"}, dono)
        sid = r["server"]["_id"]
        geral = r["channels"][0]["_id"]
        st["server"] = sid
        save(st)
        voz = call("POST", f"/servers/{sid}/channels", {"type": "Voice", "name": "Sala de voz"}, dono)["_id"]
        regras = call("POST", f"/servers/{sid}/channels", {"type": "Text", "name": "regras"}, dono)["_id"]
        role = call("POST", f"/servers/{sid}/roles", {"name": "Moderação", "rank": 1}, dono)["id"]
        call("PATCH", f"/servers/{sid}/roles/{role}", {"colour": "#e0a030", "hoist": True}, dono)
        call("PUT", f"/servers/{sid}/permissions/{role}",
             {"permissions": {"allow": bits("KickMembers", "BanMembers", "TimeoutMembers", "ManageMessages", "ManageNicknames"), "deny": 0}}, dono)
        code = call("POST", f"/channels/{geral}/invites", None, dono)["_id"]
        for n in ["mod", "alvo", "visita"]:
            call("POST", f"/invites/{code}", None, cs[n]["token"])
        call("PATCH", f"/servers/{sid}/members/{cs['mod']['user_id']}", {"roles": [role]}, dono)
        st.update(server=sid, geral=geral, voz=voz, regras=regras, role_mod=role, invite=code)
        save(st)
        msgs = [("dono", "bem-vindos ao servidor **local** de teste do toca"),
                ("alvo", "oi! eu sou a conta-alvo (pode me expulsar/banir à vontade)"),
                ("mod", "| conta | papel |\n| --- | --- |\n| dono | dono |\n| mod | moderação |\n| alvo | alvo |")]
        for who, txt in msgs:
            call("POST", f"/channels/{geral}/messages", {"content": txt}, cs[who]["token"])
        print(f"servidor {sid} criado; convite {code}")
    # segundo servidor, de outra pessoa (para testar "Sair do servidor")
    if "server_visita" not in st:
        r = call("POST", "/servers/create", {"name": "Servidor da Visita"}, cs["visita"]["token"])
        sid2 = r["server"]["_id"]
        code2 = call("POST", f"/channels/{r['channels'][0]['_id']}/invites", None, cs["visita"]["token"])["_id"]
        call("POST", f"/invites/{code2}", None, dono)
        st.update(server_visita=sid2, invite_visita=code2)
        save(st)
        print(f"servidor da visita {sid2} criado (dono entrou)")
    homes(st)


def homes(st=None):
    st = st or load()
    for nome, c in st["contas"].items():
        h = os.path.join(STATE, f"home-{nome}")
        cfg = os.path.join(h, ".config", "toca")
        data = os.path.join(h, ".local", "share", "toca")
        os.makedirs(cfg, mode=0o700, exist_ok=True)
        os.makedirs(data, mode=0o700, exist_ok=True)
        cp = os.path.join(cfg, "config.json")
        cur = {}
        if os.path.exists(cp):
            with open(cp) as f:
                cur = json.load(f)
        cur["instance"] = API
        with open(cp, "w") as f:
            json.dump(cur, f)
        fd = os.open(os.path.join(data, "session.json"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({"_id": c["session_id"], "user_id": c["user_id"], "token": c["token"], "name": "toca teste"}, f)
    print(f"HOMEs em {STATE}/home-<conta>: {', '.join(st['contas'])}")


def readmitir(nome="alvo"):
    """Tira o ban (se houver) e põe a conta de volta no servidor pelo convite."""
    st = load()
    dono = st["contas"]["dono"]["token"]
    c = st["contas"][nome]
    call("DELETE", f"/servers/{st['server']}/bans/{c['user_id']}", token=dono, ok=(200, 204, 404))
    call("POST", f"/invites/{st['invite']}", None, c["token"], ok=(200, 201, 204, 409))
    print(f"{nome} de volta em {st['server']}")


def info():
    st = load()
    print(json.dumps({k: v for k, v in st.items() if k != "contas"}, indent=2))
    for n, c in st["contas"].items():
        print(f"{n}: {c['user_id']}  HOME={STATE}/home-{n}")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "info"
    if cmd == "readmitir":
        readmitir(*sys.argv[2:3])
    else:
        {"setup": setup, "homes": homes, "info": info}.get(cmd, info)()
