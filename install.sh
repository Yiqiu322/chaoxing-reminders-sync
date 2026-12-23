#!/bin/bash
set -euo pipefail
umask 077

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "此安装脚本仅支持 macOS。" >&2
  exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="${CHAOXING_SYNC_HOME:-$HOME/Library/Application Support/ChaoxingRemindersSync}"
LABEL="com.codex.chaoxing-reminders"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs"
LOG_PATH="$LOG_DIR/chaoxing-reminders-sync.log"
CONFIG_PATH="$APP_DIR/config.json"
TEMPLATE_PATH="$REPO_DIR/chaoxing-reminders.user.js"
USER_SCRIPT_PATH="$APP_DIR/chaoxing-reminders.user.js"

PYTHON_BIN="${PYTHON_BIN:-}"
if [[ -z "$PYTHON_BIN" ]]; then
  for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3 "$(command -v python3 2>/dev/null || true)"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      PYTHON_BIN="$candidate"
      break
    fi
  done
fi
if [[ -z "$PYTHON_BIN" ]] || ! "$PYTHON_BIN" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)'; then
  echo "需要 Python 3.9 或更高版本。可通过 Homebrew 安装：brew install python" >&2
  exit 1
fi

mkdir -p "$APP_DIR" "$HOME/Library/LaunchAgents" "$LOG_DIR"
chmod 700 "$APP_DIR"

PORT="$("$PYTHON_BIN" - "$CONFIG_PATH" "$TEMPLATE_PATH" "$USER_SCRIPT_PATH" <<'PY'
import json
import os
import pathlib
import re
import secrets
import sys

config_path = pathlib.Path(sys.argv[1])
template_path = pathlib.Path(sys.argv[2])
output_path = pathlib.Path(sys.argv[3])


def atomic_write(path, content, mode):
    temporary = path.with_name(f'.{path.name}.{os.getpid()}.tmp')
    try:
        with temporary.open('w', encoding='utf-8', newline='\n') as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


if config_path.exists():
    try:
        config = json.loads(config_path.read_text(encoding='utf-8'))
    except (OSError, json.JSONDecodeError) as error:
        raise SystemExit(f'无法读取现有配置：{error}')
    port = config.get('port')
    secret = config.get('secret')
    if (
        isinstance(port, bool)
        or not isinstance(port, int)
        or not 1024 <= port <= 65535
        or not isinstance(secret, str)
        or not re.fullmatch(r'[0-9a-f]{64}', secret)
    ):
        raise SystemExit(f'现有配置格式无效：{config_path}')
    os.chmod(config_path, 0o600)
else:
    port = 43127
    secret = secrets.token_hex(32)
    config = {'port': port, 'secret': secret}
    atomic_write(config_path, json.dumps(config, separators=(',', ':')) + '\n', 0o600)

template = template_path.read_text(encoding='utf-8')
if template.count('__CHAOXING_SYNC_KEY__') != 1 or template.count('__SYNC_PORT__') != 1:
    raise SystemExit('用户脚本模板占位符不完整，请检查仓库文件。')
rendered = template.replace('__CHAOXING_SYNC_KEY__', secret).replace('__SYNC_PORT__', str(port))
atomic_write(output_path, rendered, 0o600)
print(port)
PY
)"

install -m 0644 "$REPO_DIR/sync_service.py" "$APP_DIR/sync_service.py.tmp"
mv -f "$APP_DIR/sync_service.py.tmp" "$APP_DIR/sync_service.py"
install -m 0644 "$REPO_DIR/reminders_sync.js" "$APP_DIR/reminders_sync.js.tmp"
mv -f "$APP_DIR/reminders_sync.js.tmp" "$APP_DIR/reminders_sync.js"

"$PYTHON_BIN" - "$PLIST_PATH" "$LABEL" "$PYTHON_BIN" "$APP_DIR/sync_service.py" "$LOG_PATH" <<'PY'
import os
import pathlib
import plistlib
import sys

plist_path = pathlib.Path(sys.argv[1])
label, python_bin, service_path, log_path = sys.argv[2:]
payload = {
    'Label': label,
    'ProgramArguments': [python_bin, service_path],
    'RunAtLoad': True,
    'KeepAlive': True,
    'ProcessType': 'Background',
    'ThrottleInterval': 10,
    'StandardOutPath': log_path,
    'StandardErrorPath': log_path,
}
temporary = plist_path.with_name(f'.{plist_path.name}.{os.getpid()}.tmp')
try:
    with temporary.open('wb') as stream:
        plistlib.dump(payload, stream)
        stream.flush()
        os.fsync(stream.fileno())
    os.chmod(temporary, 0o600)
    os.replace(temporary, plist_path)
finally:
    if temporary.exists():
        temporary.unlink()
PY

launchctl bootout "gui/$UID/$LABEL" >/dev/null 2>&1 || true
sleep 1
launchctl bootstrap "gui/$UID" "$PLIST_PATH"
launchctl kickstart -k "gui/$UID/$LABEL"

ready=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  sleep 1
  if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    ready=1
    break
  fi
done

if [[ "$ready" != "1" ]]; then
  echo "服务未在预期时间内就绪，请检查日志：$LOG_PATH" >&2
  exit 1
fi

cat <<EOF
安装完成。

后台健康检查：http://127.0.0.1:$PORT/health
日志文件：$LOG_PATH
待安装到 Tampermonkey 的本地脚本：$USER_SCRIPT_PATH

最后两步：
1. 在 Tampermonkey 管理面板中导入上述本地脚本并启用。
2. 首次同步时，在 macOS 的自动化授权提示中允许控制“提醒事项”。

打开学习通作业列表：
https://mooc1-api.chaoxing.com/mooc-ans/mooc2/work/all-task?pageNum=1
EOF
