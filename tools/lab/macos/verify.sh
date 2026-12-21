#!/bin/bash
# Throwaway check of two reports on a real Mac (macos-showcase/bugs4-*, never merged):
# #3252 a download to an SMB share without the full flush; #3562 the Delete key in the list.
set -u
APP=$1; LABSRV=$2; OUT=$3
WORK="$HOME/Verify"
rm -rf "$WORK"; mkdir -p "$WORK" "$OUT"
MDM_EXE="$APP/Contents/MacOS/misterdownloadmanager"
. "$(dirname "$0")/lib.sh"
sum="$OUT/verify.txt"; : >"$sum"
failed=0
check() { echo "$1 $2" | tee -a "$sum"; [ "$1" = PASS ] || failed=1; }
sha() { shasum -a 256 "$1" | awk '{print $1}'; }
mactool_build || { check FAIL "mactool"; exit 1; }
{ sw_vers; uname -m; mt access; } >"$OUT/runner.txt" 2>&1
park
lab_start "$LABSRV" || { check FAIL "lab server"; exit 1; }

[ "$(uname -m)" = arm64 ] || { check PASS "Intel: left out (Samba has no ready build there)"; exit 0; }

# ---- Samba shares on this Mac (127.0.0.1 only): guest, signed in, signed in with Apple's extensions.
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install samba >"$OUT/brew.txt" 2>&1
PRE=$(brew --prefix samba); SMBD=$(ls "$PRE"/sbin/{samba-dot-org-smbd,smbd} 2>/dev/null | head -1)
me=$(id -un); pw=$(openssl rand -hex 12)
share() { # <name> <port> <global lines> <share lines>: serves $WORK/<name>, mounted at $WORK/mnt-<name>
  local d="$WORK/smb-$1"; mkdir -p "$d" "$WORK/$1" "$WORK/mnt-$1"; chmod 755 "$WORK/$1"
  { printf '[global]\nserver role = standalone server\ninterfaces = 127.0.0.1\nbind interfaces only = yes\nsmb ports = %s\nlog level = 3\nlog file = %s/log\ndisable spoolss = yes\n' "$2" "$d"
    for k in "private dir" "lock directory" "state directory" "cache directory" "pid directory"; do echo "$k = $d"; done
    echo "ncalrpc dir = $d/rpc"; printf '%b\n' "$3"; printf '[lab]\npath = %s\nread only = no\n%b\n' "$WORK/$1" "$4"; } >"$d/smb.conf"
  if [ "$1" != guest ]; then
    printf '%s\n%s\n' "$pw" "$pw" | sudo -n "$(ls "$PRE"/bin/smbpasswd "$PRE"/bin/samba-dot-org-smbpasswd 2>/dev/null | head -1)" -c "$d/smb.conf" -s -a "$me" >>"$OUT/smb.txt" 2>&1
  fi
  sudo -n "$SMBD" -D -s "$d/smb.conf" >>"$OUT/smb.txt" 2>&1; sleep 3
  if [ "$1" = guest ]; then to 30 mount_smbfs -N "//guest:@127.0.0.1:$2/lab" "$WORK/mnt-$1"; else to 30 mount_smbfs -N "//$me:$pw@127.0.0.1:$2/lab" "$WORK/mnt-$1"; fi >>"$OUT/smb.txt" 2>&1
  if mount | grep -q "mnt-$1 "; then check PASS "$1: mounted"; else check FAIL "$1: mounted"; return 1; fi
}
probe() { python3 - "$1" "$WORK/mnt-$1" <<'P' | tee -a "$sum"
import fcntl, os, sys
name, d = sys.argv[1:]; j = os.path.join(d, "state.json"); t = os.path.join(d, ".state.tmp")
def step(what, run):
    try: r = run(); print(f"INFO {name}: {what}: ok {'' if r is None else r}")
    except OSError as e: print(f"INFO {name}: {what}: error {e.errno} ({e.strerror})")
def write(p, mode=0o666):
    fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode); os.write(fd, b"x" * 1000); return fd
def full(p):
    fd = os.open(p, os.O_WRONLY)
    try: fcntl.fcntl(fd, 51)
    finally: os.close(fd)
def plain(p):
    fd = os.open(p, os.O_WRONLY)
    try: os.fsync(fd)
    finally: os.close(fd)
step("create", lambda: os.close(write(j)))
step("mode", lambda: oct(os.stat(j).st_mode))
step("open it again for writing", lambda: os.close(os.open(j, os.O_WRONLY)))
step("open it again for reading and writing", lambda: os.close(os.open(j, os.O_RDWR)))
step("full flush", lambda: full(j)); step("plain flush", lambda: plain(j))
step("create a private one beside it", lambda: os.close(write(t, 0o600)))
step("its mode", lambda: oct(os.stat(t).st_mode))
step("rename over", lambda: os.rename(t, j))
step("open the replaced one for writing", lambda: os.close(os.open(j, os.O_WRONLY)))
P
  ls -leO@ "$WORK/$1" >"$OUT/server-$1.txt" 2>&1; }
download() { # <name>
  local DL="$WORK/mnt-$1" name="share-$1-200M.bin" i
  DATA="$WORK/data-$1"; mdm_settings "$DATA" "$WORK/Downloads" light '"show_complete":false'
  mdm_start "$OUT/mdm-$1.log" || { check FAIL "$1: MDM started"; return; }
  mdm /d "$BASE/gen/200M/$name?rate=1M" /p "$DL" /n; sleep 14
  echo "INFO $1: cursors after 14 s: $(grep -o '"cursor": *[0-9]*' "$DL/$name.mdm.json" 2>/dev/null | grep -o '[0-9]*' | tr '\n' ' ')" | tee -a "$sum"
  for i in $(seq 90); do [ -f "$DL/$name" ] && [ ! -e "$DL/$name.mdm.part" ] && break; grep -rq 'download 1 failed' "$DATA/logs" && break; sleep 1; done
  if [ -f "$DL/$name" ] && [ "$(sha "$DL/$name")" = "$(curl -s "$BASE/gen/200M/$name" | shasum -a 256 | awk '{print $1}')" ]; then
    check PASS "#3252, $1: 200 MB finished on the share, SHA-256 as the server's"
  else
    check FAIL "#3252, $1: $(grep -rh 'download 1 failed' "$DATA/logs" | sed 's/.*downloads.example): //' | head -1)"
  fi
  park; shoot "$MAIN" "$OUT/smb-$1.png"; mdm_exit
  cp -R "$DATA/logs" "$OUT/logs-$1"
  sudo cat "$WORK/smb-$1/log" 2>/dev/null | grep -iE -B3 -A3 'json|denied' | tail -400 >"$OUT/smbd-$1.txt"
}
share guest 1445 "map to guest = Bad User\nguest account = $me" "guest ok = yes\nforce user = $me" && { probe guest; download guest; }
share signed 1446 "" "" && { probe signed; download signed; }
share fruit 1447 "vfs objects = catia fruit streams_xattr\nfruit:metadata = stream" "" && { probe fruit; download fruit; }

# ---- #3562: one finished download on this disk, selected; the real keys (51 is ⌫, 117 ⌦).
DATA="$WORK/data2"; DL="$WORK/Downloads"
mdm_settings "$DATA" "$DL" light '"show_complete":false'
mdm_start "$OUT/mdm-stdout-2.log" || { check FAIL "MDM started again"; exit 1; }
mdm /d "$BASE/gen/1M/notes.bin" /p "$DL" /n; sleep 6; escape
ls "$DL" >"$OUT/local-files.txt"
mdm /show select:1; sleep 1
# The question, by its title: it floats above the main window (layer 3), which mine() leaves out.
question() { mt windows "$PID" | awk -F'\t' '/Confirm deletion/ {print $1; exit}'; }
press() { # <name> <code> [shift]
  local w="" i
  [ -z "$(question)" ] || { check FAIL "#3562: $1: a question was open already"; return; }
  mt activate "$PID" >/dev/null; sleep 1
  mt key "$2" ${3:-}
  for i in $(seq 20); do w=$(question); [ -n "$w" ] && break; sleep 0.5; done
  if [ -n "$w" ]; then
    sleep 1; park; shoot "$w" "$OUT/key-$1.png"
    check PASS "#3562: $1 asks first"
    escape; sleep 1
    [ -z "$(question)" ] || check FAIL "#3562: Escape left the question of $1 open"
  else
    check FAIL "#3562: $1 opened no question in 10 s"; shoot "$MAIN" "$OUT/key-$1.png"
  fi
}
press Delete 51
press Shift-Delete 51 shift
press forward-Delete 117
[ -f "$DL/notes.bin" ] && check PASS "the file is still there after the three questions were cancelled" || check FAIL "the file is gone"
mdm /show find; sleep 2; mt windows "$PID" >"$OUT/windows-find.txt"
mt key 51; sleep 4
[ -z "$(question)" ] && check PASS "Delete in Find's box asks nothing" || check FAIL "Delete in Find's box opened a window"
escape
mdm /show select:1; mdm /show context:all; sleep 2; park
screen "$OUT/menu.png"
mt key 51; sleep 4
[ -z "$(question)" ] && check PASS "Delete while the menu is open asks nothing" || check FAIL "Delete with a menu open opened a window"
escape
if w=$(opened mdm /show shortcuts); then sleep 1; park; shoot "$w" "$OUT/shortcuts.png"; fi
mdm_exit
# ---- The menu and the shortcuts in light and dark, English, German and Arabic.
for lang in en de ar; do for mode in light dark; do
  python3 - "$DATA/downloads.json" $lang $mode <<'P'
import json, sys
p, l, m = sys.argv[1:]; d = json.load(open(p)); d["settings"].update(language=l, dark_mode_support=m == "dark", always_dark=m == "dark"); json.dump(d, open(p, "w"))
P
  mdm_start "$OUT/mdm-look.log" || continue
  mdm /show context:all; sleep 2; park; screen "$OUT/menu-$lang-$mode.png"; escape
  if w=$(opened mdm /show shortcuts); then sleep 1; park; shoot "$w" "$OUT/shortcuts-$lang-$mode.png"; fi
  mdm_exit
done; done
cp -R "$DATA/logs" "$OUT/logs2"; 
for m in guest signed fruit; do umount "$WORK/mnt-$m" 2>/dev/null; done; sudo -n pkill -f "$SMBD"; lab_stop
echo; cat "$sum"; exit $failed
