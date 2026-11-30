#!/usr/bin/env python3
"""Confere as mensagens do toca com as classes geradas dos .proto oficiais do LiveKit.
uso: PYTHONPATH=<saida do protoc> python3 tests/proto_check.py ./zig-out/bin/proto-check"""
import subprocess, sys
import livekit_rtc_pb2 as rtc

exe = sys.argv[1]
out = subprocess.run([exe], capture_output=True, text=True).stderr.strip().splitlines()
msgs = {l.split()[0]: bytes.fromhex(l.split()[1]) for l in out}
ok = True
def check(name, cond, what):
    global ok
    print(("  ok  " if cond else "  FALHA ") + name + ": " + what)
    ok &= bool(cond)

r = rtc.SignalRequest.FromString(msgs["offer"]);   check("offer", r.WhichOneof("message") == "offer" and r.offer.type == "offer" and r.offer.sdp == "v=0\r\n", str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["answer"]);  check("answer", r.answer.type == "answer" and r.answer.id == 7, str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["trickle"]); check("trickle", r.trickle.target == rtc.SUBSCRIBER and '"sdpMid":"0"' in r.trickle.candidateInit, r.trickle.candidateInit)
r = rtc.SignalRequest.FromString(msgs["addtrack"]); t = r.add_track
check("add_track", t.cid == "toca-mic-abc" and t.name == "microphone" and t.type == 0 and t.muted and t.source == 2, str(t).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["mute"]);    check("mute", r.mute.sid == "TR_x" and not r.mute.muted and r.WhichOneof("message") == "mute", str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["sub"]);     check("subscription", list(r.subscription.track_sids) == ["TR_a", "TR_b"] and r.subscription.subscribe, str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["leave"]);   check("leave", r.WhichOneof("message") == "leave" and r.leave.reason == 1, str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["ping"]);    check("ping", r.ping == 1700000000000, str(r).replace("\n", " "))
r = rtc.SignalRequest.FromString(msgs["pingreq"]); check("ping_req", r.ping_req.timestamp == 1700000000000, str(r).replace("\n", " "))

ice = rtc.ICEServer(urls=["stun:stun.l.google.com:19302", "turn:turn.exemplo.com:3478?transport=udp"], username="u:1", credential="p@ss")
res = subprocess.run([exe, ice.SerializeToString().hex()], capture_output=True, text=True).stderr
check("ICEServer -> libdatachannel", "ICE stun:stun.l.google.com:19302" in res and "ICE turn:u%3A1:p%40ss@turn.exemplo.com:3478?transport=udp" in res, res.strip().replace("\n", " | "))
sys.exit(0 if ok else 1)
