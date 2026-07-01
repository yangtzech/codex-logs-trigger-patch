#!/usr/bin/env bash
# ============================================================
# Codex logs_2.sqlite 高频写盘修复脚本
# 作用：在 logs 表创建 BEFORE INSERT 触发器，丢弃 TRACE/DEBUG/INFO 日志
#       并将 journal mode 从 WAL 切换为 DELETE，消除 WAL 文件
# ============================================================
set -euo pipefail

DB="$HOME/.codex/logs_2.sqlite"
BAK="$HOME/.codex/logs_2.sqlite.bak"
TMP="/tmp/logs_2_patch_$$"

echo "=========================================="
echo " Codex logs DB: patch trigger + checkpoint"
echo "=========================================="

# --- 前置检查 ---
if [ ! -f "$DB" ]; then
    echo "[ERROR] 数据库不存在: $DB"
    exit 1
fi

# --- 停止 Codex ---
echo "[1] 检查 Codex 进程..."
if pgrep -x codex >/dev/null 2>&1 || pgrep -f "codex " >/dev/null 2>&1; then
    echo "    发现 Codex 进程，尝试停止..."
    pkill -x codex 2>/dev/null || pkill -f "codex " 2>/dev/null || true
    sleep 2
    if pgrep -x codex >/dev/null 2>&1 || pgrep -f "codex " >/dev/null 2>&1; then
        echo "    [WARN] Codex 仍在运行，请手动关闭后重试"
        exit 1
    fi
    echo "    Codex 已停止"
else
    echo "    Codex 未运行，继续"
fi

# --- 备份原始数据库 ---
echo "[2] 备份原始数据库..."
cp "$DB" "$BAK"
cp "$DB-wal" "$BAK-wal" 2>/dev/null || true
cp "$DB-shm" "$BAK-shm" 2>/dev/null || true
echo "    备份至: $BAK (+wal/+shm)"

# --- 复制到 /tmp 进行修补 ---
echo "[3] 复制到临时目录修补..."
cp "$DB" "$TMP"
cp "$DB-wal" "$TMP-wal" 2>/dev/null || true
cp "$DB-shm" "$TMP-shm" 2>/dev/null || true

# --- 应用触发器 + WAL checkpoint + 切换 journal mode ---
echo "[4] 应用触发器 + checkpoint + 切换 journal mode..."
python3 - "$TMP" << 'PYEOF'
import sqlite3, sys, os

db = sys.argv[1]
conn = sqlite3.connect(db, timeout=10)
cur = conn.cursor()

# 删除已有触发器（如果有）
cur.execute("SELECT name FROM sqlite_master WHERE type='trigger' AND name='drop_low_level_logs'")
if cur.fetchone():
    cur.execute("DROP TRIGGER drop_low_level_logs")
    print("    [INFO] 已删除旧触发器")

# 创建触发器
cur.execute("""
    CREATE TRIGGER drop_low_level_logs
    BEFORE INSERT ON logs
    FOR EACH ROW
    WHEN NEW.level IN ('TRACE', 'DEBUG', 'INFO')
    BEGIN
        SELECT RAISE(IGNORE);
    END;
""")
print("    触发器 drop_low_level_logs 已创建")

# WAL checkpoint
cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
print("    WAL checkpoint 完成")

# 切换 journal mode
cur.execute("PRAGMA journal_mode=DELETE")
print("    Journal mode 已切换为 DELETE")

# 验证
cur.execute("SELECT name FROM sqlite_master WHERE type='trigger' AND name='drop_low_level_logs'")
assert cur.fetchone(), "触发器创建失败!"
cur.execute("SELECT MAX(id) FROM logs")
print(f"    MAX(id): {cur.fetchone()[0]}")

conn.close()

# 清理 WAL/SHM（checkpoint 后不应存在，但以防万一）
for ext in ["-wal", "-shm"]:
    f = db + ext
    if os.path.exists(f):
        os.remove(f)

print("    修补完成")
PYEOF

# --- 替换原文件 ---
echo "[5] 替换原数据库文件..."
mv "$TMP" "$DB"
rm -f "$DB-wal" "$DB-shm"
echo "    已替换 $DB"

# --- 清理 ---
rm -f "$TMP-wal" "$TMP-shm" 2>/dev/null || true

echo ""
echo "=========================================="
echo " Done! 请重启 Codex"
echo " 验证: python3 ~/Downloads/verify_codex_logs.py"
echo " 回滚: cp '$BAK' '$DB'"
echo "=========================================="
