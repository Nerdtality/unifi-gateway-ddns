#!/bin/bash
# Tests unifi-ddns.sh with real downloads and a fake systemd. Run on any computer: bash test.sh
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/data" "$T/units" "$T/bin" "$T/dl"
S=$T/dl/unifi-ddns.sh
sed "s#^SELF=.*#SELF=$T/data/unifi-ddns.sh#; s#^BIN=.*#BIN=$T/data/cloudflare-ddns#; s#^UNITS=.*#UNITS=$T/units#
  s#^TTY=.*#TTY=$T/tty#; s#-d /data#-d $T/data#; s/sleep [0-9]*/sleep 0/" "$SRC/unifi-ddns.sh" >"$S"

export REAL_CURL T; REAL_CURL=$(command -v curl)
cat >"$T/bin/curl" <<'EOF'
#!/bin/bash
if [[ "$*" == *cdn-cgi/trace* ]]; then
  [[ $1 == "${NO_ROUTE:-none}" ]] && exit 7
  w=1; [[ "$*" == *eth9* ]] && w=2
  [[ $1 == -4 ]] && echo ip=192.0.2.$w || echo ip=2001:db8::$w; exit 0
fi
if [[ "$*" == *raw.githubusercontent.com* ]]; then while [[ $1 != -o ]]; do shift; done; cp "$T/dl/unifi-ddns.sh" "$2"; exit; fi
[[ -n ${FAKE_OFFLINE:-} ]] && exit 6
exec "$REAL_CURL" "$@"
EOF
cat >"$T/bin/systemd-run" <<'EOF'
#!/bin/bash
echo "$*" >"$T/ran"
echo "Detected IPv4: 192.0.2.1"; echo "Detected IPv6: ${FAKE_IP:-2001:db8::1}"
echo "Detected IPv4 (group 2): ${FAKE_IP2:-192.0.2.2}"; exit "${FAKE_RC:-0}"
EOF
cat >"$T/bin/systemctl" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/calls"
[[ $1 == cat ]] && exec test -e "$T/units/$2.service"
[[ $1 == is-active ]] && exit "${FAKE_DOWN:-0}"; exit 0
EOF
printf '#!/bin/bash\n[[ $1 == -m ]] && echo "${FAKE_ARCH:-aarch64}"\n' >"$T/bin/uname"
cat >"$T/bin/ip" <<'EOF'
#!/bin/bash
[[ "$*" == *route* ]] || exit 0
echo "default via 192.0.2.254 dev eth8 table 201"; echo "default dev br0"
[[ -n ${TWO_WANS:-} ]] && echo "default via 198.51.100.1 dev eth9 table 202"; exit 0
EOF
printf '#!/bin/bash\necho 0\n' >"$T/bin/id"
printf '#!/bin/bash\necho log\n' >"$T/bin/journalctl"
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH"

D=$T/data; B=$D/cloudflare-ddns; fail=0
answers() { printf '%s\n' "$@" >"$T/tty"; }
run() { : >"$T/calls"; OUT=$("$@" 2>&1); RC=$?; }
ok() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1 (rc=$RC)"; tail -5 <<<"$OUT"; fail=1; fi; }
tidy() { [[ ! -e $B.new && ! -e $B.prev && ! -e $B.env.new ]]; }
old() { printf "#!/bin/old\n" >"$B"; chmod 755 "$B"; rm -f "$B.digest"; }
piped() { bash -s "$@" <"$S"; }

run bash "$S";                      ok "no command shows help" '[[ $RC == 1 && $OUT == Usage* ]]'
FAKE_ARCH=x86_64 run bash "$S" install; ok "refuses other hardware" '[[ $RC == 1 && -z $(ls "$D") ]]'
run bash "$S" update;               ok "update needs an install first" '[[ $RC == 1 && $OUT == *"not installed"* ]]'
answers tok 'bad host';  run piped install; ok "rejects a bad hostname" '[[ $RC == 1 && ! -e $B.env ]] && tidy'
answers 'x"y'; run piped install; ok "rejects a bad token" '[[ $RC == 1 && ! -e $B.env ]] && tidy'
answers tok1 vpn.example.com '' '' ''; FAKE_RC=1 run piped install; ok "failed test installs nothing" '[[ $RC == 1 && ! -e $B && ! -e $B.env && -z $(ls "$T/units") ]] && tidy'
answers tok1 vpn.example.com '' '' ''; run piped install; ok "one-line install" '[[ $RC == 0 && $OUT == *INSTALLED* && -s $B && -x $D/unifi-ddns.sh && $(ls "$T/units" | wc -l) == 3 ]] && tidy'
ok "settings saved" 'grep -qx DOMAINS=vpn.example.com "$B.env" && grep -qx CLOUDFLARE_API_TOKEN=tok1 "$B.env"'
ok "says which WAN it found" '[[ $OUT == *"WAN: eth8 (only one connected)"* ]]'
ok "token is never printed" '[[ $OUT != *tok1* ]]'
ok "weekly updates on" 'grep -q "enable --now cloudflare-ddns-update.timer" "$T/calls"'
X=$D/unifi-ddns.sh
run bash "$X" status;               ok "status" '[[ $RC == 0 && $OUT == *vpn.example.com* && $OUT != *tok1* ]]'
run bash "$X" update;               ok "update when current" '[[ $RC == 0 && $OUT == Already* ]] && tidy'
old; run bash "$X" update;          ok "update replaces an old version" '[[ $RC == 0 && $OUT == *UPDATED* && $(head -c3 "$B") != "#!/" ]] && tidy'
old; FAKE_IP=2001:db8::12 run bash "$X" update; ok "keeps old when IPv6 is wrong" '[[ $RC == 1 && $(cat "$B") == "#!/bin/old" ]] && tidy'
old; FAKE_DOWN=1 run bash "$X" update; ok "goes back when it will not stay running" '[[ $RC == 1 && $(cat "$B") == "#!/bin/old" && ! -e $B.digest ]] && tidy'
old; FAKE_OFFLINE=1 run bash "$X" update; ok "keeps old when offline" '[[ $RC == 1 && $(cat "$B") == "#!/bin/old" ]] && tidy'
answers tok2 new.example.com '' ''; FAKE_RC=1 run bash "$X" config; ok "failed config keeps old settings" '[[ $RC == 1 ]] && grep -q tok1 "$B.env" && tidy'
answers tok2 new.example.com '' ''; run bash "$X" config; ok "config changes settings" '[[ $RC == 0 ]] && grep -q new.example.com "$B.env" && tidy'
answers tok2 four.example.com 2 ''; run bash "$X" config; ok "IPv4 only" '[[ $RC == 0 ]] && grep -qx IP4_DOMAINS=four.example.com "$B.env" && grep -qx IP6_PROVIDER=none "$B.env"'
answers tok2 four.example.com 2 ''; NO_ROUTE=-6 run bash "$X" config; ok "IPv4 only works without IPv6" '[[ $RC == 0 ]]'
answers tok2 six.example.com 3 '';  run bash "$X" config; ok "IPv6 only" '[[ $RC == 0 ]] && grep -qx IP6_DOMAINS=six.example.com "$B.env" && grep -qx IP4_PROVIDER=none "$B.env"'
answers tok2 vpn.example.com '' ''; NO_ROUTE=-6 run bash "$X" config; ok "both needs working IPv6" '[[ $RC == 1 && $OUT == *"No working IPv6"* ]] && grep -q six.example.com "$B.env" && tidy'
answers tok2 vpn.example.com 4;     run bash "$X" config; ok "rejects a bad choice" '[[ $RC == 1 ]] && tidy'
ok "no extra rights without a chosen WAN" 'grep -qx CapabilityBoundingSet= "$T/units/cloudflare-ddns.service"'
export TWO_WANS=1
answers tok2 a.example.com 1 eth7;  run bash "$X" config; ok "rejects an unknown WAN" '[[ $RC == 1 && $OUT == *"no WAN called eth7"* ]] && tidy'
two=(tok2 a.example.com 1 eth8 y b.example.com 2 eth9 n)
answers "${two[@]}"; run bash "$X" config; ok "one hostname per WAN" '[[ $RC == 0 && $OUT == *"Which WAN?"* && $OUT != *"only one"* ]] && grep -qx IP6_PROVIDER=cloudflare.trace@eth8 "$B.env" && grep -qx IP4_DOMAINS_2=b.example.com "$B.env" && grep -qx IP4_PROVIDER_2=cloudflare.trace@eth9 "$B.env"'
ok "chosen WAN gets CAP_NET_RAW" 'grep -qx AmbientCapabilities=CAP_NET_RAW "$T/units/cloudflare-ddns.service" && grep -q AmbientCapabilities=CAP_NET_RAW "$T/ran"'
answers "${two[@]}"; FAKE_IP2=192.0.2.1 run bash "$X" config; ok "rejects the wrong WAN address" '[[ $RC == 1 ]] && tidy'
answers tok2 new.example.com 1 '' ''; run bash "$X" config; ok "active WAN" '[[ $RC == 0 ]] && grep -qx IP4_PROVIDER=cloudflare.trace "$B.env"'
unset TWO_WANS
printf 'CLOUDFLARE_API_TOKEN=tok2\nDOMAINS=new.example.com\nPROXIED=false\n' >"$B.env"
run bash "$X" install; ok "accepts older settings files" '[[ $RC == 0 ]]'
run bash "$X" auto-update off;      ok "auto-update off" '[[ $RC == 0 ]] && grep -q "disable --now cloudflare-ddns-update.timer" "$T/calls"'
rm -f "$T/units/"*; run bash "$X" install; ok "repair keeps settings and auto-update off" '[[ $RC == 0 && $(ls "$T/units" | wc -l) == 3 ]] && grep -q new.example.com "$B.env" && ! grep -q "enable --now" "$T/calls"'
run bash "$X" auto-update on;       ok "auto-update on" '[[ $RC == 0 && ! -e $B.no-auto-update ]]'
run bash "$X" uninstall;            ok "uninstall leaves nothing behind" '[[ $RC == 0 && -z $(ls "$D") && -z $(ls "$T/units") ]]'
answers tok1 vpn.example.com '' '' n; run piped install; ok "weekly updates can be declined" '[[ $RC == 0 && $OUT == *"Weekly updates are off"* && -e $B.no-auto-update ]] && ! grep -q "enable --now" "$T/calls"'
exit $fail
