@echo off
chcp 65001 >nul 2>&1
setlocal enabledelayedexpansion
:: ============================================================
:: Codex logs_2.sqlite 高频写盘修复脚本 (Windows)
:: 作用：在 logs 表创建 BEFORE INSERT 触发器，丢弃 TRACE/DEBUG/INFO 日志
::       并将 journal mode 从 WAL 切换为 DELETE，消除 WAL 文件
:: ============================================================

set "DB=%USERPROFILE%\.codex\logs_2.sqlite"
set "BAK=%USERPROFILE%\.codex\logs_2.sqlite.bak"
set "TMP=%TEMP%\logs_2_patch_%RANDOM%.tmp"

echo ==========================================
echo  Codex logs DB: patch trigger + checkpoint
echo ==========================================

:: --- 前置检查 ---
if not exist "%DB%" (
    echo [ERROR] 数据库不存在: %DB%
    pause
    exit /b 1
)

:: --- 停止 Codex ---
echo [1] 检查 Codex 进程...
tasklist /FI "IMAGENAME eq codex.exe" 2>nul | find /I "codex.exe" >nul
if %ERRORLEVEL% equ 0 (
    echo     发现 Codex 进程，尝试停止...
    taskkill /F /IM codex.exe >nul 2>&1
    timeout /t 2 >nul
    tasklist /FI "IMAGENAME eq codex.exe" 2>nul | find /I "codex.exe" >nul
    if !ERRORLEVEL! equ 0 (
        echo     [WARN] Codex 仍在运行，请手动关闭后重试
        pause
        exit /b 1
    )
    echo     Codex 已停止
) else (
    echo     Codex 未运行，继续
)

:: --- 备份原始数据库 ---
echo [2] 备份原始数据库...
copy /Y "%DB%" "%BAK%" >nul
if exist "%DB%-wal" copy /Y "%DB%-wal" "%BAK%-wal" >nul
if exist "%DB%-shm" copy /Y "%DB%-shm" "%BAK%-shm" >nul
echo     备份至: %BAK% (+wal/+shm)

:: --- 复制到临时目录 ---
echo [3] 复制到临时目录修补...
copy /Y "%DB%" "%TMP%" >nul
if exist "%DB%-wal" copy /Y "%DB%-wal" "%TMP%-wal" >nul
if exist "%DB%-shm" copy /Y "%DB%-shm" "%TMP%-shm" >nul

:: --- 应用触发器 + WAL checkpoint + 切换 journal mode ---
echo [4] 应用触发器 + checkpoint + 切换 journal mode...
python - "%TMP%" << "PYEOF"
import sqlite3, sys, os

db = sys.argv[1]
conn = sqlite3.connect(db, timeout=10)
cur = conn.cursor()

cur.execute("SELECT name FROM sqlite_master WHERE type='trigger' AND name='drop_low_level_logs'")
if cur.fetchone():
    cur.execute("DROP TRIGGER drop_low_level_logs")
    print("    [INFO] 已删除旧触发器")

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

cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
print("    WAL checkpoint 完成")

cur.execute("PRAGMA journal_mode=DELETE")
print("    Journal mode 已切换为 DELETE")

cur.execute("SELECT name FROM sqlite_master WHERE type='trigger' AND name='drop_low_level_logs'")
assert cur.fetchone(), "触发器创建失败!"
cur.execute("SELECT MAX(id) FROM logs")
print(f"    MAX(id): {cur.fetchone()[0]}")

conn.close()

for ext in ["-wal", "-shm"]:
    f = db + ext
    if os.path.exists(f):
        os.remove(f)

print("    修补完成")
PYEOF

if %ERRORLEVEL% neq 0 (
    echo [ERROR] Python 修补失败
    pause
    exit /b 1
)

:: --- 替换原文件 ---
echo [5] 替换原数据库文件...
move /Y "%TMP%" "%DB%" >nul
if exist "%DB%-wal" del /F "%DB%-wal" >nul 2>&1
if exist "%DB%-shm" del /F "%DB%-shm" >nul 2>&1
echo     已替换 %DB%

:: --- 清理 ---
if exist "%TMP%-wal" del /F "%TMP%-wal" >nul 2>&1
if exist "%TMP%-shm" del /F "%TMP%-shm" >nul 2>&1

echo.
echo ==========================================
echo  Done! 请重启 Codex
echo  验证: python "%USERPROFILE%\Downloads\verify_codex_logs.py"
echo  回滚: copy "%BAK%" "%DB%"
echo ==========================================
pause
