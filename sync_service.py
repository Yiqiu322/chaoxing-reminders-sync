#!/usr/bin/env python3
import datetime as dt
import http.server
import json
import os
import pathlib
import re
import secrets
import subprocess
import threading

BASE = pathlib.Path(__file__).resolve().parent
CONFIG_PATH = BASE / 'config.json'
REMINDER_STATE_PATH = BASE / 'reminders_mapping.json'
REMINDER_SYNC_SCRIPT = BASE / 'reminders_sync.js'
ZONE = dt.timezone(dt.timedelta(hours=8))
PENDING_STATUS = '未提交'
SUBMITTED_STATUSES = frozenset({'已完成', '待批阅', '已批阅', '已提交'})
MAX_ROWS = 600


def log(message):
    stamp = dt.datetime.now(ZONE).isoformat(timespec='seconds')
    print(f'{stamp} {message}', flush=True)


def read_config():
    with CONFIG_PATH.open('r', encoding='utf-8') as stream:
        config = json.load(stream)
    port = config.get('port')
    secret = config.get('secret')
    if (
        isinstance(port, bool)
        or not isinstance(port, int)
        or not 1024 <= port <= 65535
        or not isinstance(secret, str)
        or not re.fullmatch(r'[0-9a-f]{64}', secret)
    ):
        raise RuntimeError('invalid local configuration')
    return config


CONFIG = read_config()
LOCAL_SECRET = CONFIG['secret']
LOCK = threading.Lock()


def parse_due(value):
    if not value:
        return None
    try:
        parsed = dt.datetime.fromisoformat(value.replace('Z', '+00:00'))
    except (TypeError, ValueError):
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZONE)
    return parsed.astimezone(dt.timezone.utc)


def validate_payload(data):
    if not isinstance(data, dict):
        raise ValueError('invalid payload schema')
    if data.get('version') == 1 and isinstance(data.get('tasks'), list):
        legacy = data['tasks']
        if len(legacy) > MAX_ROWS:
            raise ValueError('too many tasks')
        rows = []
        for raw in legacy:
            if not isinstance(raw, dict):
                continue
            rows.append({
                'workId': str(raw.get('workId', '')),
                'title': str(raw.get('title', '')).strip(),
                'course': str(raw.get('course', '')).strip(),
                'status': PENDING_STATUS,
                'dueAt': str(raw.get('dueAt', '')).strip(),
            })
        return rows, False
    if data.get('version') != 2 or not isinstance(data.get('rows'), list):
        raise ValueError('invalid payload schema')
    if len(data['rows']) > MAX_ROWS:
        raise ValueError('too many tasks')
    rows = []
    for raw in data['rows']:
        if not isinstance(raw, dict):
            continue
        work_id = str(raw.get('workId', ''))
        title = str(raw.get('title', '')).strip()
        course = str(raw.get('course', '')).strip()
        status = str(raw.get('status', '')).strip()
        due_at = str(raw.get('dueAt', '')).strip()
        if not work_id.isdigit() or not title or not course or not status:
            continue
        rows.append({'workId': work_id, 'title': title, 'course': course, 'status': status, 'dueAt': due_at})
    complete = data.get('complete') is True and bool(rows)
    return rows, complete


def split_rows(rows):
    status_by_id = {}
    conflicting = set()
    for row in rows:
        work_id = row['workId']
        if work_id in status_by_id and status_by_id[work_id] != row['status']:
            conflicting.add(work_id)
        status_by_id[work_id] = row['status']

    pending = []
    seen = set()
    for row in rows:
        work_id = row['workId']
        if row['status'] != PENDING_STATUS or work_id in seen or work_id in conflicting:
            continue
        if not parse_due(row['dueAt']):
            continue
        seen.add(work_id)
        pending.append({'workId': work_id, 'title': row['title'], 'course': row['course'], 'dueAt': row['dueAt']})
    return pending, status_by_id, conflicting


def collect_stale_ids(mapping, pending, status_by_id, conflicting, complete):
    if not complete:
        return []
    pending_ids = {item['workId'] for item in pending}
    return [
        work_id
        for work_id in mapping
        if work_id not in pending_ids
        and work_id not in conflicting
        and status_by_id.get(work_id) in SUBMITTED_STATUSES
    ]


def load_mapping():
    try:
        with REMINDER_STATE_PATH.open('r', encoding='utf-8') as stream:
            data = json.load(stream)
        return data if isinstance(data, dict) else {}
    except FileNotFoundError:
        return {}


def save_mapping(mapping):
    temp = REMINDER_STATE_PATH.with_suffix('.tmp')
    with temp.open('w', encoding='utf-8') as stream:
        json.dump(mapping, stream, ensure_ascii=False, separators=(',', ':'))
        stream.flush()
        os.fsync(stream.fileno())
    os.chmod(temp, 0o600)
    os.replace(temp, REMINDER_STATE_PATH)


def sync_reminders(items, stale_ids):
    mapping = load_mapping()
    payload = json.dumps(items, ensure_ascii=False, separators=(',', ':'))
    map_payload = json.dumps(mapping, ensure_ascii=False, separators=(',', ':'))
    stale_payload = json.dumps(stale_ids, ensure_ascii=False, separators=(',', ':'))
    try:
        result = subprocess.run(
            ['/usr/bin/osascript', '-l', 'JavaScript', str(REMINDER_SYNC_SCRIPT), payload, map_payload, stale_payload],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=120,
            text=True,
        )
    except subprocess.TimeoutExpired:
        raise RuntimeError('Reminders automation timed out') from None
    if result.returncode != 0:
        raise RuntimeError('Reminders automation failed')
    try:
        response = json.loads(result.stdout.strip())
        counts = response['counts']
        updated_mapping = response['mapping']
        keys = ('created', 'updated', 'unchanged', 'skipped', 'deleted')
        if not isinstance(updated_mapping, dict) or any(not isinstance(counts.get(key), int) for key in keys):
            raise ValueError('invalid response')
    except (KeyError, TypeError, ValueError, json.JSONDecodeError):
        raise RuntimeError('Reminders automation returned invalid data') from None
    if updated_mapping != mapping:
        save_mapping(updated_mapping)
    return counts


def quit_reminders():
    try:
        result = subprocess.run(
            ['/usr/bin/osascript', '-e', 'with timeout of 15 seconds', '-e', 'tell application "Reminders" to quit', '-e', 'end timeout'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
            timeout=20,
        )
    except subprocess.TimeoutExpired:
        log('reminders quit failed timed out')
        return
    if result.returncode != 0:
        log(f'reminders quit failed exit={result.returncode}')
        return
    log('reminders quit ok')


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, _format, *args):
        return

    def reply(self, status, body):
        raw = json.dumps(body, ensure_ascii=False).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(raw)))
        self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(raw)
        self.close_connection = True

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', 'Content-Type, X-Chaoxing-Sync-Key')
        self.send_header('Access-Control-Max-Age', '600')
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_GET(self):
        if self.path == '/health':
            self.reply(200, {'ok': True, 'target': 'reminders'})
        else:
            self.reply(404, {'ok': False})

    def do_POST(self):
        if self.path != '/sync':
            self.reply(404, {'ok': False})
            return
        provided = self.headers.get('X-Chaoxing-Sync-Key', '')
        if not secrets.compare_digest(provided, LOCAL_SECRET):
            self.reply(403, {'ok': False})
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            self.reply(400, {'ok': False})
            return
        if length <= 0 or length > 512_000:
            self.reply(413, {'ok': False})
            return
        try:
            payload = json.loads(self.rfile.read(length).decode('utf-8'))
            rows, complete = validate_payload(payload)
            pending, status_by_id, conflicting = split_rows(rows)
            with LOCK:
                stale_ids = collect_stale_ids(load_mapping(), pending, status_by_id, conflicting, complete)
                counts = sync_reminders(pending, stale_ids)
            quit_reminders()
            log('sync ok complete=%d %s' % (int(complete), ' '.join(f'{key}={value}' for key, value in counts.items())))
            self.reply(200, {'ok': True, 'complete': complete, **counts})
        except Exception as error:
            message = str(error)
            safe = re.search(r'invalid payload schema|too many tasks|Reminders automation timed out|Reminders automation failed|Reminders automation returned invalid data', message)
            log('sync failed ' + (safe.group(0) if safe else type(error).__name__))
            self.reply(502, {'ok': False, 'error': 'sync_failed'})


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', CONFIG['port']), Handler)
    server.daemon_threads = True
    log(f'listening on 127.0.0.1:{CONFIG["port"]} (reminders only)')
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == '__main__':
    main()
