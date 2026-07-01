# Codex logs_2.sqlite 高频写盘修复补丁 v3

## 背景

Codex 的日志数据库 `~/.codex/logs_2.sqlite` 使用 WAL 模式运行，TRACE 级日志以 ~28 行/秒的速率持续写盘，占全部写入的 100%。长时间运行后数据库膨胀至数十 MB，产生不必要的磁盘 I/O。

## 原理

在 SQLite `logs` 表上创建 BEFORE INSERT 触发器 `drop_low_level_logs`，当插入的日志级别为 TRACE、DEBUG 或 INFO 时，静默丢弃该行（`RAISE(IGNORE)`）。WARN 和 ERROR 级别日志不受影响，正常写入。同时将 journal mode 从 WAL 切换为 DELETE，消除 WAL/SHM 文件。

## 文件内容

| 文件 | 说明 |
|------|------|
| `patch_codex_logs.sh` | Linux/macOS 补丁脚本（自动停止 Codex → 备份 → 修补 → 替换） |
| `patch_codex_logs.bat` | Windows 补丁脚本（同上） |
| `verify_codex_logs.py` | 验证脚本（只读打开，等待 15s 确认 MAX(id) 不增长） |
| `codex_logs_trigger_patch_v3.zip` | 预打包压缩包（含上述所有文件） |
| `README.md` | 本说明文件 |

## 使用方法

### 1. 克隆仓库

```bash
git clone https://github.com/yangtzech/codex-logs-trigger-patch.git
cd codex-logs-trigger-patch
```

### 2. 打补丁

**Linux / macOS：**

```bash
chmod +x patch_codex_logs.sh
./patch_codex_logs.sh
```

**Windows：**

双击运行 `patch_codex_logs.bat`，或在终端执行：

```cmd
patch_codex_logs.bat
```

脚本会自动备份原库为 `logs_2.sqlite.bak`。

### 3. 重启 Codex 后验证

```bash
python3 verify_codex_logs.py
```

### 验证输出示例

```
==================================================
VERIFICATION: Codex logs trigger patch
==================================================
Journal mode: delete
Triggers: ['drop_low_level_logs']
Baseline MAX(id): 944269
Baseline row count: 30758
WAL exists: False
DB size: 56.6 MB

Waiting 15s...
After 15s MAX(id): 944269, growth: 0
After 15s row count: 30758, growth: 0

==================================================
RESULT: PASS
MAX(id) and row count stable.
TRACE/DEBUG/INFO logs blocked by trigger.
WAL absent. No unnecessary disk I/O.
==================================================
```

## 回滚

```bash
# Linux / macOS
cp ~/.codex/logs_2.sqlite.bak ~/.codex/logs_2.sqlite

# Windows
copy %USERPROFILE%\.codex\logs_2.sqlite.bak %USERPROFILE%\.codex\logs_2.sqlite
```

## 注意事项

- **补丁持久化**：触发器存储在数据库 schema 中，Codex 重启后依然生效
- **升级失效**：如果 Codex 升级后重建了日志数据库，触发器会丢失，需重新执行补丁
- **只读验证**：验证脚本使用 `?mode=ro` 只读模式打开，不会产生额外 WAL/SHM 文件
