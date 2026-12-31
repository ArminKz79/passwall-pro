#!/usr/bin/env python3
"""Run ONCE on a computer with internet: python3 prepare.py Passwall_Pro_v1.0.zip"""
import sys, re, io, gzip, json, hashlib, tarfile, zipfile, urllib.request, pathlib

TARGET, ARCH = "ath79/generic", "mips_24kc"
RELEASES = ("22.03.4", "24.10.8")
WANT = "dnsmasq-full dnsmasq luci-app-passwall xray-core sing-box kmod-nft-socket kmod-nft-tproxy iw relayd luci-proto-relay miniupnpd-nftables tcpdump block-mount kmod-fs-ext4 e2fsprogs parted kmod-usb-storage kmod-usb-storage-uas usbutils geoview v2ray-geoip v2ray-geosite".split()

def get(url):
    for i in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Wget/1.21"})
            return urllib.request.urlopen(req, timeout=90).read()
        except Exception as e:
            err = e
    sys.exit(f"download failed: {url}\n{err}")

def index(rel):
    OW = f"https://downloads.openwrt.org/releases/{rel}"
    PW = f"https://master.dl.sourceforge.net/project/openwrt-passwall-build/releases/packages-{rel[:5]}/{ARCH}"
    m = re.search(r'href="([0-9.]+-[0-9]+-[0-9a-f]{32})/?"', get(f"{OW}/targets/{TARGET}/kmods/").decode())
    if not m: sys.exit("kernel modules folder not found for " + rel)
    feeds = [f"{PW}/passwall_packages", f"{PW}/passwall_luci",
             f"{OW}/targets/{TARGET}/packages",
             f"{OW}/targets/{TARGET}/kmods/{m.group(1)}"]
    feeds += [f"{OW}/packages/{ARCH}/{f}" for f in ("base", "packages", "luci", "routing")]
    pkgs, provides = {}, {}
    for url in feeds:
        print("index:", url)
        for block in gzip.decompress(get(url + "/Packages.gz")).decode().split("\n\n"):
            f = dict(re.findall(r"^([\w-]+): (.*)$", block, re.M))
            n = f.get("Package")
            if not n or n in pkgs: continue
            pkgs[n] = (f, url, block.strip())
            for v in f.get("Provides", "").split(","):
                if v.strip(): provides.setdefault(v.strip(), []).append(n)
    return pkgs, provides

# missing on a release = skipped with a message (the installer treats them as optional)
OPTIONAL = "sing-box miniupnpd-nftables tcpdump geoview v2ray-geoip v2ray-geosite".split()

# 22.03 only (its dnsmasq has no nftset): Passwall runs on iptables there; same list as install.sh
IPT = "iptables-nft ip6tables-nft iptables-mod-tproxy iptables-mod-socket iptables-mod-iprange iptables-mod-conntrack-extra iptables-mod-extra kmod-ipt-nat kmod-ipt-nat6 ipset".split()

def resolve(pkgs, provides, ver):
    done = set()
    for want in WANT + (IPT if ver.startswith("22.03") else []):
        todo, new, missing = [want], set(), None
        while todo:
            n = todo.pop().split("(")[0].split("|")[0].strip()
            if n in ("", "libc", "kernel"): continue
            if n not in pkgs:
                if n not in provides: missing = n; break
                n = sorted(provides[n], key=lambda x: "nft" not in x)[0]
            if n in done or n in new: continue
            new.add(n)
            todo += pkgs[n][0].get("Depends", "").split(",")
        if missing:
            if want not in OPTIONAL: sys.exit(f"missing dependency: {missing} (needed by {want})")
            print("skipped (not available):", want)
        else: done |= new
    return sorted(done)

def patch(sh):
    a = sh.index('prog 8 "[1/6] Passwall feeds"')
    b = sh.index("# check space NOW")
    local = '''prog 8 "[1/6] Local packages (offline)"
grep -Ev '^(src|option check_signature)' /etc/opkg.conf > $OFF/opkg.conf
echo "src/gz local file://$OFF/pkgs" >> $OFF/opkg.conf
for f in /etc/opkg/*feeds.conf; do [ -f "$f" ] && mv "$f" "$f.wpoff"; done; rm -rf /var/opkg-lists/*
quiet opkg -f $OFF/opkg.conf update || die "local package list could not be read"
'''
    sh = sh[:a] + local + sh[b:]
    over = '''# ---- offline overrides ----
OFF=${WPOFF:-/root/wpoff}
wpget(){ return 0; }
gh_repo(){ :; }
wpdl(){ _p=${2%%\\?*}; cp "$OFF/repo/${_p#$REPO/}" "$1"; }
quiet(){ { "$@"; echo $? >$OFF/rc; } 2>&1 | sed "/^Downloading /d"; return $(cat $OFF/rc); }
pm_add(){ quiet opkg -f $OFF/opkg.conf install "$@"; }

'''
    c = sh.index('CH="$1"')
    return sh[:c] + over + sh[c:]

def add(tar, name, data):
    t = tarfile.TarInfo(name); t.size = len(data); t.mode = 0o755
    tar.addfile(t, io.BytesIO(data))

def patch_extroot(sh):
    a = sh.index("    opkg update ||"); b = sh.index("release_disk() {")
    body = """    OFF=$(dirname "$0")
    grep -Ev '^(src|option check_signature)' /etc/opkg.conf > $OFF/opkg.conf
    echo "src/gz local file://$OFF/pkgs" >> $OFF/opkg.conf
    for f in /etc/opkg/*feeds.conf; do [ -f "$f" ] && mv "$f" "$f.wpoff"; done; rm -rf /var/opkg-lists/*
    { opkg -f $OFF/opkg.conf update && opkg -f $OFF/opkg.conf install $PACKAGES; echo $? >$OFF/rc; } 2>&1 | sed "/^Downloading /d"; rc=$(cat $OFF/rc)
    for f in /etc/opkg/*.wpoff; do [ -f "$f" ] && mv "$f" "${f%.wpoff}"; done
    [ $rc = 0 ] || die "Package installation failed."
}

"""
    sh = sh[:a] + body + sh[b:]
    return sh.replace('    info "Done. Rebooting in 5 seconds..."\n    sleep 5\n    reboot\n', '    info "Done."\n')

SPACE = "$(df -k /overlay | awk 'END{print $4}')"
MODEL = "case $(. /etc/openwrt_release; echo $DISTRIB_RELEASE) in 22.03.4) b=20;; 24.10.8) b=0;; *) b=;; esac; [ x$b != x ] && grep -qi ar300m /tmp/sysinfo/model || { echo WRONG ROUTER OR VERSION; exit 1; }; "
CHECK = MODEL + "[ -x /usr/bin/xray ] && exit $b; [ " + SPACE + " -ge 60000 ] && exit $b; exit $((b+10))"
UP = "rm -rf $D; mkdir $D && tar xzf - -C $D || exit 1; "
INSTALL = MODEL + "D=/tmp/wpoff; [ " + SPACE + " -ge 90000 ] && D=/root/wpoff; " + UP + "WPOFF=$D sh $D/install.sh 1; r=$?; for f in /etc/opkg/*.wpoff; do [ -f $f ] && mv $f /etc/opkg/$(basename $f .wpoff); done; rm -rf $D /var/opkg-lists/local; exit $r"
EXTROOT = MODEL + "D=/tmp/wpoff; " + UP + "sh $D/preip.sh; sh $D/extroot.sh || { sh $D/preip.sh undo; exit 1; }; (sleep 3; reboot) >/dev/null 2>&1 &"

# run before the overlay is copied to USB: the new address is active after that single reboot
PREIP = r"""#!/bin/sh
if [ "$1" = undo ]; then
  [ -f /etc/wp-onereboot ] || exit 0
  old=$(cat /etc/wp-onereboot); [ -n "$old" ] && uci set network.lan.ipaddr="$old" && uci commit network
  rm -f /etc/wp-onereboot; exit 0
fi
old=$(uci -q get network.lan.ipaddr); old=${old%% *}; new=192.168.2.1
case "$old" in */*) new=$new/${old#*/};; esac
if ip -4 -o addr | grep -v ' br-lan ' | grep -q ' 192\.168\.2\.'; then echo "" >/etc/wp-onereboot; exit 0; fi
if [ "${old%%/*}" = 192.168.2.1 ]; then echo "" >/etc/wp-onereboot; exit 0; fi
echo "$old" >/etc/wp-onereboot
uci set network.lan.ipaddr="$new"; uci commit network
"""

# last step, on a terminal: new password (router + panel), then apply / restart
FINISH = "echo Set a password for the Router and Passwall Pro, type it twice; for i in 1 2 3; do passwd root && break; done; sh /tmp/wp-apply.sh"

def unix():
    q = lambda c: '"' + c.replace("$", "\\$") + '"'
    ssh = "ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=8 root@$IP"
    return f"""#!/bin/sh
cd "$(dirname "$0")" || exit 1
end(){{ echo "$1"; printf "Press Enter to close"; read x; exit; }}
IP=$(ip route 2>/dev/null | awk '/^default/{{print $3; exit}}')
[ -n "$IP" ] || IP=$(route -n get default 2>/dev/null | awk '/gateway:/{{print $2}}')
[ -n "$IP" ] || IP=192.168.1.1
while :; do
  echo "Router: $IP  (enter the router password if asked)"
  echo
  {ssh} {q(CHECK)}; R=$?
  [ $R = 255 ] || break
  printf "Could not connect. Type router IP (empty = quit): "; read IP; [ -n "$IP" ] || exit 1
done
B=bundle-24.10.tar.gz
case $R in 20) B=bundle-22.03.tar.gz; R=0;; 30) B=bundle-22.03.tar.gz; R=10;; esac
if [ $R = 10 ]; then
  echo
  echo "Router memory is too small. A USB flash drive can be used as extra memory."
  echo "Y = use a USB drive (EVERYTHING on it will be ERASED, keep only one plugged in)"
  echo "N = do not use USB. Nothing will be installed, because router memory is not enough."
  while :; do printf "Use USB? [Y/N]: "; read A || A=n
    case "$A" in y|Y) break;; n|N) R=0; break;; esac
  done
fi
if [ $R = 10 ]; then
  {ssh} {q(EXTROOT)} < $B || end "USB setup FAILED (see messages above)"
  echo; echo "Router is restarting, please wait..."; echo; sleep 60
  OLD=$IP; n=0
  while :; do
    IP=192.168.2.1; {ssh} true 2>/dev/null && break
    IP=$OLD; {ssh} true 2>/dev/null && break
    n=$((n+1)); echo "  Still starting, please wait..."; [ $n -lt 20 ] || end "Router did not come back. Run this again."; sleep 10
  done
  {ssh} {q(CHECK)}; R=$?
  [ $R = 0 ] || [ $R = 20 ] || end "USB memory is not active. Run this again or ask for help."
elif [ $R != 0 ]; then end "FAILED"; fi
{ssh} {q(INSTALL)} < $B || end "FAILED (see messages above)"
{ssh.replace("ssh ", "ssh -t ", 1)} {q(FINISH)} || end "Installed, but the last step failed. Restart the router."
echo
echo "=============================================="
echo " Router address is now: 192.168.2.1"
echo " Wait 2 minutes, then open: http://192.168.2.1/passwallpro/"
echo "=============================================="
echo
end SUCCESS
"""

def win():
    ssh = "ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL -o LogLevel=ERROR -o ConnectTimeout=8 root@%IP%"
    return f"""@echo off
cd /d "%~dp0"
set IP=
for /f "tokens=3" %%a in ('route print -4 0.0.0.0 ^| findstr /r /c:"^ *0\\.0\\.0\\.0"') do if not defined IP set IP=%%a
if not defined IP set IP=192.168.1.1
:check
echo Router: %IP%  (enter the router password if asked)
echo.
{ssh} "{CHECK}"
if %errorlevel%==255 goto ask
set R=%errorlevel%
set B=bundle-24.10.tar.gz
if %R%==20 set B=bundle-22.03.tar.gz
if %R%==30 set B=bundle-22.03.tar.gz
if %R%==10 goto usb
if %R%==30 goto usb
if %R%==0 goto install
if %R%==20 goto install
goto fail
:ask
set IP=
set /p IP=Could not connect. Type router IP (empty = quit): 
if defined IP goto check
exit /b
:usb
echo.
echo Router memory is too small. A USB flash drive can be used as extra memory.
echo Y = use a USB drive (EVERYTHING on it will be ERASED, keep only one plugged in)
echo N = do not use USB. Nothing will be installed, because router memory is not enough.
:askusb
set A=
set /p A=Use USB? [Y/N]: 
if /i "%A%"=="N" goto install
if /i not "%A%"=="Y" goto askusb
{ssh} "{EXTROOT}" < %B%
if errorlevel 1 goto fail
echo.
echo Router is restarting, please wait...
echo.
timeout /t 60 /nobreak >nul
set N=0
set OLD=%IP%
:wait
set IP=192.168.2.1
{ssh} true 2>nul
if not errorlevel 1 goto back
set IP=%OLD%
{ssh} true 2>nul
if not errorlevel 1 goto back
echo   Still starting, please wait...
set /a N+=1
if %N% geq 20 goto fail
timeout /t 10 /nobreak >nul
goto wait
:back
{ssh} "{CHECK}"
if %errorlevel%==0 goto install
if %errorlevel%==20 goto install
goto fail
:install
{ssh} "{INSTALL}" < %B%
if errorlevel 1 goto fail
{ssh.replace("ssh ", "ssh -t ", 1)} "{FINISH}"
if errorlevel 1 goto fail
echo.
echo ==============================================
echo  Router address is now: 192.168.2.1
echo  Wait 2 minutes, then open: http://192.168.2.1/passwallpro/
echo ==============================================
echo.
echo SUCCESS
pause
exit /b
:fail
echo.
echo FAILED or cancelled - see messages above
pause
"""

def main():
    p = pathlib.Path(sys.argv[1])
    if p.is_dir():
        files = {f: (p / f).read_bytes() for f in ["install.sh", "usb-extroot.sh"] + [x.relative_to(p).as_posix() for d in ("www", "luci", "iran") for x in (p / d).rglob("*") if x.is_file()]}
    else:
        z0 = zipfile.ZipFile(p)
        files = {m.split("/", 1)[-1]: z0.read(m) for m in z0.namelist() if not m.endswith("/")}
    bundles = {}
    for ver in RELEASES:
        print("=== OpenWrt", ver)
        pkgs, provides = index(ver)
        names = resolve(pkgs, provides, ver)
        buf = io.BytesIO(); idx = []
        with tarfile.open(fileobj=buf, mode="w:gz") as tar:
            for i, n in enumerate(names, 1):
                f, url, block = pkgs[n]
                print(f"[{i}/{len(names)}] {n}")
                data = get(f"{url}/{f['Filename']}")
                if hashlib.sha256(data).hexdigest() != f["SHA256sum"]: sys.exit("bad checksum: " + n)
                file = f["Filename"].split("/")[-1]
                add(tar, "pkgs/" + file, data)
                idx.append(re.sub(r"^Filename: .*$", "Filename: " + file, block, flags=re.M))
            add(tar, "pkgs/Packages.gz", gzip.compress(("\n\n".join(idx) + "\n").encode()))
            for rel, data in files.items():
                if rel == "install.sh": add(tar, rel, patch(data.decode()).encode())
                elif rel == "usb-extroot.sh": add(tar, "extroot.sh", patch_extroot(data.decode()).encode())
                else: add(tar, "repo/" + rel, data)
            add(tar, "preip.sh", PREIP.encode())
        bundles[f"bundle-{ver[:5]}.tar.gz"] = buf.getvalue()
    out = "PasswallPro-Offline-AR300M16.zip"
    with zipfile.ZipFile(out, "w") as z:
        for name, data in bundles.items(): z.writestr(name, data)
        z.writestr("Install-Windows.bat", win().replace("\n", "\r\n"))
        for name in ("Install-Mac.command", "Install-Linux.sh"):
            info = zipfile.ZipInfo(name); info.create_system = 3; info.external_attr = 0o100755 << 16
            z.writestr(info, unix())
    print(f"DONE: {out} ({sum(map(len, bundles.values()))/1e6:.1f} MB)")

if __name__ == "__main__":
    main()
