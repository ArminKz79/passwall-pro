#!/bin/sh
# Passwall Pro v1.0 installer / uninstaller (OpenWrt 22.03 / 24.10 = opkg, OpenWrt 25.12+ = apk).
# Usage: sh install.sh        -> asks what to do
#        sh install.sh 1      -> install      |  sh install.sh 2 -> quick update (panel files only)
#        sh install.sh 3      -> USB extra memory (extroot)
#        sh install.sh 4      -> remove completely
REPO="https://raw.githubusercontent.com/ArminKz79/passwall-pro/main"
IRD=/usr/share/passwallpro
VER=1.0
VF=/etc/passwallpro-version
# OpenWrt 22.03 has no "timeout" command: without it subscription fetch and several checks fail silently
if ! command -v timeout >/dev/null 2>&1; then
cat >/usr/bin/timeout <<'EOT'
#!/bin/sh
t=$1; shift
exec 3<&0
"$@" <&3 3<&- & p=$!
( sleep "$t"; kill $p ) >/dev/null 2>&1 3<&- & w=$!
wait $p; r=$?
kill $w 2>/dev/null
exit $r
EOT
chmod 755 /usr/bin/timeout
fi
clr(){ [ -t 1 ] && { clear 2>/dev/null || printf '\033[2J\033[H'; }; }
is_inst(){ [ -f /www/passwallpro/index.html ] && [ -f /www/cgi-bin/passwallpro-api ]; }

# v1.1: on any failure, save a report the user can send back
report(){ { echo "error: $*"; cat /tmp/sysinfo/model; grep -E "RELEASE|ARCH|TARGET" /etc/openwrt_release; uname -r; df -k /overlay /tmp; free; logread | tail -30; } >/root/wp-report.txt 2>&1; echo "Error report saved: /root/wp-report.txt  (show it with: cat /root/wp-report.txt)"; }
die(){ report "$*"; echo; echo "ERROR: $*"; echo "Installation stopped."; exit 1; }
warn(){ echo "WARNING: $*"; }
# progress: prog <percent> <text>  ->  [######----------------]  30%  text
prog(){ _n=$(( $1 / 5 )); _b=; _i=0; while [ $_i -lt 20 ]; do if [ $_i -lt $_n ]; then _b="$_b#"; else _b="$_b-"; fi; _i=$((_i+1)); done
  echo; echo; echo "----------------------------------------------"; echo "[$_b] $1%  $2"; echo "----------------------------------------------"; echo; }
free_kb(){ df -k "$1" 2>/dev/null | awk 'END{print $4+0}'; }
mem_kb(){ awk '/^MemAvailable/{a=$2}/^MemFree/{f=$2}/^Buffers/{b=$2}/^Cached/{c=$2}END{print (a?a:f+b+c)+0}' /proc/meminfo; }
mkdir -p /tmp/wp
# v1.35: GitHub through the VPN tunnel when it is up (the plain line may block / throttle GitHub), directly when it is not, and the other way round as a fallback
wpsock(){ [ -f /tmp/wp/tun_ok ] && command -v curl >/dev/null 2>&1 || return 1
  _p=$(uci -q get passwall.@global[0].tcp_node_socks_port); _p=${_p:-1070}
  netstat -lnt 2>/dev/null | grep -q "127.0.0.1:$_p " || return 1; echo 127.0.0.1:$_p; }
# wpget SECONDS URL [HEADER]  -> body on stdout
wpget(){ _t=$1; _u=$2; _h=${3:-Cache-Control: no-cache}; _s=$(wpsock); _f=/tmp/wp/g.$$
  if [ -n "$_s" ] && curl -sf -m $_t -x socks5h://$_s -H "$_h" -o $_f "$_u" 2>/dev/null && [ -s $_f ]; then cat $_f; rm -f $_f; return 0; fi
  rm -f $_f; wget -qO- -T$_t --header="$_h" "$_u" 2>/dev/null || wget -qO- -T$_t "$_u" 2>/dev/null; }
# wpdl DEST URL -> file
wpdl(){ _s=$(wpsock)
  if [ -n "$_s" ] && curl -sf -m 60 -x socks5h://$_s -H "Cache-Control: no-cache" -o "$1" "$2" 2>/dev/null; then return 0; fi
  wget -qO "$1" --header="Cache-Control: no-cache" "$2" 2>/dev/null || wget -qO "$1" "$2" 2>/dev/null; }
# fetch URL DEST MINBYTES [MARKER]: download to a temp name, check size (and marker text), then move into place
fetch(){ n=0
  while [ $n -lt 3 ]; do n=$((n+1)); rm -f "$2.part"
    case "$1" in *\?*) U="$1";; *) U="$1?t=$(date +%s)";; esac
    if wpdl "$2.part" "$U" && [ -s "$2.part" ] && [ "$(wc -c <"$2.part")" -ge "${3:-1}" ] && { [ -z "$4" ] || grep -q "$4" "$2.part"; }; then mv "$2.part" "$2"; return 0; fi
    sleep 2
  done; rm -f "$2.part"; return 1; }
# ---- package manager abstraction: opkg (24.10 and older) or apk (25.12+) ----
if command -v apk >/dev/null 2>&1 && [ ! -x /bin/opkg ] && ! command -v opkg >/dev/null 2>&1; then PM=apk
elif command -v opkg >/dev/null 2>&1; then PM=opkg; else PM=; fi
pm_has(){ if [ $PM = apk ]; then apk info -e "$1" >/dev/null 2>&1; else [ -f "/usr/lib/opkg/info/$1.control" ]; fi; }
pm_add(){ if [ $PM = apk ]; then apk add "$@"; else opkg install "$@"; fi; }
pm_del(){ if [ $PM = apk ]; then apk del "$@"; else opkg remove "$@"; fi; }
# size (KB, installed) of a package from the package lists; empty if unknown
pkg_kb(){
  if [ $PM = apk ]; then
    apk info -s "$1" 2>/dev/null | awk '/installed size:/{g=1;next} g&&NF{v=$1+0;u=$2; if(u~/^[Gg]/)v*=1048576; else if(u~/^[Mm]/)v*=1024; else if(u~/^[Kk]/)v=v; else v=v/1024; print int(v)+1; exit}'
  else
    cat /var/opkg-lists/* 2>/dev/null | awk -v p="$1" '$1=="Package:"{on=($2==p)} on&&$1=="Installed-Size:"{print int($2/1024)+1; exit}'
  fi; }

# raw.githubusercontent.com keeps "main" cached for minutes: ask the GitHub API for the newest commit and download every file from that exact commit (never stale, and all files are from the same version)
gh_repo() {
  _s=$(wpget 10 https://api.github.com/repos/ArminKz79/passwall-pro/commits/main "Accept: application/vnd.github.sha" | head -c 40)
  case "$_s" in *[!0-9a-f]*|"") return 1;; esac
  [ ${#_s} = 40 ] && REPO="https://raw.githubusercontent.com/ArminKz79/passwall-pro/$_s"
}
# host[:port] of the uhttpd that serves the panel
panel_host(){ _pt=; for _l in $(uci -q get uhttpd.main.listen_http); do case "$_l" in 0.0.0.0:*) _pt=${_l##*:};; esac; done
  case "$_pt" in ""|80) echo "$1";; *) echo "$1:$_pt";; esac; }
dl_panel() {
gh_repo
wpget 12 https://raw.githubusercontent.com/ArminKz79/passwall-pro/main/README.md >/dev/null || die "no internet (or GitHub is unreachable). Connect the router to the internet and try again."
# 1) download every panel file first: if anything is missing we stop before touching the system
W=/tmp/wpdl; rm -rf $W; mkdir -p $W/cgi-bin
fetch $REPO/www/index.html $W/index.html 20000 'Passwall Pro' || die "could not download www/index.html from $REPO (is the GitHub repo updated to v1.35?)"
fetch $REPO/www/vazirmatn.woff2 $W/vazirmatn.woff2 10000 || die "could not download www/vazirmatn.woff2"
fetch $REPO/www/cgi-bin/api $W/cgi-bin/api 5000 '^#!/bin/sh' || die "could not download www/cgi-bin/api"
fetch $REPO/www/wp-collect $W/wp-collect 500 '^#!/bin/sh' || die "could not download www/wp-collect"
fetch $REPO/www/wp-ks $W/wp-ks 500 '^#!/bin/sh' || die "could not download www/wp-ks"
fetch $REPO/www/wp-speed $W/wp-speed 500 '^#!/bin/sh' || die "could not download www/wp-speed"
fetch $REPO/www/wp-pw $W/wp-pw 500 '^#!/bin/sh' || die "could not download www/wp-pw"
fetch $REPO/www/wp-mem $W/wp-mem 500 '^#!/bin/sh' || die "could not download www/wp-mem"
fetch $REPO/www/wp-qos $W/wp-qos 500 '^#!/bin/sh' || die "could not download www/wp-qos"
fetch $REPO/www/wp-black $W/wp-black 500 '^#!/bin/sh' || die "could not download www/wp-black"
fetch $REPO/luci/menu.json $W/menu.json 20 || die "could not download luci/menu.json"
fetch $REPO/luci/main.js $W/main.js 20 || die "could not download luci/main.js"
for f in cgi-bin/api wp-collect wp-ks wp-speed wp-pw wp-mem wp-qos wp-black; do sh -n $W/$f || die "downloaded $f is damaged"; done
echo "Panel files installed and verified."
}
put_panel() {
mkdir -p /www/passwallpro /www/cgi-bin
# power-cut safe: copy every file next to its target first, flush to storage, then swap each one in with an atomic rename
PL="index.html:/www/passwallpro/index.html vazirmatn.woff2:/www/passwallpro/vazirmatn.woff2 cgi-bin/api:/www/cgi-bin/passwallpro-api"
for f in wp-collect wp-ks wp-speed wp-pw wp-mem wp-qos wp-black; do PL="$PL $f:/usr/bin/$f"; done
for x in $PL; do cp "$W/${x%%:*}" "${x#*:}.new" || die "could not copy panel files (storage full?)"; case "$x" in *.html:*|*.woff2:*) chmod 644 "${x#*:}.new";; *) chmod 755 "${x#*:}.new";; esac; done
sync
for x in $PL; do mv -f "${x#*:}.new" "${x#*:}" || die "could not install ${x#*:}"; done
sync
[ -f /etc/init.d/passwall ] && /usr/bin/wp-ks patch   # v1.5: kill switch also arms on a direct /etc/init.d/passwall restart
# black box: one line per minute + boot / clean shutdown marks (a BOOT without a shutdown before it = power cut or crash)
printf '#!/bin/sh /etc/rc.common\nSTART=99\nSTOP=01\nstart() { /usr/bin/wp-black boot; }\nstop() { /usr/bin/wp-black stop; }\n' >/etc/init.d/wp-black; chmod 755 /etc/init.d/wp-black; /etc/init.d/wp-black enable
grep -q wp-black /etc/crontabs/root 2>/dev/null || { echo "* * * * * /usr/bin/wp-black" >> /etc/crontabs/root; /etc/init.d/cron restart >/dev/null 2>&1; }
[ -s /etc/passwallpro-limits ] && ! grep -q wp-qos /etc/crontabs/root 2>/dev/null && echo "* * * * * /usr/bin/wp-qos tick" >> /etc/crontabs/root
# v2.20: a network change (modem reconnect, Wi-Fi client drop) can make Passwall reload itself: the kill switch is armed first (wp-ks hotplug), the collector releases it after verifying the tunnel
mkdir -p /etc/hotplug.d/iface
cat >/etc/hotplug.d/iface/01-passwallpro-ks <<'EOF'
#!/bin/sh
# Passwall Pro v2.20: arm the kill switch before Passwall (hotplug 98-passwall) reacts to a network change.
[ "$ACTION" = ifup ] || [ "$ACTION" = ifdown ] || exit 0
case "$INTERFACE" in lan|loopback|lo|wpguest) exit 0;; esac
[ -x /usr/bin/wp-ks ] && /usr/bin/wp-ks hotplug
exit 0
EOF
chmod 755 /etc/hotplug.d/iface/01-passwallpro-ks
# router name (System -> Hostname) is set to WRT-Pro after every install and update
if [ "$(uci -q get system.@system[0].hostname)" != WRT-Pro ]; then
  uci set system.@system[0].hostname='WRT-Pro'; uci commit system
  echo WRT-Pro >/proc/sys/kernel/hostname 2>/dev/null; /etc/init.d/system reload >/dev/null 2>&1
fi
}
put_luci() {
# LuCI menu entry: Services -> Passwall Pro (only if LuCI is installed)
if [ -d /usr/share/luci ]; then
  mkdir -p /usr/share/luci/menu.d /www/luci-static/resources/view/passwallpro
  cp $W/menu.json /usr/share/luci/menu.d/luci-app-passwallpro.json
  cp $W/main.js /www/luci-static/resources/view/passwallpro/main.js
  rm -f /tmp/luci-indexcache*; rm -rf /tmp/luci-modulecache
fi
}
# Passwall boot delay: the default 60 s start delay is cut to 1 s (a value you changed yourself is kept)
fix_delay() {
D='passwall.@global_delay[0]'
if uci -q get $D >/dev/null; then
  case "$(uci -q get $D.start_delay)" in ""|60) uci set $D.start_delay=1; uci commit passwall;; esac
fi
}

# v1.62 protection against running out of RAM (a router that runs out of memory freezes or hard-resets, and a hard reset while the USB / extroot drive
# is being written is what damages it). 1) wp-mem: cron, twice a minute, no daemon. 2) kernel settings: a free-memory reserve, and less unsaved data in RAM.
put_guard() {
if ! grep -q wp-mem /etc/crontabs/root 2>/dev/null; then
  echo "* * * * * /usr/bin/wp-mem" >> /etc/crontabs/root
  echo "* * * * * sleep 30; /usr/bin/wp-mem" >> /etc/crontabs/root
fi
mkdir -p /etc/sysctl.d
cat >/etc/sysctl.d/99-passwallpro.conf <<'EOF'
# Passwall Pro: keep a small free-memory reserve so a spike does not freeze the router
vm.min_free_kbytes=4096
# less unsaved data waiting in RAM (smaller loss / corruption window on the USB drive if the router resets, no long write stalls)
vm.dirty_background_bytes=2097152
vm.dirty_bytes=8388608
vm.dirty_expire_centisecs=1500
vm.dirty_writeback_centisecs=300
EOF
sysctl -p /etc/sysctl.d/99-passwallpro.conf >/dev/null 2>&1
}

# v2.19: download the newest Iran lists and put them where Passwall reads them (the LuCI "Direct List" page = /etc/passwall/rules),
# together with the user's own entries; the Iran part is left out when the bypass is switched off in the panel.
# Passwall is restarted only when a list really changed and Passwall is on. "iran_apply norestart" never restarts.
iran_apply() {
  mkdir -p $IRD; R=/etc/passwall/rules; [ -d $R ] || R=/usr/share/passwall/rules; mkdir -p $R
  for f in ip host; do
    if ! fetch $REPO/iran/direct_$f $IRD/iran_$f $([ $f = ip ] && echo 5000 || echo 100); then
      warn "could not download the Iran $f list (the old one is kept)"
      [ -s $IRD/iran_$f ] || { [ -s $R/direct_$f ] && cp $R/direct_$f $IRD/iran_$f; }
    fi
  done
  ON=1; [ "$(uci -q get passwallpro.main.ir)" = 0 ] && ON=0
  CHG=0
  for f in ip host; do
    { [ $ON = 1 ] && cat $IRD/iran_$f 2>/dev/null; cat /etc/passwallpro-custom.$f 2>/dev/null; } >$R/direct_$f.new
    cmp -s $R/direct_$f.new $R/direct_$f 2>/dev/null || { CHG=1; mv $R/direct_$f.new $R/direct_$f; }
    rm -f $R/direct_$f.new
  done
  if [ $CHG = 1 ]; then
    echo "Iran lists: applied to Passwall ($R)"
    if [ "$1" != norestart ] && [ "$(uci -q get passwall.@global[0].enabled)" = 1 ]; then
      if [ -x /usr/bin/wp-pw ]; then /usr/bin/wp-pw restart >/dev/null 2>&1; else /etc/init.d/passwall restart >/dev/null 2>&1; fi
    fi
  else echo "Iran lists: already up to date in Passwall"; fi
}

# Passwall ships a sample shunt node (section "myshunt", name 分流总节点) that shows up in the panel's config list: remove it
drop_shunt() {
for n in $(uci -q show passwall | sed -n "s/^passwall\.\([^.=]*\)\.remarks='分流总节点'$/\1/p"); do
  [ "$(uci -q get passwall.$n.protocol)" = _shunt ] || continue
  for o in node tcp_node udp_node; do [ "$(uci -q get passwall.@global[0].$o)" = "$n" ] && uci -q delete passwall.@global[0].$o; done
  uci -q delete passwall.$n; uci commit passwall; echo "Sample shunt node removed."
done
}

do_update() {
echo "Quick update: panel files only (Passwall, Xray and your settings are not touched)"
[ "$(id -u)" = 0 ] || die "run as root"
is_inst || die "Passwall Pro is not installed. Choose 1 (Install) first."
OLD=$(cat $VF 2>/dev/null); [ -n "$OLD" ] || OLD="older version"
prog 10 "[1/3] Installing the latest panel files"
dl_panel
# started from the panel: from here on the update can no longer be cancelled (stop if a cancel came first)
[ -z "$WPGUI" ] || mkdir /tmp/wp/upd.commit 2>/dev/null || exit 1
prog 50 "[2/3] Replacing panel files"
put_panel
fix_delay
drop_shunt
[ -x /usr/sbin/relayd ] || { echo "Installing the relay bridge package..."; { pm_add relayd && pm_add luci-proto-relay; } >/dev/null 2>&1 || { [ $PM = opkg ] && opkg update >/dev/null 2>&1 && pm_add relayd luci-proto-relay >/dev/null 2>&1; } || warn "relayd not installed; the panel retries after connecting to WiFi"; }
prog 70 "[2/3] Iran direct lists (Passwall)"
iran_apply
# v1.60+: default DNS is TCP (UDP DNS through the tunnel gives empty/poisoned answers for some sites); migrate once from older versions
if [ "$OLD" != "$VER" ] && [ "$(uci -q get passwall.@global[0].dns_mode)" = udp ]; then uci set passwall.@global[0].dns_mode=tcp; uci set passwall.@global[0].remote_dns=8.8.8.8; uci commit passwall; /usr/bin/wp-pw restart >/dev/null 2>&1; fi   # v2.20: through wp-pw (kill switch armed first)
/etc/init.d/wp-ks disable >/dev/null 2>&1; /etc/init.d/wp-ks-late disable >/dev/null 2>&1; printf '#!/bin/sh /etc/rc.common\nSTART=11\nstart() { /usr/bin/wp-ks boot; }\nstop() { :; }\n' >/etc/init.d/wp-ks; printf '#!/bin/sh /etc/rc.common\nSTART=25\nstart() { /usr/bin/wp-ks boot; }\nstop() { :; }\n' >/etc/init.d/wp-ks-late; chmod 755 /etc/init.d/wp-ks /etc/init.d/wp-ks-late; /etc/init.d/wp-ks enable; /etc/init.d/wp-ks-late enable   # v2.56: kill switch armed first (START=11) and checked again after firewall + network (START=25)
grep -q wp-collect /etc/crontabs/root 2>/dev/null || echo "* * * * * /usr/bin/wp-collect" >> /etc/crontabs/root
sed -i '/drop_caches/d' /etc/crontabs/root 2>/dev/null
put_guard
grep -q nf_conntrack_acct /etc/sysctl.conf || echo "net.netfilter.nf_conntrack_acct=1" >> /etc/sysctl.conf
sysctl -w net.netfilter.nf_conntrack_acct=1 >/dev/null 2>&1
prog 85 "[3/3] Restarting the panel"
put_luci
/etc/init.d/cron restart >/dev/null 2>&1; /etc/init.d/uhttpd restart >/dev/null 2>&1
rm -rf $W; echo "$VER" >$VF
IP=$(uci get network.lan.ipaddr 2>/dev/null); IP=${IP%%/*}
prog 100 "Done"
echo "Updated: $OLD -> v$VER"
echo "Panel : http://$(panel_host $IP)/passwallpro/  (refresh the page with Ctrl+F5)"
}

# v1.1: separate menu option: prepare a USB drive as extra memory (extroot)
do_extroot() {
[ "$(id -u)" = 0 ] || die "run as root"
[ $PM = opkg ] || die "automatic USB setup needs opkg (OpenWrt 22.03 / 24.10). Set up extroot manually."
grep -q '^/dev/sd[a-z0-9]* /overlay ' /proc/mounts && { echo "USB memory is already active. Run the installer and choose 1."; return 0; }
echo "EVERYTHING on the USB drive will be ERASED. Keep only one drive plugged in."
printf "Continue? [Y/N]: "
{ read A </dev/tty; } 2>/dev/null || read A || A=n
case "$A" in y|Y) ;; *) echo "Cancelled."; return 0;; esac
gh_repo
fetch $REPO/usb-extroot.sh /tmp/wp/extroot.sh 1000 'extroot' || die "could not download usb-extroot.sh"
echo "The router will restart at the end. After 2 minutes run the installer again and choose 1."
# installed BEFORE the overlay is copied to USB, so the single reboot at the end activates both
{ opkg update && opkg install relayd luci-proto-relay && /etc/init.d/relayd enable; } || warn "relayd was not installed now; option 1 will try again"
sh /tmp/wp/extroot.sh || die "USB setup failed (see messages above)."
}

do_install() {
prog 0 "[0/6] Checks"
[ "$(id -u)" = 0 ] || die "run as root"
. /etc/openwrt_release
grep -qs SNAPSHOT /etc/openwrt_release && die "SNAPSHOT builds are not supported."
[ -n "$PM" ] || die "neither opkg nor apk found: this does not look like OpenWrt."
command -v nft >/dev/null 2>&1 || warn "nft not found: the kill switch will not work (OpenWrt 22.03 and newer normally have it)."
RELEASE=${DISTRIB_RELEASE%.*}; ARCH=$DISTRIB_ARCH
echo "OpenWrt $DISTRIB_RELEASE / $ARCH / package manager: $PM   storage free: $(free_kb /overlay) KB   RAM available: $(mem_kb) KB"
[ "$(free_kb /overlay)" -ge 3000 ] || die "less than 3 MB free flash. Free some space first (df -h /overlay)."
# v1.1: a new install (packages + Passwall + Xray + panel) is refused up front when memory is too small
MIN_KB=60000
RAMX=
if [ ! -x /usr/bin/xray ] && [ "$(free_kb /overlay)" -lt $MIN_KB ]; then
  _no="not enough memory to install: need $((MIN_KB/1000)) MB free, only $(($(free_kb /overlay)/1000)) MB available. Nothing was installed. Set up a USB drive first (online installer: option 3)."
  # RAM mode (online, opkg only): Xray lives in RAM, the other packages still need flash
  { [ -z "$WPOFF" ] && [ $PM = opkg ] && [ "$(free_kb /overlay)" -ge 8000 ] && [ "$(mem_kb)" -ge 60000 ]; } || die "$_no"
  echo; echo "Not enough memory. RAM mode can be used instead of a USB drive:"
  echo "Xray is kept in RAM, is DOWNLOADED AGAIN after every reboot (needs direct internet), and the router may freeze if RAM runs out."
  while :; do
    printf "Use RAM mode? [Y/N]: "
    { read _a </dev/tty; } 2>/dev/null || read _a || _a=n
    case "$_a" in y|Y) RAMX=1; break;; n|N) die "$_no";; esac
  done
fi
if [ -f /etc/glversion ]; then
  warn "GL.iNet stock firmware $(cat /etc/glversion) detected."
  echo "This install removes the wan interfaces and firewall zone and changes the router address: parts of the GL.iNet web page will stop working."
  printf "Continue? [Y/N]: "
  { read _g </dev/tty; } 2>/dev/null || read _g || _g=n
  case "$_g" in y|Y) ;; *) die "cancelled, nothing was installed.";; esac
fi
dl_panel

prog 8 "[1/6] Passwall feeds"
# Mirrors of the Passwall build repo (tried in order). Package signature checking is NEVER disabled.
BASES="https://master.dl.sourceforge.net/project/openwrt-passwall-build https://ftp.iij.ad.jp/pub/sourceforge.jp/storage/g/o/op/openwrt-passwall-build"
if [ $PM = opkg ]; then
# 1a) public key: must download, look like a usign public key (comment line + "RW..." line), and be accepted by opkg-key
KEYOK=0
for B in $BASES; do
  rm -f /tmp/passwall.pub
  fetch $B/passwall.pub /tmp/passwall.pub 40 'untrusted comment' || { warn "key download failed from $B"; continue; }
  [ "$(wc -c </tmp/passwall.pub)" -le 1000 ] && [ "$(sed -n 2p /tmp/passwall.pub | cut -c1-2)" = RW ] || { warn "file from $B is not a valid public key"; continue; }
  opkg-key add /tmp/passwall.pub >/dev/null 2>&1 && { KEYOK=1; echo "Passwall signing key added (from $B)"; break; }
  warn "opkg-key could not add the key from $B"
done
[ $KEYOK = 1 ] || die "could not download a valid passwall.pub from any mirror. Check the router's internet access (SourceForge may be blocked: use a VPN/hotspot for the install)."
# 1b) feeds: pick a mirror whose feed (and signature file) is reachable, then require a clean signed 'opkg update'
touch /etc/opkg/customfeeds.conf
FEEDOK=0
for B in $BASES $BASES $BASES; do
  fetch $B/releases/packages-$RELEASE/$ARCH/passwall_luci/Packages.sig /tmp/wp.sig 40 || { warn "feed not reachable at $B"; continue; }
  sed -i '/openwrt-passwall-build/d' /etc/opkg/customfeeds.conf   # keep any other custom feeds
  for f in passwall_luci passwall_packages passwall2; do
    echo "src/gz $f $B/releases/packages-$RELEASE/$ARCH/$f" >> /etc/opkg/customfeeds.conf
  done
  rm -f /var/opkg-lists/passwall_luci /var/opkg-lists/passwall_packages /var/opkg-lists/passwall2*
  opkg update >/tmp/wp-update.log 2>&1; cat /tmp/wp-update.log
  if grep -Eiq "signature check failed|bad signature" /tmp/wp-update.log; then warn "signature check failed for feeds from $B, trying again"; sleep 3; continue; fi
  [ -s /var/opkg-lists/passwall_luci ] && [ -s /var/opkg-lists/passwall_packages ] && { FEEDOK=1; break; }
  warn "feeds from $B could not be loaded"
done
rm -f /tmp/wp.sig
else
# apk (OpenWrt 25.12+): the repository key goes to /etc/apk/keys; --allow-untrusted is NEVER used
KEYOK=0; mkdir -p /etc/apk/keys /etc/apk/repositories.d
for B in $BASES; do
  rm -f /tmp/passwall.apk.pub
  fetch $B/apk.pub /tmp/passwall.apk.pub 40 'BEGIN PUBLIC KEY' || { warn "key download failed from $B"; continue; }
  [ "$(wc -c </tmp/passwall.apk.pub)" -le 2000 ] || { warn "file from $B is not a valid public key"; continue; }
  cp /tmp/passwall.apk.pub /etc/apk/keys/passwall.pub && { KEYOK=1; echo "Passwall signing key added (from $B)"; break; }
done
[ $KEYOK = 1 ] || die "could not download a valid apk.pub from any mirror. Check the router's internet access (SourceForge may be blocked: use a VPN/hotspot for the install)."
touch /etc/apk/repositories.d/customfeeds.list
FEEDOK=0
for B in $BASES $BASES $BASES; do
  fetch $B/releases/packages-$RELEASE/$ARCH/passwall_luci/packages.adb /tmp/wp.adb 40 || { warn "feed not reachable at $B"; continue; }
  sed -i '/openwrt-passwall-build/d' /etc/apk/repositories.d/customfeeds.list   # keep any other custom feeds
  for f in passwall_packages passwall_luci passwall2; do
    echo "$B/releases/packages-$RELEASE/$ARCH/$f/packages.adb" >> /etc/apk/repositories.d/customfeeds.list
  done
  apk update >/tmp/wp-update.log 2>&1; cat /tmp/wp-update.log
  if grep -Eiq "UNTRUSTED|bad signature|signature" /tmp/wp-update.log; then warn "signature check failed for feeds from $B"; continue; fi
  grep -Eiq "^ERROR|unavailable|failed" /tmp/wp-update.log && { warn "feeds from $B could not be loaded"; continue; }
  apk search -e luci-app-passwall 2>/dev/null | grep -q . && { FEEDOK=1; break; }
  warn "feeds from $B could not be loaded"
done
rm -f /tmp/wp.adb
fi
[ $FEEDOK = 1 ] || die "Passwall feeds could not be loaded with a valid signature (check internet, DNS and the date: $(date)). If the clock is wrong, run: ntpd -q -p pool.ntp.org"
# check space NOW (before touching dnsmasq or installing anything): Xray + LuCI app + dnsmasq-full + spare
if [ ! -x /usr/bin/xray ] && [ -z "$RAMX" ]; then
  NEED=$(pkg_kb xray-core); [ -n "$NEED" ] || NEED=40000
  FREE=$(free_kb /overlay)
  echo "Space check: xray-core ~$NEED KB + ~7000 KB for the other packages; storage free: $FREE KB"
  [ "$FREE" -ge $((NEED + 7000)) ] || die "not enough storage (need about $(((NEED+7000)/1024)) MB, free: $((FREE/1024)) MB). Nothing was installed. Run the installer again, choose 3 (USB memory), then 1."
fi

prog 22 "[2/6] dnsmasq-full"
# dnsmasq-full is required. DNS is down while dnsmasq is removed, so point the router at a public resolver meanwhile.
if ! pm_has dnsmasq-full; then
  printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /tmp/resolv.conf
  pm_del dnsmasq
  pm_add dnsmasq-full || pm_add dnsmasq-full
  if ! pm_has dnsmasq-full; then
    echo "dnsmasq-full could not be installed. Restoring dnsmasq."
    pm_add dnsmasq || pm_add dnsmasq
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    die "dnsmasq-full could not be installed (original dnsmasq restored)."
  fi
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
fi

prog 35 "[3/6] Passwall + Xray (luci-app-passwall and dependencies)"
# required packages (nftables mode); the install stops if one of them fails
for p in luci-app-passwall kmod-nft-socket kmod-nft-tproxy iw; do
  pm_add $p || die "package $p could not be installed (probably no space left or no internet)."
done
[ -f /etc/init.d/passwall ] || die "Passwall install failed."
# v1.3: dnsmasq without nftset (OpenWrt 22.03): Passwall must run on iptables. Newer releases stay on nftables.
if ! dnsmasq -v 2>/dev/null | grep -qE '(^| )nftset( |$)'; then
  echo "dnsmasq has no nftset support: installing the iptables packages for Passwall..."
  for p in iptables-nft ip6tables-nft iptables-mod-tproxy iptables-mod-socket iptables-mod-iprange iptables-mod-conntrack-extra iptables-mod-extra kmod-ipt-nat kmod-ipt-nat6 ipset; do
    pm_add $p || die "package $p could not be installed (needed for iptables mode on this OpenWrt version)."
  done
  uci -q set passwall.@global_forwarding[0].prefer_nft=0; uci -q set passwall.@global_forwarding[0].use_nft=0; uci commit passwall
fi
pm_add relayd >/dev/null 2>&1 || warn "relayd could not be installed: the relay bridge will not be created"
pm_add luci-proto-relay >/dev/null 2>&1 || true   # optional; iptables packages are NOT installed (nftables mode, saves RAM and space)
# sing-box core (optional, kept for later use): only where the storage is large enough (USB extroot); a failure never stops the installation
if [ ! -x /usr/bin/sing-box ]; then
  NSB=$(pkg_kb sing-box); [ -n "$NSB" ] || NSB=45000
  if [ "$(free_kb /overlay)" -ge $((NSB+20000)) ]; then
    echo "Installing the sing-box core..."; pm_add sing-box || warn "sing-box was not installed; Passwall Pro works without it"
  else warn "sing-box skipped: not enough storage (needs ~$NSB KB, set up USB storage first)"; fi
fi
# Hysteria core (optional): same rule as sing-box, installed only when the storage is large enough
if [ ! -x /usr/bin/hysteria ]; then
  NHY=$(pkg_kb hysteria); [ -n "$NHY" ] || NHY=10000
  if [ "$(free_kb /overlay)" -gt $((NHY + 3000)) ]; then
    echo "Installing the Hysteria core..."; pm_add hysteria || warn "hysteria was not installed; Passwall Pro works without it"
  else warn "hysteria skipped: not enough storage (needs ~$NHY KB, set up USB storage first)"; fi
fi
# v1.83: miniupnpd (automatic port opening for consoles/games, Game tab). Optional and OFF: the package is tiny (~100 KB on storage) and does nothing and uses no RAM/CPU
# until it is switched on from the panel. It is only installed when there is plenty of free storage, and a failure never stops the install.
if ! pm_has miniupnpd && ! pm_has miniupnpd-nftables && [ "$(free_kb /overlay)" -ge 4000 ] 2>/dev/null; then
  pm_add miniupnpd-nftables >/dev/null 2>&1 || pm_add miniupnpd >/dev/null 2>&1 || true
  if [ -x /etc/init.d/miniupnpd ]; then
    uci -q set upnpd.config.enabled=0; uci -q commit upnpd
    /etc/init.d/miniupnpd stop >/dev/null 2>&1; /etc/init.d/miniupnpd disable >/dev/null 2>&1
    echo "miniupnpd installed (switched off; turn it on in the panel: Internet -> Game)."
  else warn "miniupnpd could not be installed (optional); UPnP stays unavailable."; fi
fi
# v1.5: tcpdump (diagnostics only: finding which domain an app contacts, e.g. to bypass one domain instead of an IP). Does nothing and uses no RAM until it is run by hand.
# Only installed when there is plenty of free storage; a failure never stops the install.
if ! command -v tcpdump >/dev/null 2>&1 && [ "$(free_kb /overlay)" -ge 6000 ] 2>/dev/null; then
  pm_add tcpdump >/dev/null 2>&1 || true
  command -v tcpdump >/dev/null 2>&1 && echo "tcpdump installed (diagnostics tool, not running)." || warn "tcpdump could not be installed (optional)."
fi
# Firewall (always): Input/Output/Forward = accept, only the lan zone, no wan zone. Applied by the reboot at the end.
if [ -f /etc/config/firewall ] && command -v uci >/dev/null 2>&1; then
  cp /etc/config/firewall /root/firewall.before-passwallpro 2>/dev/null
  for k in input output forward; do uci set firewall.@defaults[0].$k=ACCEPT; done
  uci set firewall.@defaults[0].syn_flood=1
  uci -q delete firewall.@defaults[0].flow_offloading; uci -q delete firewall.@defaults[0].flow_offloading_hw
  for t in forwarding zone; do
    i=0
    while uci -q get firewall.@$t[$i] >/dev/null 2>&1; do
      case "$t:$(uci -q get firewall.@$t[$i].name):$(uci -q get firewall.@$t[$i].src):$(uci -q get firewall.@$t[$i].dest)" in
        zone:wan*|forwarding:*:wan*|forwarding:*:*:wan*) uci delete firewall.@$t[$i] ;;
        zone:lan:*) for k in input output forward; do uci set firewall.@zone[$i].$k=ACCEPT; done; uci -q delete firewall.@zone[$i].masq; i=$((i+1)) ;;
        *) i=$((i+1)) ;;
      esac
    done
  done
  uci commit firewall && echo "Firewall: accept all, lan zone only (backup: /root/firewall.before-passwallpro)."
fi
prog 60 "[3/6] Xray core (largest package, please wait)"
if [ -n "$RAMX" ]; then
  cat >/usr/sbin/wp-ramxray <<'EOT'
#!/bin/sh
# download xray-core into RAM (/tmp); the signed package list is verified by opkg
D=/tmp/wp-xray
[ -x $D/xray ] && exit 0
mkdir -p $D
mkdir $D/lock 2>/dev/null || exit 1   # another download is running
trap 'cd /tmp; rm -rf $D/x $D/lock' EXIT INT TERM
mkdir -p $D/x && cd $D/x || exit 1
opkg update >/dev/null 2>&1
opkg download xray-core >/dev/null 2>&1 && tar -xzOf xray-core_*.ipk ./data.tar.gz | tar -xzf - ./usr/bin/xray && mv usr/bin/xray $D/xray && chmod 755 $D/xray
r=$?
[ $r = 0 ] && [ "$1" = cron ] && /etc/init.d/passwall restart >/dev/null 2>&1
exit $r
EOT
  cat >/etc/init.d/wp-ramxray <<'EOT'
#!/bin/sh /etc/rc.common
START=99
boot(){ ( n=0; until /usr/sbin/wp-ramxray; do n=$((n+1)); [ $n -lt 120 ] || exit 1; sleep 15; done; /etc/init.d/passwall restart ) >/dev/null 2>&1 </dev/null & }
start(){ /usr/sbin/wp-ramxray; }
EOT
  chmod 755 /usr/sbin/wp-ramxray /etc/init.d/wp-ramxray; /etc/init.d/wp-ramxray enable
  # check every 5 minutes: download again if Xray is missing
  touch /etc/crontabs/root; sed -i '/wp-ramxray/d' /etc/crontabs/root
  echo '*/5 * * * * /usr/sbin/wp-ramxray cron >/dev/null 2>&1' >>/etc/crontabs/root
  /etc/init.d/cron enable; /etc/init.d/cron restart
  /usr/sbin/wp-ramxray || die "Xray could not be downloaded into RAM (check internet and free RAM)."
  ln -sf /tmp/wp-xray/xray /usr/bin/xray
fi
# Xray: installed on the normal storage only (your USB extroot counts), except in RAM mode above.
if [ -x /usr/bin/xray ]; then echo "Xray already installed."
else
  NEED=$(pkg_kb xray-core); [ -n "$NEED" ] || NEED=40000
  FREE=$(free_kb /overlay)
  echo "xray-core needs about $NEED KB; storage free: $FREE KB"
  [ "$FREE" -ge $((NEED + 2500)) ] || die "not enough storage for Xray (needs about $((NEED/1024)) MB + 3 MB spare, free: $((FREE/1024)) MB). Run the installer again, choose 3 (USB memory), then 1."
  pm_add xray-core
  [ -x /usr/bin/xray ] || { pm_del xray-core >/dev/null 2>&1; die "xray-core install failed (storage full or download error)."; }
fi
# keep RAM low: nothing extra is installed into /tmp, and the connection-tracking table is capped
CM=$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 0)
if [ "$CM" -gt 32768 ]; then
  sed -i '/nf_conntrack_max/d' /etc/sysctl.conf; echo "net.netfilter.nf_conntrack_max=32768" >> /etc/sysctl.conf; sysctl -w net.netfilter.nf_conntrack_max=32768 >/dev/null 2>&1
fi

# v1.2: geoview + geoip/geosite data, so that geoip:ir and geosite:category-ir work in the bypass lists. Optional: a failure never stops the installation.
geo_install(){
  [ -z "$RAMX" ] || { warn "geo rules skipped (RAM mode)"; return 0; }
  if ! { pm_has geoview && pm_has v2ray-geoip && pm_has v2ray-geosite; }; then
    need=0; for p in geoview v2ray-geoip v2ray-geosite; do k=$(pkg_kb $p); [ -n "$k" ] || k=10000; need=$((need+k)); done
    [ "$(free_kb /overlay)" -ge $((need+5000)) ] || { warn "geo rules skipped: not enough storage (needs ~$need KB)"; return 0; }
    for p in geoview v2ray-geoip v2ray-geosite; do pm_add $p || pm_add $p || warn "$p could not be installed"; done
  fi
  pm_has geoview && pm_has v2ray-geoip && pm_has v2ray-geosite || { warn "geo rules not added"; return 0; }
  for e in ip:geoip:ir host:ir host:geosite:category-ir; do
    f=/etc/passwallpro-custom.${e%%:*}; l=${e#*:}
    [ -s $f ] && [ -n "$(tail -c1 $f)" ] && echo >>$f
    grep -qx "$l" $f 2>/dev/null || echo "$l" >>$f
  done
  echo "Geo rules added: geoip:ir, ir, geosite:category-ir"
}
geo_install

prog 82 "[4/6] Iran direct lists"
iran_apply norestart   # v2.19: download + compose (Iran list + your own entries) into the folder Passwall reads
G='passwall.@global[0]'; F='passwall.@global_forwarding[0]'
uci set $G.tcp_proxy_mode=proxy; uci set $G.udp_proxy_mode=proxy; uci set $G.remote_dns=8.8.4.4
uci set $G.dns_mode=tcp; uci set $G.udp_node=tcp; uci set $G.chn_list=0; uci set $G.enabled=0; uci set $G.localhost_proxy=1
# default DNS + list settings (Passwall DNS and Mode tabs): ChinaDNS-NG shunt, direct DNS protocol Auto, Filter Mode = Requery DNS By UDP, Remote DNS 8.8.4.4 (Google), Filter Proxy Host IPv6 on; Direct List on, Proxy / Block / GFW lists off
uci set $G.dns_shunt=chinadns-ng; uci -q delete $G.direct_dns_mode; uci set $G.dns_mode=tcp; uci set $G.remote_dns=8.8.8.8; uci set $G.filter_proxy_ipv6=1
uci set $G.use_direct_list=1; uci set $G.use_proxy_list=0; uci set $G.use_block_list=0; uci set $G.use_gfw_list=0
uci set $F.tcp_no_redir_ports=disable; uci set $F.udp_no_redir_ports=disable; uci set $F.tcp_redir_ports='1:65535'; uci set $F.udp_redir_ports='1:65535'
# Fragment, Mux and Noise stay OFF by default (set only if not configured yet, so re-installs keep your choice)
X='passwall.@global_xray[0]'
if uci -q get $X >/dev/null; then
  for o in fragment mux noise; do [ -z "$(uci -q get $X.$o)" ] && uci set $X.$o=0; done
fi
fix_delay
uci commit passwall
drop_shunt
# allow these Iranian domains to resolve to private IPs (DNS rebind protection)
for d in www.ebanksepah.ir my.irancell.ir qbank24.ir; do uci -q del_list dhcp.@dnsmasq[0].rebind_domain=$d; uci add_list dhcp.@dnsmasq[0].rebind_domain=$d; done
# IPv6 is OFF after installing (both panel switches); it can be turned on from the panel
uci set dhcp.lan.dhcpv6=disabled; uci set dhcp.lan.ra=disabled; uci set dhcp.lan.ndp=disabled; uci set dhcp.@dnsmasq[0].filter_aaaa=1
uci -q delete network.lan.ip6assign; [ -n "$(uci -q get network.wan6)" ] && uci set network.wan6.disabled=1
uci commit network
for i in $(uci -q show passwall | sed -n "s/^passwall\.\([^.=]*\)\.domain_strategy='UseIPv6v4'.*/\1/p"); do uci -q delete passwall.$i.domain_strategy; done; uci commit passwall
uci commit dhcp
/etc/init.d/odhcpd restart >/dev/null 2>&1; /etc/init.d/dnsmasq restart >/dev/null 2>&1
uci set system.@system[0].zonename='Asia/Tehran'; uci set system.@system[0].timezone='<+0330>-3:30'; uci commit system

prog 90 "[5/6] Panel files, settings, collector (cron, no daemon)"
put_panel
# v2.1: default router WiFi name/password, applied ONLY on the first install (never on update or when settings already exist)
[ -f /etc/config/passwallpro ] || FIRST_INSTALL=1
[ -f /etc/config/passwallpro ] || { touch /etc/config/passwallpro; uci set passwallpro.main=main; uci set passwallpro.main.wd=1; uci set passwallpro.main.ks=1; uci set passwallpro.main.ksv=2; uci commit passwallpro; }
uci set passwallpro.main.v6p=0; uci commit passwallpro
# kill switch is ON by default; switch existing installs from the old default (off) once
[ "$(uci -q get passwallpro.main.ksv)" = 2 ] || { uci set passwallpro.main.ks=1; uci set passwallpro.main.ksv=2; uci commit passwallpro; }
/etc/init.d/wp-ks disable >/dev/null 2>&1; /etc/init.d/wp-ks-late disable >/dev/null 2>&1; printf '#!/bin/sh /etc/rc.common\nSTART=11\nstart() { /usr/bin/wp-ks boot; }\nstop() { :; }\n' >/etc/init.d/wp-ks; printf '#!/bin/sh /etc/rc.common\nSTART=25\nstart() { /usr/bin/wp-ks boot; }\nstop() { :; }\n' >/etc/init.d/wp-ks-late; chmod 755 /etc/init.d/wp-ks /etc/init.d/wp-ks-late; /etc/init.d/wp-ks enable; /etc/init.d/wp-ks-late enable   # v2.56: kill switch armed first (START=11) and checked again after firewall + network (START=25)
uci -q get firewall.wp_ks >/dev/null && { uci -q delete firewall.wp_ks; uci commit firewall; }
# devices blocked from the old (v1-v7) firewall rules are moved to the new blocking list
for s in $(uci -q show firewall | sed -n 's/^firewall\.\(wb_[0-9a-f]*\)=rule$/\1/p'); do
  m=$(uci -q get firewall.$s.src_mac); [ -n "$m" ] && echo "$m" | tr 'A-F' 'a-f' >>/etc/passwallpro-blocked; uci -q delete firewall.$s
done
uci commit firewall; [ -s /etc/passwallpro-blocked ] && /usr/bin/wp-ks blk
grep -q nf_conntrack_acct /etc/sysctl.conf || echo "net.netfilter.nf_conntrack_acct=1" >> /etc/sysctl.conf
sysctl -w net.netfilter.nf_conntrack_acct=1 >/dev/null 2>&1
grep -q wp-collect /etc/crontabs/root 2>/dev/null || echo "* * * * * /usr/bin/wp-collect" >> /etc/crontabs/root
# older versions added an hourly drop_caches job; it only slows the router down, so remove it
sed -i '/drop_caches/d' /etc/crontabs/root 2>/dev/null
put_guard
/etc/init.d/cron enable; /etc/init.d/cron restart

prog 96 "[6/6] Web panel (served by the system uhttpd, no extra process)"
# remove the old separate uhttpd instance from earlier versions, if any
uci -q delete uhttpd.wrt; rm -rf /www/wrtpanel
# uhttpd serves only 3 requests at once by default; a few slow ones (ping, subscription info) would then block the whole panel
[ "$(uci -q get uhttpd.main.max_requests)" -ge 6 ] 2>/dev/null || uci set uhttpd.main.max_requests=6
uci commit uhttpd
/etc/init.d/uhttpd restart
# router address: read the current one, then move to 192.168.2.1 (skipped if another network already uses 192.168.2.x)
OLDIP=$(uci -q get network.lan.ipaddr); OLDIP=${OLDIP%% *}; IP=${OLDIP%%/*}; NEWIP=
if [ -n "$IP" ] && [ "$IP" != 192.168.2.1 ]; then
  if ip -4 -o addr 2>/dev/null | grep -v ' br-lan ' | grep -q ' 192\.168\.2\.'; then
    warn "the modem network already uses 192.168.2.x, router address stays $IP"
  else
    NEWIP=192.168.2.1
    case "$OLDIP" in */*) uci set network.lan.ipaddr=$NEWIP/${OLDIP#*/};; *) uci set network.lan.ipaddr=$NEWIP;; esac
    uci commit network; IP=$NEWIP
  fi
fi
put_luci
rm -rf $W
echo
echo "$VER" >$VF
if [ "$FIRST_INSTALL" = 1 ]; then
  for _s in $(uci -q show wireless | sed -n 's/^wireless\.\([^.=]*\)=wifi-iface$/\1/p'); do
    if [ "$(uci -q get wireless.$_s.mode)" = ap ] && [ "$(uci -q get wireless.$_s.network)" = lan ]; then
      uci set wireless.$_s.ssid="Passwall-Pro"; uci set wireless.$_s.key="Admin1234"; uci set wireless.$_s.encryption=psk2
      _r=$(uci -q get wireless.$_s.device); [ -n "$_r" ] && uci set wireless.$_r.disabled=0
      uci set wireless.$_s.disabled=0
    fi
  done
  uci commit wireless; ( wifi reload >/dev/null 2>&1 & )
fi
prog 100 "Done"
echo "================ Done ================"
echo
echo "Panel : http://$(panel_host $IP)/passwallpro/  (login: root + router password)"
[ "$FIRST_INSTALL" = 1 ] && echo "WiFi  : Passwall-Pro  /  Admin1234  (default, change it in the panel)"
echo "Storage free: $(free_kb /overlay) KB | RAM available: $(mem_kb) KB"
echo; echo "Passwall is OFF now. Add your link in the panel (Filter -> Import), choose a node, then turn it on."
echo "If you are ever locked out by the kill switch, run over SSH: /usr/bin/wp-ks off   (turns the kill switch off; turn it on again from the panel)"
echo "=============================================="
echo
[ -n "$NEWIP" ] && echo " Router address changed: ${OLDIP%%/*} -> $NEWIP"
# online: ask for the new password here (it is both the router password and the panel password)
if [ -z "$WPOFF" ] && ( : </dev/tty ) 2>/dev/null; then
  echo; echo "Set a password (used for the Router AND for Passwall Pro). Type it twice; nothing is shown while typing."
  _ok=; for _i in 1 2 3; do passwd root </dev/tty && { _ok=1; break; }; done
  [ -n "$_ok" ] || warn "password NOT changed. Set it later with: passwd"
fi
if [ -n "$WPOFF" ] && [ -f /etc/wp-onereboot ]; then echo " Applying settings, no second restart. Wait 1 minute, then open: http://$(panel_host $IP)/passwallpro/"; else echo " The router restarts in 10 seconds. Wait 2 minutes, then open: http://$(panel_host $IP)/passwallpro/"; fi
echo "=============================================="
echo
# remove the wan / wan6 interfaces if they exist (at the very end: the online install needs internet until now; applied by the reboot)
for i in wan wan6; do uci -q get network.$i >/dev/null && uci -q delete network.$i && echo "Interface removed: $i"; done
uci commit network
# always: flush to disk, free the RAM cache, then reboot
sync; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
# the restart / apply step. Offline: the computer script runs it after it has asked for the password
if [ -f /etc/wp-onereboot ]; then
  rm -f /etc/wp-onereboot
  APPLY='( sleep 5; /etc/init.d/network restart; for s in firewall dnsmasq uhttpd cron passwall; do /etc/init.d/$s restart; done; wifi reload ) >/dev/null 2>&1 </dev/null &'
else
  APPLY='( sleep 10; reboot ) >/dev/null 2>&1 </dev/null &'
fi
if [ -n "$WPOFF" ]; then echo "$APPLY" >/tmp/wp-apply.sh; else eval "$APPLY"; fi
}

do_uninstall() {
echo "[1/4] Stopping collector and web panel"
[ -x /usr/sbin/wp-ramxray ] && { sed -i '/wp-ramxray/d' /etc/crontabs/root; /etc/init.d/wp-ramxray disable 2>/dev/null; rm -rf /usr/sbin/wp-ramxray /etc/init.d/wp-ramxray /tmp/wp-xray; rm -f /usr/bin/xray; }
/etc/init.d/wp-black disable 2>/dev/null; rm -f /etc/init.d/wp-black /usr/bin/wp-black /etc/passwallpro-black.off
/usr/bin/wp-ks unpatch 2>/dev/null; /usr/bin/wp-ks disarm force 2>/dev/null; nft delete table inet wpks6 >/dev/null 2>&1; rm -f /etc/hotplug.d/iface/01-passwallpro-ks; rm -f /etc/hotplug.d/iface/90-passwallpro-relay; /usr/bin/wp-ks unblk 2>/dev/null; /etc/init.d/wp-ks disable 2>/dev/null; /etc/init.d/wp-ks-late disable 2>/dev/null; rm -f /etc/init.d/wp-ks /etc/init.d/wp-ks-late /usr/bin/wp-ks
/usr/bin/wp-qos clear 2>/dev/null; sed -i '/wp-collect/d;/wp-mem/d;/wp-qos/d;/wp-black/d;/drop_caches/d' /etc/crontabs/root 2>/dev/null; /etc/init.d/cron restart >/dev/null 2>&1
uci -q delete uhttpd.wrt; uci commit uhttpd; /etc/init.d/uhttpd restart >/dev/null 2>&1
echo "[2/4] Removing settings created by the panel (guest WiFi, blocks, kill switch, subscriptions)"
for s in $(uci -q show firewall | sed -n 's/^firewall\.\(wb_[0-9a-f]*\|wp_ks\|wpg_[a-z]*\|wp_wan[a-z]*\)=.*/\1/p'); do uci -q delete firewall.$s; done
for s in $(uci -q show passwall | sed -n "s/^passwall\.\(wd_[0-9a-f]*\|wp_guest\)=acl_rule$/\1/p; s/^passwall\.\([^.=]*\)\.remark='\(WRTPanel\|Passwall Pro\).*/\1/p"); do uci -q delete passwall.$s; done
HAD_GUEST=$(uci -q get wireless.wp_guest)$(uci -q get wireless.wp_sta)
uci -q delete wireless.wp_guest; uci -q delete wireless.wp_sta; uci -q delete network.wwan; uci -q delete network.Bridge; uci -q delete dhcp.lan.ignore; uci -q delete network.wpguest; uci -q delete dhcp.wpguest; uci -q delete firewall.wp_relaynat && uci commit firewall
uci commit firewall; uci commit passwall; uci commit wireless; uci commit network; uci commit dhcp
echo "[3/4] Removing files"
rm -f /usr/share/luci/menu.d/luci-app-passwallpro.json; rm -rf /www/luci-static/resources/view/passwallpro; rm -f /tmp/luci-indexcache*; rm -rf /tmp/luci-modulecache
rm -rf /www/passwallpro /www/wrtpanel /www/cgi-bin/passwallpro-api /usr/bin/wp-collect /usr/bin/wp-speed /usr/bin/wp-pw /usr/bin/wp-mem /usr/bin/wp-qos /etc/passwallpro-limits /etc/sysctl.d/99-passwallpro.conf /etc/passwallpro-version /tmp/wp /etc/config/passwallpro /usr/share/passwallpro /etc/passwallpro-custom.ip /etc/passwallpro-custom.host /etc/passwallpro-blocked /etc/passwallpro-jcfg /etc/passwallpro-links /etc/passwallpro-wpend
sed -i '/nf_conntrack_acct/d;/nf_conntrack_max/d' /etc/sysctl.conf 2>/dev/null
echo "[4/4] Reloading services"
/etc/init.d/firewall reload >/dev/null 2>&1; /etc/init.d/dnsmasq reload >/dev/null 2>&1
[ -n "$HAD_GUEST" ] && { ubus call network reload; wifi reload; } >/dev/null 2>&1
[ -f /etc/init.d/passwall ] && /etc/init.d/passwall restart >/dev/null 2>&1
echo "Passwall Pro removed completely."
echo "Note: Passwall and Xray packages were kept (remove with: $([ "$PM" = apk ] && echo "apk del" || echo "opkg remove") luci-app-passwall xray-core)."
echo "Note: if you turned IPv6 off from the panel, re-enable it in /etc/config/dhcp and network if needed."
}

# run from the unpacked project folder: use these files, not the copies on GitHub
SRC=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -f "$SRC/www/cgi-bin/api" ] && [ -f "$SRC/luci/main.js" ]; then
  echo "Using the local files in $SRC"
  gh_repo(){ :; }
  wpget(){ return 0; }
  wpdl(){ _p=${2%%\?*}; cp "$SRC/${_p#$REPO/}" "$1"; }
fi

CH="$1"
while :; do
  if [ -z "$CH" ]; then
    clr
    echo "=============================="
    echo "  Passwall Pro v$VER"
    echo "=============================="
    if is_inst; then echo "  Installed: v$(cat $VF 2>/dev/null || echo '?')"; echo; fi
    echo "1) Install Passwall Pro"
    is_inst && echo "2) Update (quick, keeps your settings)"
    echo "3) Use a USB drive as extra memory (extroot)"
    echo "4) Remove it completely"
    if is_inst; then printf "Choose 1, 2, 3 or 4: "; else printf "Choose 1, 3 or 4: "; fi
    { read CH </dev/tty; } 2>/dev/null || read CH || exit 1
    ASKED=1
  fi
  case "$CH" in
    1) clr; do_install; break;;
    2) is_inst || { echo "Passwall Pro is not installed yet. Choose 1."; CH=; sleep 2; continue; }
       clr; do_update; break;;
    4)
      if [ -n "$ASKED" ]; then
        printf "Everything will be removed. Type y to confirm: "
        { read A </dev/tty; } 2>/dev/null || read A
        case "$A" in y|Y) ;; *) echo "Cancelled."; exit 0;; esac
      fi
      clr; do_uninstall; break;;
    3) clr; do_extroot; break;;
    *) echo "Invalid choice."; CH=; sleep 1;;
  esac
done
