#!/bin/bash
# Cloudflare DDNS (IPv4 + IPv6) for UniFi gateways.
# Runs https://github.com/timothymiller/cloudflare-ddns as a normal service.
set -uo pipefail

SCRIPT_URL=https://raw.githubusercontent.com/Nerdtality/unifi-gateway-ddns/main/unifi-ddns.sh
SELF=/data/unifi-ddns.sh
BIN=/data/cloudflare-ddns
UNITS=/etc/systemd/system
TTY=/dev/tty
IMAGE=timothyjmiller/cloudflare-ddns
REG=https://registry-1.docker.io/v2/$IMAGE
ACCEPT='Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'
SETTINGS=$BIN.env
WEEKLY= # answer from first-time setup

die() { echo "STOP: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: $SELF <command>

  install           install, or repair after a firmware update
  uninstall         remove everything, including the saved token
  status            show the service, the update schedule and recent log
  update            install a new version of the program if there is one
  config            change hostnames, IPv4/IPv6, WAN or Cloudflare token
  auto-update on    check for a new version every week (default)
  auto-update off   only update when you run "update"
EOF
}

ask() { printf '%s' "$1"; read -r -u 3 REPLY || die "no answer"; }

# Lists WAN interfaces: anything with its own default route.
wans() {
  { ip -4 -o route show table all default; ip -6 -o route show table all default; } 2>/dev/null |
    grep -o 'dev [^ ]*' | cut -d' ' -f2 | sort -u | grep -vE '^(lo|br|wg|tun|tlprt|dummy)'
}

# Asks the setup questions and writes the answers to file $1.
ask_settings() {
  local token host kind wan list n=1 s='' v4 v6 out=''
  { exec 3<"$TTY"; } 2>/dev/null || die "no terminal to ask for settings"
  printf 'Cloudflare API token (hidden as you paste): '
  read -rs -u 3 token || die "no token entered"
  echo
  [[ $token =~ ^[A-Za-z0-9_-]+$ ]] || die "that does not look like a token"
  list=$(wans)
  [[ $(wc -l <<<"$list") -gt 1 ]] || echo "WAN: ${list:-default connection} (only one connected)"
  while :; do
    echo
    ask "Hostname, such as vpn.example.com: "; host=$REPLY
    [[ $host =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "that does not look like a hostname"

    printf 'Which addresses should it have?\n  1) IPv4 and IPv6\n  2) IPv4 only\n  3) IPv6 only\n'
    ask "Choose 1-3 [1]: "; kind=${REPLY:-1}
    [[ $kind == [123] ]] || die "choose 1, 2 or 3"

    wan=
    if [[ $(wc -l <<<"$list") -gt 1 ]]; then
      echo "Which WAN?"
      for wan in $list; do echo "  $wan  $(ip -4 -o addr show dev "$wan" 2>/dev/null | awk '{print $4; exit}')"; done
      ask "Type a name, or press Enter for whichever WAN is active: "; wan=$REPLY
      [[ -z $wan ]] || grep -qxF -- "$wan" <<<"$list" || die "no WAN called $wan"
    fi

    v4=cloudflare.trace${wan:+@$wan} v6=cloudflare.trace${wan:+@$wan}
    case $kind in
      1) out+="DOMAINS$s=$host"$'\n' ;;
      2) out+="IP4_DOMAINS$s=$host"$'\n'; v6=none ;;
      3) out+="IP6_DOMAINS$s=$host"$'\n'; v4=none ;;
    esac
    out+="IP4_PROVIDER$s=$v4"$'\n'"IP6_PROVIDER$s=$v6"$'\n'

    ask "Add another hostname? [y/N]: "
    [[ $REPLY == [Yy]* ]] || break
    n=$((n + 1)) s=_$n
  done
  if [[ ! -s $BIN.env ]]; then
    echo
    ask "Check for program updates every week and install them automatically? [Y/n]: "
    WEEKLY=yes; [[ $REPLY != [Nn]* ]] || WEEKLY=no
  fi
  exec 3<&-
  (umask 077; printf 'CLOUDFLARE_API_TOKEN=%s\nPROXIED=false\n%s' "$token" "$out" >"$1") || die "could not save settings"
}

setting() { sed -n "s/^$1=//p" "$SETTINGS"; }

# Choosing a WAN needs CAP_NET_RAW on Linux kernels older than 5.7.
caps() { if grep -q '^IP[46]_PROVIDER.*@' "$SETTINGS"; then echo CAP_NET_RAW; fi; }

# Runs program $1 once, as the same kind of limited user the service uses.
# It must find the same addresses this gateway finds itself.
try_run() {
  local out key s fam wan want checks=()
  while read -r key; do
    s=$(grep -o '_[0-9]*$' <<<"$key")
    for fam in 4 6; do
      [[ $key == DOMAINS* || $key == IP${fam}_* ]] || continue
      wan=$(setting "IP${fam}_PROVIDER$s")
      if [[ $wan == *@* ]]; then wan=${wan##*@}; else wan=; fi
      want=$(curl "-$fam" ${wan:+--interface "$wan"} -fsS -m 20 https://www.cloudflare.com/cdn-cgi/trace | sed -n 's/^ip=//p')
      [[ -n $want ]] || { echo "No working IPv$fam on ${wan:-this gateway}"; return 1; }
      checks+=("IPv$fam[^:]*: ${want//./\\.}")
    done
  done < <(grep -oE '^(IP[46]_)?DOMAINS(_[0-9]+)?' "$SETTINGS")
  [[ ${#checks[@]} -gt 0 ]] || { echo "No hostname in the settings"; return 1; }
  out=$(systemd-run --quiet --pipe --wait --collect -p DynamicUser=yes -p ProtectHome=yes \
    -p PrivateDevices=yes -p "CapabilityBoundingSet=$(caps)" -p "AmbientCapabilities=$(caps)" -p RuntimeMaxSec=120 \
    -p EnvironmentFile="$SETTINGS" --setenv=UPDATE_CRON=@once "$1" 2>&1 </dev/null) || { echo "$out"; return 1; }
  echo "$out"
  for want in "${checks[@]}"; do
    grep -qE "Detected $want[[:space:]]*\$" <<<"$out" || { echo "The program did not find the expected address"; return 1; }
  done
}

fetch() { curl -fsSL --retry 2 -m 120 -H "Authorization: Bearer $TOKEN" -H "$ACCEPT" "$REG/$1" -o "$2" || die "download failed"; }
verify() { echo "${1#sha256:}  $2" | sha256sum -c --quiet || die "download is damaged"; }
digests() { grep -o '"digest":"sha256:[0-9a-f]\{64\}"' | cut -d'"' -f4; }

# Installs the latest program, but only if it passes try_run and stays running.
# Runs in a subshell so its cleanup always happens.
do_update() (
  work=$(mktemp -d) || die "no temporary folder"
  trap 'rm -rf "$work" "$BIN.new" "$BIN.prev"' EXIT
  TOKEN=$(curl -fsS --retry 2 -m 30 "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$IMAGE:pull" | sed -E 's/.*"token":"([^"]+)".*/\1/') || die "could not reach the download site"
  fetch manifests/latest "$work/index"
  latest=$(tr -d '[:space:]' <"$work/index" | sed 's/{"mediaType"/\n&/g' | grep '"architecture":"arm64"' | digests)
  [[ $latest =~ ^sha256:[0-9a-f]{64}$ ]] || die "could not read the version list"
  if [[ -x $BIN && $(cat "$BIN.digest" 2>/dev/null) == "$latest" ]]; then echo "Already on the latest version"; exit 0; fi

  fetch "manifests/$latest" "$work/manifest"
  verify "$latest" "$work/manifest"
  for layer in $(tr -d '[:space:]' <"$work/manifest" | sed 's/.*"layers"://' | digests); do
    fetch "blobs/$layer" "$work/layer"
    verify "$layer" "$work/layer"
    tar -tzf "$work/layer" >"$work/list" || die "could not open the download"
    if grep -qx cloudflare-ddns "$work/list"; then
      tar -xzOf "$work/layer" cloudflare-ddns >"$BIN.new" || die "could not unpack the program"
    fi
  done
  [[ -s $BIN.new ]] || die "program not found in the download"
  chmod 755 "$BIN.new" || die "could not prepare the program"
  if cmp -s "$BIN.new" "$BIN"; then echo "$latest" >"$BIN.digest"; echo "Already on the latest version"; exit 0; fi

  echo "Testing the new version"
  try_run "$BIN.new" || die "the new version failed its test, so nothing was replaced"

  if [[ -e $BIN ]]; then cp -p "$BIN" "$BIN.prev" || die "could not back up the current version"; fi
  mv -f "$BIN.new" "$BIN" || die "could not replace the program"
  if systemctl cat cloudflare-ddns >/dev/null 2>&1; then
    systemctl restart cloudflare-ddns
    sleep 10
    if ! systemctl is-active --quiet cloudflare-ddns; then
      [[ -e $BIN.prev ]] && mv -f "$BIN.prev" "$BIN" && systemctl restart cloudflare-ddns
      die "the new version did not stay running, so the previous one was put back"
    fi
  fi
  echo "$latest" >"$BIN.digest"
  echo "UPDATED"
)

# Keeps a copy of this script on the gateway for later commands.
save_self() {
  if [[ -f $0 && $(basename "$0") == unifi-ddns.sh ]]; then
    [[ $0 -ef $SELF ]] || cp "$0" "$SELF" || die "could not save the script"
  else
    { curl -fsSL -m 30 "$SCRIPT_URL" -o "$SELF.new" && bash -n "$SELF.new" && mv -f "$SELF.new" "$SELF"; } ||
      { rm -f "$SELF.new"; die "could not download the script"; }
  fi
  chmod 755 "$SELF"
}

write_units() {
  cat >"$UNITS/cloudflare-ddns.service" <<EOF || return 1
[Unit]
Description=Cloudflare DDNS
Wants=network-online.target
After=network-online.target

[Service]
EnvironmentFile=$BIN.env
ExecStart=$BIN
Restart=always
RestartSec=30
DynamicUser=yes
ProtectHome=yes
PrivateDevices=yes
CapabilityBoundingSet=$(caps)
AmbientCapabilities=$(caps)

[Install]
WantedBy=multi-user.target
EOF
  cat >"$UNITS/cloudflare-ddns-update.service" <<EOF || return 1
[Unit]
Description=Update Cloudflare DDNS
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$SELF update
EOF
  cat >"$UNITS/cloudflare-ddns-update.timer" <<EOF || return 1
[Unit]
Description=Weekly Cloudflare DDNS update

[Timer]
OnCalendar=Sun 04:00
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
}

do_install() {
  trap 'rm -f "$BIN.env.new"' EXIT
  save_self
  if [[ ! -s $BIN.env ]]; then
    ask_settings "$BIN.env.new"
    SETTINGS=$BIN.env.new
  fi
  if [[ -x $BIN ]]; then
    try_run "$BIN" || die "the test failed, so the service was not changed"
  else
    do_update || die "not installed"
  fi
  if [[ $SETTINGS != "$BIN.env" ]]; then mv -f "$SETTINGS" "$BIN.env" || die "could not save settings"; fi
  SETTINGS=$BIN.env
  write_units && systemctl daemon-reload && systemctl enable cloudflare-ddns &&
    systemctl restart cloudflare-ddns || die "could not start the service"
  case $WEEKLY in
    yes) rm -f "$BIN.no-auto-update" ;;
    no) touch "$BIN.no-auto-update" ;;
  esac
  if [[ -e $BIN.no-auto-update ]]; then
    systemctl disable --now cloudflare-ddns-update.timer 2>/dev/null
    echo "Weekly updates are off"
  else
    systemctl enable --now cloudflare-ddns-update.timer || die "could not turn on weekly updates"
  fi
  sleep 5
  systemctl is-active --quiet cloudflare-ddns || die "the service did not stay running. See: $SELF status"
  echo
  echo "INSTALLED. For status, updates or uninstalling, run: $SELF"
}

do_config() {
  [[ -x $BIN ]] || die "not installed yet"
  trap 'rm -f "$BIN.env.new"' EXIT
  ask_settings "$BIN.env.new"
  SETTINGS=$BIN.env.new
  try_run "$BIN" || die "the test failed, so your old settings were kept"
  mv -f "$BIN.env.new" "$BIN.env" || die "could not save settings"
  SETTINGS=$BIN.env
  write_units && systemctl daemon-reload && systemctl restart cloudflare-ddns || die "could not apply the settings"
  echo "SAVED. Records you no longer use are not deleted, so remove them in Cloudflare."
}

do_auto_update() {
  case ${1:-} in
    on) rm -f "$BIN.no-auto-update"; systemctl enable --now cloudflare-ddns-update.timer || die "is it installed?" ;;
    off) touch "$BIN.no-auto-update"; systemctl disable --now cloudflare-ddns-update.timer || die "is it installed?" ;;
    *) usage; exit 1 ;;
  esac
  echo "Weekly updates are $1"
}

do_status() {
  echo "Service:        $(systemctl is-active cloudflare-ddns)"
  echo "Weekly updates: $(systemctl is-active cloudflare-ddns-update.timer)"
  echo "Settings:"
  grep -E '^(IP[46]_)?(DOMAINS|PROVIDER)' "$BIN.env" 2>/dev/null | sed 's/^/  /'
  echo
  journalctl -u cloudflare-ddns -n 12 --no-pager -o cat
}

do_uninstall() {
  systemctl disable --now cloudflare-ddns-update.timer cloudflare-ddns 2>/dev/null
  rm -f "$UNITS/cloudflare-ddns.service" "$UNITS/cloudflare-ddns-update.service" "$UNITS/cloudflare-ddns-update.timer"
  systemctl daemon-reload
  rm -f "$BIN" "$BIN.env" "$BIN.digest" "$BIN.no-auto-update" "$SELF"
  echo "UNINSTALLED. Your DNS records were left as they are. Delete the API token in Cloudflare if nothing else uses it."
}

main() {
  case ${1:-} in
    install | uninstall | update | config | auto-update | status) ;;
    *) usage; exit 1 ;;
  esac
  [[ $(id -u) == 0 ]] || die "run this as root"
  [[ $(uname -m) == aarch64 && -d /data ]] || die "this only works on a UniFi gateway with an arm64 processor"
  case $1 in
    install) do_install ;;
    uninstall) do_uninstall ;;
    update) [[ -s $BIN.env ]] || die "not installed yet"; do_update ;;
    config) do_config ;;
    auto-update) do_auto_update "${2:-}" ;;
    status) do_status ;;
  esac
}

main "$@"
