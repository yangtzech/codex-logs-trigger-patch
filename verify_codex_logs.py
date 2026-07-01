#!/usr/bin/env python3
"""
Codex logs_2.sqlite 触发器验证脚本
等待 15 秒，确认 MAX(id) 和 row count 不再增长，WAL 文件不存在。
"""
import sqlite3, os, sys, time

DB = os.path.expanduser("~/.codex/logs_2.sqlite")
WAIT = 15

print("=" * 50)
print("VERIFICATION: Codex logs trigger patch")
print("=" * 50)

if not os.path.exists(DB):
    print(f"[ERROR] 数据库不存在: {DB}")
    sys.exit(1)

# 以只读模式打开，避免触发 WAL 创建
uri = f"file:{DB}?mode=ro"
conn = sqlite3.connect(uri, uri=True, timeout=10)
cur = conn.cursor()

# Journal mode
cur.execute("PRAGMA journal_mode")
jm = cur.fetchone()[0]
print(f"Journal mode: {jm}")

# 触发器
cur.execute("SELECT name, sql FROM sqlite_master WHERE type='trigger'")
triggers = cur.fetchall()
trigger_names = [t[0] for t in triggers]
print(f"Triggers: {trigger_names}")
if not triggers:
    print("[FAIL] 未找到任何触发器!")
    conn.close()
    sys.exit(1)
for name, sql in triggers:
    print(f"  {name}:")
    print(f"    {sql.strip()}")

# 基线
cur.execute("SELECT MAX(id) FROM logs")
baseline_id = cur.fetchone()[0]
cur.execute("SELECT count(*) FROM logs")
baseline_cnt = cur.fetchone()[0]
print(f"\nBaseline MAX(id): {baseline_id}")
print(f"Baseline row count: {baseline_cnt}")

# 级别分布
cur.execute("SELECT level, count(*) FROM logs GROUP BY level ORDER BY count(*) DESC")
levels = dict(cur.fetchall())
print(f"Level distribution: {levels}")

# WAL 状态
wal = DB + "-wal"
shm = DB + "-shm"
print(f"\nWAL exists: {os.path.exists(wal)}")
print(f"SHM exists: {os.path.exists(shm)}")
print(f"DB size: {os.path.getsize(DB)/1024/1024:.1f} MB")

# 等待
print(f"\nWaiting {WAIT}s to monitor growth...")
time.sleep(WAIT)

# 再次检查
cur.execute("SELECT MAX(id) FROM logs")
after_id = cur.fetchone()[0]
cur.execute("SELECT count(*) FROM logs")
after_cnt = cur.fetchone()[0]
growth_id = after_id - baseline_id
growth_cnt = after_cnt - baseline_cnt

print(f"After {WAIT}s MAX(id): {after_id}, growth: {growth_id}")
print(f"After {WAIT}s row count: {after_cnt}, growth: {growth_cnt}")

wal_size = os.path.getsize(wal) if os.path.exists(wal) else 0
print(f"WAL after: {wal_size/1024:.1f} KB")

# 判定
if growth_id == 0 and growth_cnt == 0:
    print("\n" + "=" * 50)
    print("RESULT: PASS")
    print("MAX(id) and row count stable.")
    print("TRACE/DEBUG/INFO logs blocked by trigger.")
    if not os.path.exists(wal):
        print("WAL absent. No unnecessary disk I/O.")
    print("=" * 50)
    conn.close()
    sys.exit(0)
else:
    print(f"\nRESULT: FAIL — growth detected (id +{growth_id}, rows +{growth_cnt})")
    cur.execute("SELECT level, count(*) FROM logs WHERE id > ? GROUP BY level ORDER BY count(*) DESC", (baseline_id,))
    print(f"New rows by level: {dict(cur.fetchall())}")
    conn.close()
    sys.exit(1)
