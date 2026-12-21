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

# ---- A Samba share on this Mac (127.0.0.1 only), without Apple's extensions, as many NAS are.
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install samba >"$OUT/brew.txt" 2>&1
SMBD=$(ls "$(brew --prefix samba)"/sbin/{samba-dot-org-smbd,smbd} 2>/dev/null | head -1)
SHARE="$WORK/share"; MNT="$WORK/mnt"; mkdir -p "$SHARE" "$MNT" "$WORK/smb"; chmod 777 "$SHARE"
cat >"$WORK/smb/smb.conf" <<C
[global]
  server role = standalone server
  interfaces = 127.0.0.1
  bind interfaces only = yes
  smb ports = 1445
  map to guest = Bad User
  guest account = $(id -un)
  private dir = $WORK/smb
  lock directory = $WORK/smb
  state directory = $WORK/smb
  cache directory = $WORK/smb
  pid directory = $WORK/smb
  ncalrpc dir = $WORK/smb/rpc
  log file = $WORK/smb/log
  disable spoolss = yes
[lab]
  path = $SHARE
  guest ok = yes
  read only = no
  force user = $(id -un)
C
echo "smbd: $SMBD" >"$OUT/smb.txt"
sudo -n "$SMBD" -D -s "$WORK/smb/smb.conf" >>"$OUT/smb.txt" 2>&1; sleep 4
to 30 mount_smbfs -N "//guest:@127.0.0.1:1445/lab" "$MNT" >>"$OUT/smb.txt" 2>&1
mount | grep "$MNT" >>"$OUT/smb.txt"
if mount | grep -q "$MNT"; then check PASS "the SMB share is mounted"; else check FAIL "the SMB share is mounted"; sudo cat "$WORK/smb/log" >>"$OUT/smb.txt" 2>&1; fi
python3 - "$MNT" "$WORK" <<'P' | tee -a "$sum"
import fcntl, os, sys
for name, d in (("share", sys.argv[1]), ("local disk", sys.argv[2])):
    f = open(os.path.join(d, "probe.bin"), "wb"); f.write(b"x" * 100000); f.flush()
    for what, run in (("F_FULLFSYNC", lambda: fcntl.fcntl(f, 51)), ("fsync", lambda: os.fsync(f.fileno()))):
        try: run(); r = "ok"
        except OSError as e: r = f"error {e.errno} ({e.strerror})"
        print(f"INFO {name}: {what} {r}")
P

DATA="$WORK/data"; DL="$MNT"
mdm_settings "$DATA" "$DL" light '"show_complete":false'
python3 - "$DATA/downloads.json" "$MNT" <<'P'
import json, sys
p, m = sys.argv[1:]; d = json.load(open(p)); d["settings"]["category_dirs"] = [[c, m] for c, _ in d["settings"]["category_dirs"]]; json.dump(d, open(p, "w"))
P
mdm_start "$OUT/mdm-stdout.log" || { check FAIL "MDM started"; cp -R "$DATA/logs" "$OUT/logs"; exit 1; }

# ---- #3252: 200 MB at 1 MB/s a connection: about 25 s, so progress is saved several times.
name=share-200M.bin
if prog=$(opened mdm /d "$BASE/gen/200M/$name?rate=1M" /p "$DL" /n); then
  sleep 12; park; shoot "$prog" "$OUT/smb-progress.png"
  grep -o '"cursor": *[0-9]*' "$DL/$name.mdm.json" 2>/dev/null | tr '\n' ' ' >"$OUT/resume-at-12s.txt"
fi
for _ in $(seq 150); do [ -f "$DL/$name" ] && [ ! -e "$DL/$name.mdm.part" ] && break; sleep 1; done
curl -s "$BASE/gen/200M/$name" -o "$WORK/expected.bin"
if [ -f "$DL/$name" ] && [ "$(sha "$DL/$name")" = "$(sha "$WORK/expected.bin")" ]; then
  check PASS "#3252: 200 MB finished on the SMB share, SHA-256 as the server's"
else
  check FAIL "#3252: the download to the SMB share ($(ls -l "$DL" | tail -n +2 | tr '\n' ';'))"
fi
ls -l "$DL" >"$OUT/share-files.txt"
park; shoot "$MAIN" "$OUT/smb-main.png"
grep -rhi 'not supported\|os error' "$DATA/logs" | head -5 | tee "$OUT/smb-errors.txt"

# ---- #3562: one finished download on this disk, selected; the real keys (51 is ⌫, 117 ⌦).
mdm_exit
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
cp -R "$DATA/logs" "$OUT/logs2"; cp -R "$WORK/data/logs" "$OUT/logs"
umount "$MNT"; sudo -n pkill -f "$SMBD"; lab_stop
echo; cat "$sum"; exit $failed
