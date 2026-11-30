#!/bin/sh
# Teste de voz ponta a ponta contra um LiveKit local, sem Stoat:
#   docker run --rm --network host livekit/livekit-server --dev
# Dois clientes entram na mesma sala; A toca um tom de 440 Hz e B confere se
# o áudio chegou. (Para testar no stoat.chat use `toca --voice-check`.)
#
# uso: LK_URL=ws://127.0.0.1:7880 LK_KEY=devkey LK_SECRET=secret tests/voice_test.sh
# requer: python3 + pyjwt (pip install pyjwt)
set -e
cd "$(dirname "$0")/.."
: "${LK_URL:=ws://127.0.0.1:7880}" "${LK_KEY:=devkey}" "${LK_SECRET:=secret}"
TOKENS=$(python3 - <<PY
import jwt, time
def t(i):
    return jwt.encode({"iss":"$LK_KEY","sub":i,"name":i,"nbf":int(time.time())-10,"exp":int(time.time())+600,
        "video":{"room":"toca-teste","roomJoin":True,"canPublish":True,"canSubscribe":True}},"$LK_SECRET",algorithm="HS256")
print(t("toca-a"), t("toca-b"))
PY
)
zig build voice-probe "$@"
# shellcheck disable=SC2086
./zig-out/bin/voice-probe "$LK_URL" $TOKENS
