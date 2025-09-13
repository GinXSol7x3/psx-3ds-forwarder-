#!/usr/bin/env bash
set -euo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR

ELF_BIN="resources/retroarch_3ds.elf"
BANNERTOOL="resources/bannertool-linux"
THREEDS_TOOL="resources/3dstool"
MAKEROM="resources/makerom-linux"
TEMPLATE_RSF="resources/template.rsf"
BASE_CFG="resources/retroarch.cfg"

if [[ $# -lt 3 ]]; then
  echo "Usage: $0 <ROM.pbp> <ICON.png> <BANNER.png> [SOUND.wav]" >&2
  exit 1
fi
ROM_IN="$1"; ICON_IN="$2"; BANNER_IN="$3"; SOUND_IN="${4:-resources/jingle.wav}"

[[ -f "$ICON_IN" ]]   || { echo "[!] Missing input: $ICON_IN" >&2; exit 1; }
[[ -f "$BANNER_IN" ]] || { echo "[!] Missing input: $BANNER_IN" >&2; exit 1; }
[[ -f "$SOUND_IN"  ]] || { echo "[!] Missing sound: $SOUND_IN" >&2; exit 1; }

for f in "$ELF_BIN" "$TEMPLATE_RSF" "$BASE_CFG" "$BANNERTOOL" "$THREEDS_TOOL" "$MAKEROM"; do
  [[ -f "$f" ]] || { echo "[!] Missing required: $f" >&2; exit 1; }
done
chmod +x "$BANNERTOOL" "$THREEDS_TOOL" "$MAKEROM" || true

# Auto-patch ELF if needed
if ! strings -a "$ELF_BIN" | grep -q "game.pbp"; then
  if strings -a "$ELF_BIN" | grep -q "game.chd"; then
    echo "[i] Patching ELF: game.chd -> game.pbp"
    python3 - <<'PY'
p="resources/retroarch_3ds.elf"
d=open(p,'rb').read()
d=d.replace(b'game.chd', b'game.pbp', 1)
open(p,'wb').write(d)
PY
  fi
fi
if ! strings -a "$ELF_BIN" | grep -q '\|pbp\|'; then
  echo "[i] Adding |pbp| to whitelist"
  python3 - <<'PY'
p="resources/retroarch_3ds.elf"
d=open(p,'rb').read()
if b'|pbp|' not in d:
    if b'|iso|' in d:
        d=d.replace(b'|iso|', b'|pbp|', 1)
    elif b'|img|' in d:
        d=d.replace(b'|img|', b'|pbp|', 1)
open(p,'wb').write(d)
PY
fi

abs() { command -v realpath >/dev/null 2>&1 && realpath "$1" || readlink -f -- "$1"; }
ROM_IN_ABS="$(abs "$ROM_IN")"
ROMFS_ABS="$(abs "romfs")" || true

STASH_ROM=""
if [[ -n "${ROMFS_ABS:-}" && -f "$ROM_IN" ]]; then
  case "$ROM_IN_ABS" in
    "$ROMFS_ABS"/*)
      echo "[i] Source ROM is inside romfs/ — stashing before clean."
      STASH_ROM="$(mktemp -p . game_XXXXXX.pbp)"
      cp -f -- "$ROM_IN" "$STASH_ROM"
      ROM_IN="$STASH_ROM"
      ;;
  esac
fi

rm -rf romfs
mkdir -p romfs

if [[ -d "resources/romfs" ]]; then
  echo "[*] Overlaying resources/romfs/ → romfs/"
  cp -a resources/romfs/. romfs/
fi

echo "[*] Copying ROM → romfs/game.pbp"
cp -f -- "$ROM_IN" "romfs/game.pbp"

echo
echo "ROM    - $ROM_IN"
echo "ICON   - $ICON_IN"
echo "BANNER - $BANNER_IN"
echo "SOUND  - $SOUND_IN"
echo

read -rp "Long name: " LONG_NAME
read -rp "Short name (optional): " SHORT_NAME
SHORT_NAME=${SHORT_NAME:-$LONG_NAME}
read -rp "Publisher: " PUBLISHER

read -rp "Title ID (optional): " TITLE_ID
if [[ -z "${TITLE_ID:-}" ]]; then
  if command -v openssl >/dev/null 2>&1; then
    TITLE_ID="0xb$(openssl rand -hex 2)"
  else
    TITLE_ID="0xb$((RANDOM % 256))"
  fi
fi

echo
echo "$LONG_NAME / $SHORT_NAME / $PUBLISHER / $TITLE_ID"
echo

echo "[*] Creating icon/banner"
"$BANNERTOOL" makesmdh -s "${SHORT_NAME:-Game}" -l "${LONG_NAME:-Game}" -p "${PUBLISHER:-Unknown}" -i "$ICON_IN" -o icon.icn
"$BANNERTOOL" makebanner -i "$BANNER_IN" -a "$SOUND_IN" -o banner.bnr

echo "[*] Writing retroarch.cfg"
cp -f "$BASE_CFG" "romfs/retroarch.cfg"
sed -i "s/ROMNAME/${SHORT_NAME:-Game}/g" "romfs/retroarch.cfg" || true
sed -i 's/game\.chd/game.pbp/g' "romfs/retroarch.cfg"
sed -i '/^system_directory\s*=.*/d' "romfs/retroarch.cfg"; echo 'system_directory = "romfs:/system"' >> "romfs/retroarch.cfg"
sed -i '/^core_options_path\s*=.*/d' "romfs/retroarch.cfg"; echo 'core_options_path = "romfs:/retroarch-core-options.cfg"' >> "romfs/retroarch.cfg"

echo "[*] Contents to be packed:"
find romfs -maxdepth 2 -type f -print | sort

"$THREEDS_TOOL" -cvtf romfs romfs.bin --romfs-dir ./romfs

"$MAKEROM" -f cia -o "${LONG_NAME:-Game}.cia" -rsf "$TEMPLATE_RSF" -exefslogo -elf "$ELF_BIN" -romfs romfs.bin -icon icon.icn -banner banner.bnr -DAPP_UNIQUE_ID="${TITLE_ID:-0xb1234}" -DAPP_SYSTEM_MODE=64MB -DAPP_SYSTEM_MODE_EXT=124MB -DAPP_ENCRYPTED=false

echo "[*] Cleaning"
rm -f icon.icn banner.bnr romfs.bin romfs/retroarch.cfg
[[ -n "$STASH_ROM" ]] && rm -f -- "$STASH_ROM" || true


echo "[OK] Finished → ${LONG_NAME:-Game}.cia"
