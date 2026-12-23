#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/dist}"
USER_SCRIPT="$ROOT_DIR/chaoxing-reminders.user.js"
VERSION="$(sed -n 's|^// @version[[:space:]]*||p' "$USER_SCRIPT" | head -n 1 | tr -d '[:space:]')"

if [[ -z "$VERSION" ]]; then
  echo "无法从用户脚本读取版本号。" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/chaoxing-release.XXXXXX")"
cleanup() {
  if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]]; then
    rm -rf -- "$WORK_DIR"
  fi
}
trap cleanup EXIT HUP INT TERM

COMMAND_PATH="$OUT_DIR/chaoxing-reminders-sync.command"
ZIP_PATH="$OUT_DIR/chaoxing-reminders-sync-release.zip"
CHECKSUM_PATH="$OUT_DIR/SHA256SUMS.txt"

emit_payload() {
  local name="$1"
  local path="$2"
  local delimiter
  delimiter="$(printf '%s' "$name" | tr '[:lower:].-' '[:upper:]__' | tr -cd 'A-Z0-9_')_B64"
  printf "\ndecode_payload \"\$PAYLOAD_DIR/%s\" <<'%s'\n" "$name" "$delimiter"
  base64 < "$path" | tr -d '\r\n'
  printf "\n%s\n" "$delimiter"
}

cat > "$COMMAND_PATH" <<'EOF'
#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "此安装脚本仅支持 macOS。" >&2
  exit 1
fi

umask 077
PAYLOAD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/chaoxing-reminders-sync.XXXXXX")"
cleanup() {
  if [[ -n "${PAYLOAD_DIR:-}" && -d "$PAYLOAD_DIR" ]]; then
    rm -rf -- "$PAYLOAD_DIR"
  fi
}
trap cleanup EXIT HUP INT TERM

decode_payload() {
  local target="$1"
  if base64 -D </dev/null >/dev/null 2>&1; then
    base64 -D > "$target"
  else
    base64 --decode > "$target"
  fi
}
EOF

emit_payload install.sh "$ROOT_DIR/install.sh" >> "$COMMAND_PATH"
emit_payload sync_service.py "$ROOT_DIR/sync_service.py" >> "$COMMAND_PATH"
emit_payload reminders_sync.js "$ROOT_DIR/reminders_sync.js" >> "$COMMAND_PATH"
emit_payload chaoxing-reminders.user.js "$USER_SCRIPT" >> "$COMMAND_PATH"

cat >> "$COMMAND_PATH" <<'EOF'

echo "开始安装学习通作业提醒同步（版本 __RELEASE_VERSION__）..."
status=0
bash "$PAYLOAD_DIR/install.sh" || status=$?

if [[ "$status" -eq 0 ]]; then
  echo
  echo "一键配置完成。请按上面的提示在 Tampermonkey 中导入本地用户脚本。"
else
  echo "安装未完成，请查看上面的错误信息。" >&2
fi

if [[ -t 0 ]]; then
  echo
  read -r -p "按回车键关闭窗口..." _ || true
fi
exit "$status"
EOF

python3 - "$COMMAND_PATH" "$VERSION" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
content = path.read_text(encoding='utf-8')
version = sys.argv[2]
if content.count('__RELEASE_VERSION__') != 1:
    raise SystemExit('版本占位符不完整')
path.write_text(content.replace('__RELEASE_VERSION__', version), encoding='utf-8')
PY

chmod 755 "$COMMAND_PATH"
cp "$COMMAND_PATH" "$WORK_DIR/chaoxing-reminders-sync.command"
TZ=UTC touch -t 202601010000 "$WORK_DIR/chaoxing-reminders-sync.command"
(cd "$WORK_DIR" && TZ=UTC zip -q -X "$ZIP_PATH" chaoxing-reminders-sync.command)
python3 - "$OUT_DIR" "$(basename "$COMMAND_PATH")" "$(basename "$ZIP_PATH")" "$(basename "$CHECKSUM_PATH")" <<'PY'
import hashlib
import pathlib
import sys

out_dir = pathlib.Path(sys.argv[1])
targets = sys.argv[2:-1]
checksum_path = out_dir / sys.argv[-1]
lines = []
for name in targets:
    digest = hashlib.sha256((out_dir / name).read_bytes()).hexdigest()
    lines.append(f"{digest}  {name}")
checksum_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

printf '已生成 Release 资产（版本 %s）：\n' "$VERSION"
printf '  %s\n  %s\n  %s\n' "$COMMAND_PATH" "$ZIP_PATH" "$CHECKSUM_PATH"
