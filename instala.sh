#!/bin/bash
# MOBA Bits - instala o servidor numa VPS com Ubuntu. Pode rodar de novo sem medo: ele so arruma o que faltar.
tudo(){
set -e
[ "$(id -u)" = 0 ] || { echo "Precisa entrar como root."; exit 1; }
export DEBIAN_FRONTEND=noninteractive
D=/opt/mobabits
passo(){ echo; echo "==> $*"; }
passo "1 de 6: programas basicos (uns 2 minutos)"
apt-get update -qq
apt-get install -y -qq curl unzip git openssh-client openssl ca-certificates procps ufw fail2ban unattended-upgrades python3 tzdata >/dev/null
timedatectl set-timezone America/Sao_Paulo 2>/dev/null || true
passo "2 de 6: memoria de reserva"
if [ -z "$(swapon --show --noheadings 2>/dev/null)" ]; then
  if (fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile) >/dev/null 2>&1; then grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab; else echo "sem reserva (tudo bem)"; fi
fi
passo "3 de 6: usuario so do jogo"
id mobabits >/dev/null 2>&1 || useradd --system --user-group --create-home --home-dir /home/mobabits --shell /usr/sbin/nologin mobabits
mkdir -p $D/pagina
cat > $D/atualiza.sh <<'FIM_A'
#!/bin/bash
# MOBA Bits - servidor. Roda sozinho de 5 em 5 minutos: olha o repositorio privado (so leitura), confere a assinatura
# e troca de versao quando nao tem partida rolando.
set -u
D=/opt/mobabits
exec 9>"$D/trava"; flock -n 9 || exit 0
export GIT_SSH_COMMAND="ssh -i $D/chave_github -o IdentitiesOnly=yes -o UserKnownHostsFile=$D/github_conhecido -o StrictHostKeyChecking=yes -o ConnectTimeout=20"
R=git@github.com:volpiniuchiha-commits/moba-bits.git
NOVO=$(git ls-remote "$R" refs/heads/servidor 2>/dev/null | cut -f1)
[ -n "$NOVO" ] || { echo "nao consegui falar com o GitHub"; exit 1; }
[ "$NOVO" = "$(cat "$D/commit" 2>/dev/null)" ] && exit 0
rm -rf "$D/pega"; git clone -q --depth 1 --single-branch -b servidor "$R" "$D/pega" || { echo "nao consegui baixar"; exit 1; }
trap 'rm -rf "$D/pega"' EXIT
M=$D/pega/manifesto.txt
openssl dgst -sha256 -verify "$D/chave_publica.pem" -signature "$D/pega/manifesto.sig" "$M" >/dev/null 2>&1 || { echo "ASSINATURA ERRADA: nao mexi em nada"; exit 2; }
v(){ grep -m1 "^$1=" "$M" | cut -d= -f2- | tr -cd 'A-Za-z0-9._:/=-'; }
certo(){ [ "$(sha256sum "$1" 2>/dev/null | cut -d' ' -f1)" = "$2" ]; }
NUM=$(v NUM); VERSAO=$(v VERSAO); MAXIMO=$(v MAXIMO)
[[ "$NUM" =~ ^[0-9]+$ && "$MAXIMO" =~ ^[0-9]+$ ]] || { echo "manifesto estranho"; exit 3; }
[ "$NUM" -ge "$(cat "$D/numero" 2>/dev/null || echo 0)" ] || { echo "versao mais velha: ignoro"; exit 3; }
# o GitHub nao aceita arquivo de 100 MB: o pacote pode vir em pedacos (jogo.pck.00, jogo.pck.01...). Junta e confere inteiro
if [ ! -f "$D/pega/jogo.pck" ]; then cat "$D"/pega/jogo.pck.[0-9][0-9] > "$D/pega/jogo.pck" 2>/dev/null; rm -f "$D"/pega/jogo.pck.[0-9][0-9]; fi
certo "$D/pega/jogo.pck" "$(v JOGO_SHA)" || { echo "jogo veio com defeito"; exit 4; }
echo "versao nova: $VERSAO ($NUM)"
MOTOR=""
if [ "$(cat "$D/motor.sha" 2>/dev/null)" != "$(v GODOT_SHA)" ]; then
  T=$(mktemp -d "$D/pega/g.XXXX"); curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --max-time 900 -o "$T/g.zip" "$(v GODOT_URL)"
  certo "$T/g.zip" "$(v GODOT_SHA)" || { echo "motor veio com defeito"; exit 5; }
  unzip -qo "$T/g.zip" -d "$T/x" && install -m 755 "$T"/x/Godot* "$D/motor.novo" && MOTOR=1
fi
# espera acabar a partida que estiver rolando (no maximo 40 minutos)
if pgrep -u mobabits -f -- '--partida=' >/dev/null; then
  [ -f "$D/esperando" ] || date +%s > "$D/esperando"
  [ $(( $(date +%s) - $(cat "$D/esperando") )) -lt 2400 ] && { echo "tem partida rolando: troco depois"; exit 0; }
fi
rm -f "$D/esperando"
systemctl stop mobabits 2>/dev/null
[ -n "$MOTOR" ] && mv "$D/motor.novo" "$D/motor" && v GODOT_SHA > "$D/motor.sha"
[ -f "$D/jogo.pck" ] && mv -f "$D/jogo.pck" "$D/jogo.antes.pck"
install -m 640 -g mobabits "$D/pega/jogo.pck" "$D/jogo.pck"
echo "MAXIMO=$MAXIMO" > "$D/opcoes"
systemctl start mobabits; sleep "${ESPERA:-12}"
echo "$NOVO" > "$D/commit"; echo "$NUM" > "$D/numero"
if systemctl is-active --quiet mobabits; then
  echo "$VERSAO" > "$D/versao"; echo "servidor na versao $VERSAO"; S=0
else
  echo "a versao nova nao ligou"; S=6
  if [ -f "$D/jogo.antes.pck" ]; then echo "voltando pra anterior"; mv -f "$D/jogo.antes.pck" "$D/jogo.pck"; systemctl restart mobabits; fi
fi
for f in atualiza.sh estado.sh; do
  certo "$D/pega/$f" "$(v "SHA_$f")" && ! certo "$D/$f" "$(v "SHA_$f")" && install -m 755 "$D/pega/$f" "$D/$f.novo" && mv "$D/$f.novo" "$D/$f"
done
"$D/estado.sh"
exit $S
FIM_A
cat > $D/estado.sh <<'FIM_E'
#!/bin/bash
# Sem nada: escreve a pagina publica de estado (so leitura) e guarda a copia das contas do dia.
# Pra quem cuida do servidor:   mobabits dev NICK | mobabits tira_dev NICK | mobabits email | mobabits numeros
D=/opt/mobabits; P=$D/pagina; S="/home/mobabits/.local/share/godot/app_userdata/MOBA Bits/servidor"; C="$S/certificado.crt"
ordem(){
  [ "$(systemctl is-active mobabits)" = active ] || { echo "O servidor do jogo esta desligado."; exit 1; }
  local a="$S/ordens/$(date +%s%N)"; printf '%s\n' "$*" > "$a.t"; chown mobabits:mobabits "$a.t"; chmod 640 "$a.t"; mv "$a.t" "$a.txt"
  for i in $(seq 1 20); do [ -f "$a.txt.resp" ] && { cat "$a.txt.resp"; rm -f "$a.txt.resp"; exit 0; }; sleep 0.5; done; echo "O servidor nao respondeu. Tenta de novo."; exit 1
}
case "${1:-}" in
  dev|tira_dev) [ -n "${2:-}" ] || { echo "Falta o nome. Exemplo: mobabits $1 Yokai"; exit 1; }; ordem "$@";;
  numeros) ordem numeros;;
  email)
    echo "Vou ligar o e-mail do jogo. Precisa de um Gmail so do jogo e de uma SENHA DE APP dele (16 letras)."
    read -r -p "Gmail do jogo: " M </dev/tty; read -r -s -p "Senha de app (nao aparece enquanto cola): " W </dev/tty; echo
    M=$(echo "$M" | tr -d ' '); W=$(echo "$W" | tr -cd 'A-Za-z0-9')
    [[ "$M" =~ ^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$ && ${#W} -ge 12 ]] || { echo "Nao parece certo. Roda de novo: mobabits email"; exit 1; }
    umask 077; T=$(mktemp); X=$(mktemp); trap 'rm -f "$T" "$X"' EXIT
    printf 'url = "smtps://smtp.gmail.com:465/mobabits.app"\nuser = "%s:%s"\nmail-from = "%s"\n' "$M" "$W" "$M" > "$T"
    printf 'From: MOBA Bits <%s>\r\nTo: <%s>\r\nSubject: Teste do MOBA Bits\r\n\r\nFuncionou! O jogo ja consegue mandar e-mail.\r\n' "$M" "$M" > "$X"
    echo "Testando..."
    if curl -sS --max-time 40 -K "$T" --mail-rcpt "$M" -T "$X"; then install -m 600 -o mobabits -g mobabits "$T" "$S/correio.cfg"; echo "PRONTO! E-mail ligado. Mandei um teste pra $M."; else echo "O Gmail nao aceitou. Confere se e a SENHA DE APP (nao a senha normal) e roda de novo."; exit 1; fi; exit 0;;
  "") ;;
  *) echo "Nao conheco '$1'. Da pra usar: dev NICK, tira_dev NICK, email, numeros"; exit 1;;
esac
[ -L /usr/local/bin/mobabits ] || ln -sf "$D/estado.sh" /usr/local/bin/mobabits
mkdir -p "$P"
{ echo "mobabits"; echo "versao=$(cat $D/versao 2>/dev/null)"; echo "ligado=$(systemctl is-active mobabits)"; echo "partidas=$(pgrep -u mobabits -f -- '--partida=' | wc -l)"
  grep -E '^[a-z_]+=[0-9]+$' "$S/estado.txt" 2>/dev/null; echo "email=$([ -f "$S/correio.cfg" ] && echo ligado || echo desligado)"
  free -m | awk '/^Mem/{print "memoria_livre_mb="$7} /^Swap/{print "reserva_usada_mb="$3}'; echo "carga=$(cut -d' ' -f1-3 /proc/loadavg)"; echo "reinicios=$(systemctl show -p NRestarts --value mobabits)"; echo "hora=$(date '+%F %T')"; } > "$P/.e" && mv "$P/.e" "$P/estado.txt"
[ -f "$C" ] && cp -f "$C" "$P/certificado.txt"
chmod 755 "$P"; chmod 644 "$P"/*.txt 2>/dev/null
# copia das contas: uma por dia, guarda 14 dias (so o root le)
B=$D/copias; H=$B/contas_$(date +%F).tgz
if [ -d "$S/contas" ] && [ ! -f "$H" ]; then mkdir -p "$B"; chmod 700 "$B"; tar -C "$S" -czf "$H.t" contas && chmod 600 "$H.t" && mv "$H.t" "$H"; find "$B" -name 'contas_*.tgz' -mtime +13 -delete; fi
exit 0
FIM_E
cat > $D/chave_publica.pem <<'FIM_C'
-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAv8m79Y/lg6I0Df7ohJYH
ZqPgvtA/7nBwqF2SqjfzCi1EgjQmSOKXT+nUfyTg0lr4zd8JX3QiaOI5WPLFpsyG
GidQqCJ6epEtEwJrG18+ebH0NWu7iF1Uf8RNSV8XFhwjSAP5blAb8zYZtESfx13H
qQZv2yAM2NTO8zYqNFU1KT9K4yFJu0j4bKipyRMcxZ1WUW6UWZpzcch9ZPGrCfdL
8xKCBjgtBgqBcsF9sNW45jOzcwCklW+UK65E3dcT76tAV6AG4NQ4nIdhI6XusldO
+urI2q17ZCLpaIg7MA9/sCS+W9DFMRbvBvSs4b2IYLs3+tzWKOcTtKAvhis9VZaN
8QIDAQAB
-----END PUBLIC KEY-----
FIM_C
echo 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' > $D/github_conhecido
chmod 755 $D/atualiza.sh $D/estado.sh; [ -f $D/opcoes ] || echo MAXIMO=2 > $D/opcoes
passo "4 de 6: deixando ligado pra sempre"
cat > /etc/systemd/system/mobabits.service <<'S'
[Unit]
Description=MOBA Bits - servidor
After=network-online.target
Wants=network-online.target
[Service]
User=mobabits
WorkingDirectory=/home/mobabits
Environment=MOBA_PACOTE=/opt/mobabits/jogo.pck
EnvironmentFile=/opt/mobabits/opcoes
ExecStart=/opt/mobabits/motor --headless --main-pack /opt/mobabits/jogo.pck -- --salas --porta=7777 --partidas=7800 --maximo=${MAXIMO}
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ReadWritePaths=/home/mobabits
[Install]
WantedBy=multi-user.target
S
unidade(){ # nome descricao programa ligou repete
cat > /etc/systemd/system/$1.service <<S
[Unit]
Description=MOBA Bits - $2
After=network-online.target
[Service]
Type=oneshot
ExecStart=$3
TimeoutStartSec=1800
S
cat > /etc/systemd/system/$1.timer <<S
[Unit]
Description=MOBA Bits - $2
[Timer]
OnActiveSec=$4
OnUnitActiveSec=$5
[Install]
WantedBy=timers.target
S
}
unidade mobabits-atualiza "procura versao nova" $D/atualiza.sh 2min 5min
unidade mobabits-estado "escreve o estado" $D/estado.sh 20s 1min
cat > /etc/systemd/system/mobabits-pagina.service <<'S'
[Unit]
Description=MOBA Bits - pagina de estado
After=network-online.target
[Service]
DynamicUser=true
AmbientCapabilities=CAP_NET_BIND_SERVICE
ExecStart=/usr/bin/python3 -m http.server 80 --directory /opt/mobabits/pagina
Restart=always
RestartSec=10
ProtectSystem=strict
ProtectHome=true
MemoryMax=64M
[Install]
WantedBy=multi-user.target
S
systemctl daemon-reload; systemctl enable -q mobabits mobabits-atualiza.timer mobabits-estado.timer mobabits-pagina
passo "5 de 6: protecao"
PSSH=$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)
ufw allow "${PSSH:-22}/tcp" >/dev/null; ufw allow 80/tcp >/dev/null; ufw allow 7777/udp >/dev/null; ufw allow 7800:7810/udp >/dev/null; ufw --force enable >/dev/null
printf '[sshd]\nenabled = true\nbackend = systemd\nmaxretry = 6\nbantime = 1h\n' > /etc/fail2ban/jail.d/mobabits.conf; systemctl restart fail2ban || true
passo "6 de 6: ligando no seu GitHub"
[ -f $D/chave_github ] || ssh-keygen -q -t ed25519 -N '' -C 'servidor MOBA Bits (so leitura)' -f $D/chave_github
chmod 600 $D/chave_github
export GIT_SSH_COMMAND="ssh -i $D/chave_github -o IdentitiesOnly=yes -o UserKnownHostsFile=$D/github_conhecido -o StrictHostKeyChecking=yes -o ConnectTimeout=20 -o BatchMode=yes"
abre(){ git ls-remote git@github.com:volpiniuchiha-commits/moba-bits.git refs/heads/servidor 2>/dev/null | grep -q servidor; }
if ! abre; then
  echo; echo "Falta so voce! Copia a linha abaixo INTEIRA (ela pode ser mostrada, nao e senha):"; echo
  cat $D/chave_github.pub; echo
  echo "Abre no navegador:  https://github.com/volpiniuchiha-commits/moba-bits/settings/keys/new"
  echo "Title: servidor     Key: cola a linha     NAO marca 'Allow write access'     e clica em Add key"
  echo; echo "Pode deixar esta janela aberta. Ela continua sozinha quando voce adicionar..."
  for i in $(seq 1 360); do abre && break; sleep 5; printf .; done; echo
  abre || { echo "Passou meia hora e a chave nao apareceu. Roda a mesma linha de novo quando adicionar."; exit 1; }
fi
echo "GitHub conectado! Baixando o jogo (uns 160 MB)..."
$D/atualiza.sh || true
systemctl restart mobabits-pagina; systemctl start mobabits-atualiza.timer mobabits-estado.timer; $D/estado.sh || true
sleep 2; echo; echo "=============================================="
if systemctl is-active --quiet mobabits; then echo "  PRONTO! O servidor do MOBA Bits esta no ar."; echo "  Versao $(cat $D/versao). Pode fechar esta janela."; else echo "  Algo deu errado. Manda uma foto desta tela pro Claude."; journalctl -u mobabits -n 15 --no-pager || true; fi
echo "=============================================="
}
tudo
