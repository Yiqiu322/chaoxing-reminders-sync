# 学习通待办同步到 macOS 提醒事项

把学习通作业列表中的「未提交」作业同步到 macOS 原生「提醒事项」。当作业变为「已提交」「待批阅」「已批阅」或「已完成」后，仅删除已经建立映射的对应提醒。同步成功后，服务会自动退出「提醒事项」应用。

> 本项目只使用 macOS 的「提醒事项」。不包含 Todoist，也不需要任何第三方待办账号。

## 功能特性

- 打开学习通作业列表后自动读取完整列表，并同步未提交作业。
- 按照「课程｜作业标题」创建提醒，并写入截止时间。
- 使用本地映射文件记录 `workId` 与提醒 ID，更新时优先按提醒 ID 定位。
- 作业状态变为 `已完成`、`待批阅`、`已批阅` 或 `已提交` 时，仅删除已映射的对应提醒。
- 列表读取失败、分页不完整、处于搜索筛选状态或结果为空时，不执行删除。
- 全部数据只在本机流转：学习通页面 → `127.0.0.1` 本地服务 → macOS「提醒事项」。
- 每次成功同步后自动退出「提醒事项」；同步失败时不会触发退出。

## 工作流程

```mermaid
flowchart LR
    A["学习通作业列表<br/>Tampermonkey 用户脚本"] -->|POST /sync<br/>本地同步密钥| B["本地 HTTP 服务<br/>127.0.0.1:43127"]
    B --> C["JXA / AppleScript<br/>reminders_sync.js"]
    C --> D["macOS 提醒事项<br/>列表：提醒"]
    B --> E["本地映射文件<br/>reminders_mapping.json"]
```

仓库只保存通用代码和安装脚本：

```text
.
├── chaoxing-reminders.user.js   # 用户脚本模板，密钥和端口为占位符
├── reminders_sync.js            # 操作 macOS 提醒事项的 JXA 脚本
├── sync_service.py              # 仅监听本机的 HTTP 同步服务
├── install.sh                   # macOS 安装、授权文件生成与 LaunchAgent 配置
├── scripts/build-release.sh     # 构建 Release 一键脚本与压缩包
├── .gitignore                   # 排除配置、映射、日志与本地备份
└── README.md
```

## 系统要求

- macOS，并可使用系统自带的「提醒事项」。
- Python 3.9 或更高版本，无第三方 Python 依赖。
- 浏览器已安装并启用 Tampermonkey。
- 已在浏览器中登录学习通，并能打开作业列表页面。

## 安装

### 方式一：Release 一键安装（推荐）

打开 [Releases](https://github.com/Yiqiu322/chaoxing-reminders-sync/releases/latest)，下载以下任一文件：

- `chaoxing-reminders-sync-release.zip`：解压后得到可执行的一键脚本，推荐。
- `chaoxing-reminders-sync.command`：直接的脚本文件。

双击 `chaoxing-reminders-sync.command` 即可完成后台服务、随机密钥、本地用户脚本和 LaunchAgent 的配置。如果 macOS 提示无法验证开发者，请右键该脚本并选择「打开」。

也可以在终端中执行：

```bash
curl -fL -o ~/Downloads/chaoxing-reminders-sync.command \
  https://github.com/Yiqiu322/chaoxing-reminders-sync/releases/latest/download/chaoxing-reminders-sync.command
chmod +x ~/Downloads/chaoxing-reminders-sync.command
xattr -d com.apple.quarantine ~/Downloads/chaoxing-reminders-sync.command 2>/dev/null || true
~/Downloads/chaoxing-reminders-sync.command
```

发布资产可在 `SHA256SUMS.txt` 中核对校验值。一键脚本自带全部安装文件，不会从其他来源下载代码；重复运行会保留已有的 `config.json` 和映射文件。

### 方式二：从源码安装

1. 获取本仓库到本机，例如：

   ```bash
   git clone <你的仓库地址> chaoxing-reminders-sync
   cd chaoxing-reminders-sync
   ```

2. 执行安装脚本：

   ```bash
   chmod +x install.sh
   ./install.sh
   ```

两种方式都会完成以下操作：

- 将运行文件安装到 `~/Library/Application Support/ChaoxingRemindersSync/`。
- 首次运行生成 64 位随机十六进制同步密钥，配置文件权限设为 `600`。
- 把同步密钥写入本地用户脚本副本，原模板不会改变。
- 创建并启动 LaunchAgent：`com.codex.chaoxing-reminders`。
- 启动后检查 `http://127.0.0.1:43127/health`。

如果该目录中已有 `config.json` 和映射文件，脚本会保留现有密钥与映射。

### 配置 Tampermonkey 并启用同步

1. 在 Tampermonkey 管理面板中选择「实用工具 / Utilities → 从文件导入」，导入：

   ```text
   ~/Library/Application Support/ChaoxingRemindersSync/chaoxing-reminders.user.js
   ```

   确认脚本版本为 `3.0.0` 并处于启用状态。该本地文件已经嵌入同步密钥，请勿上传或分享。

2. 首次同步时，macOS 会弹出自动化授权提示。请进入「系统设置 → 隐私与安全性 → 自动化」，允许调用 AppleScript 的进程控制「提醒事项」。不同系统版本中，提示来源可能显示为 `Python`、`osascript` 或终端。

3. 打开学习通作业列表：

   ```text
   https://mooc1-api.chaoxing.com/mooc-ans/mooc2/work/all-task?pageNum=1
   ```

   用户脚本会自动读取所有分页并发送同步请求。同步成功后，提醒事项中会出现未提交作业，随后「提醒事项」应用会自动退出。下次同步时 `osascript` 会按需重新唤起它。

## 安装验证

检查后台服务：

```bash
curl -fsS http://127.0.0.1:43127/health
```

预期输出：

```json
{"ok": true, "target": "reminders"}
```

查看同步日志：

```bash
tail -f ~/Library/Logs/chaoxing-reminders-sync.log
```

成功同步会出现类似记录：

```text
2026-12-23T19:24:57+08:00 reminders quit ok
2026-12-23T19:24:57+08:00 sync ok complete=1 created=0 updated=1 unchanged=3 skipped=0 deleted=0
```

日志只记录状态和数量，不记录课程、作业标题、同步密钥或完整映射。

## 同步与删除规则

### 完整列表判断

脚本只有在同时满足以下条件时，才把本次列表标记为 `complete=true`：

- 当前 URL 不包含非空 `search` 搜索参数。
- 第一页成功读取且至少解析出一条有效作业。
- 页数不超过 30 页。
- 后续每一页都成功读取，且每页至少解析出一条有效作业。

后端还会再次检查 `complete` 必须显式为 `true`，且有效载荷中的 `rows` 不能为空。只要列表不完整，服务仍可更新已存在的未提交作业，但不会删除任何提醒。

### 新建与更新

- 仅状态严格等于「未提交」且 `dueAt` 能解析的作业会进入创建/更新队列。
- 提醒标题格式为 `课程｜作业标题`，课程名首尾的书名号会自动去掉。
- 提醒正文包含 `[chaoxing-work-id:<workId>]` 标记。
- 截止时间来自页面倒计时。脚本对同一作业做短时稳定化处理，避免每次扫描造成分钟级漂移。
- `dueAt` 不合法或同一 `workId` 出现冲突状态时，该作业会被跳过或排除，不会贸然删除。

### 删除保护

一个提醒只有同时满足以下条件才会被删除：

1. 本次列表是完整的 `complete=true`。
2. 该 `workId` 已存在于本地映射中。
3. 该作业本次不在未提交队列中，且状态没有冲突。
4. 该作业的状态属于 `已完成`、`待批阅`、`已批阅`、`已提交` 之一。

服务不会按标题批量清空提醒，也不会删除没有建立映射的提醒。若无法按映射 ID 找到提醒，会尝试仅匹配唯一同名提醒；存在多个同名提醒时会跳过。

## 本地配置与映射

运行目录：

```text
~/Library/Application Support/ChaoxingRemindersSync/
```

运行时文件：

- `config.json`：包含监听端口与本机同步密钥，权限 `600`；由 `install.sh` 生成。
- `reminders_mapping.json`：包含学习通作业 ID 与提醒 ID 的对应关系，权限 `600`；由服务维护。
- `chaoxing-reminders.user.js`：已经写入同步密钥的本地用户脚本副本，权限 `600`。
- `sync_service.py`、`reminders_sync.js`：后台服务及提醒事项自动化脚本。

这些运行时文件都被 `.gitignore` 排除，**不要上传到 GitHub**。

## 本地 HTTP 接口

服务只绑定 `127.0.0.1`，不会监听局域网或公网。

### `GET /health`

```json
{"ok": true, "target": "reminders"}
```

### `POST /sync`

请求头：

```text
Content-Type: application/json
X-Chaoxing-Sync-Key: <config.json 中的 64 位同步密钥>
```

请求体示例（数据均为虚构）：

```json
{
  "version": 2,
  "complete": true,
  "rows": [
    {
      "workId": "10000001",
      "title": "示例作业",
      "course": "示例课程",
      "status": "未提交",
      "dueAt": "2026-12-31T15:59:00.000Z"
    }
  ]
}
```

成功响应包含 `ok`、`complete` 及 `created`、`updated`、`unchanged`、`skipped`、`deleted` 计数。密钥错误返回 `403`；载荷非法返回 `502` 与 `sync_failed`，不会执行删除。

## 后台服务管理

查看状态：

```bash
launchctl print "gui/$(id -u)/com.codex.chaoxing-reminders"
```

重启服务：

```bash
launchctl kickstart -k "gui/$(id -u)/com.codex.chaoxing-reminders"
```

查看日志：

```bash
tail -n 50 ~/Library/Logs/chaoxing-reminders-sync.log
```

停止并移除后台任务：

```bash
launchctl bootout "gui/$(id -u)/com.codex.chaoxing-reminders"
rm ~/Library/LaunchAgents/com.codex.chaoxing-reminders.plist
```

运行目录中包含映射文件。确认不再需要保留映射后，再手动移除对应的 `ChaoxingRemindersSync` 目录。

## 安全与隐私

- 仓库中只包含模板代码、安装脚本和文档；不包含真实同步密钥、课程名、作业标题、学习通账号、提醒 ID、日志、浏览器 Profile 或 Tampermonkey 存储。
- 同步请求只发送给 `127.0.0.1`，且服务会校验自定义请求头中的本地同步密钥。
- 安装脚本为每台机器单独生成随机密钥；权限设置为 `600`。
- 用户脚本模板中的占位符不能直接运行。安装脚本只在本地运行目录生成带密钥的脚本副本。
- 「提醒事项」应用会在每次成功同步后退出，但本地 HTTP 服务和浏览器页面不会退出。
- 若仓库需要转为公开，请在公开前再次检查 Git 历史、Issues、提交作者邮箱，并确保没有提交任何 `config.json`、`reminders_mapping.json`、日志或本地生成脚本。

## 常见问题

### 健康检查失败

查看 `launchctl print` 与日志。确认安装脚本找到的 Python 路径有效，并可手动运行：

```bash
python3 ~/Library/Application\ Support/ChaoxingRemindersSync/sync_service.py
```

如果提示 `invalid local configuration`，请删除或重新生成有问题的本地 `config.json`，然后再次运行 `install.sh`。

### 日志出现 `sync failed Reminders automation failed`

通常是 macOS 自动化权限未授权、提醒事项列表名称不叫「提醒」，或系统脚本执行环境不可用。请在「系统设置 → 隐私与安全性 → 自动化」中允许对应进程控制「提醒事项」，并确认列表名称。

### 页面打开后没有提醒

- 确认 Tampermonkey 中的脚本版本正确且处于启用状态。
- 确认导入的是安装脚本生成到运行目录的本地副本，而不是仓库中的模板文件。
- 查看页面开发者工具 Console 是否有 `[作业同步]` 日志。
- 检查日志是否出现 `HTTP 403` 或 `local service unavailable`。

### 为什么同步成功后「提醒事项」会退出

这是当前版本的预期行为：服务在提醒写入和映射保存完成后执行一次退出请求，并记录 `reminders quit ok`。同步失败或载荷非法时不会执行退出。

### 修改端口

可以修改运行目录 `config.json` 的 `port` 后重新执行 `install.sh`；安装脚本会把该端口写入重新生成的本地用户脚本。随后需要在 Tampermonkey 中重新导入该脚本，并重启服务。

## 已知限制

- 依赖学习通当前作业列表页面的 DOM 结构、分页方式和中文状态文案；页面改版后需要更新选择器或状态集合。
- 截止时间依赖页面倒计时文字，精度和稳定性受页面显示方式影响；没有可解析截止时间的未提交作业不会创建提醒。
- 最多扫描 30 页、单次最多接受 600 条有效记录；超过范围时按不完整列表处理，不会删除。
- 目标列表固定为系统「提醒事项」中的 `提醒`。
- 此工具只读取作业列表并维护提醒，不会提交作业，也不会修改学习通上的任何内容。
- 每次成功同步都会退出提醒事项，包括没有数据变化的成功同步。

## 开发检查

```bash
bash -n install.sh
python3 -m py_compile sync_service.py
node --check reminders_sync.js
node --check chaoxing-reminders.user.js
```

构建 Release 资产：

```bash
./scripts/build-release.sh
```

提交前应检查真实同步密钥、绝对用户路径、提醒链接、真实映射 ID、课程与作业标题以及日志，确认没有进入工作区和 Git 历史。

本仓库未声明开源许可证。若计划公开，请先确认是否需要添加合适的 `LICENSE`。
