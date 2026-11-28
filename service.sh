#!/system/bin/sh
# service.sh — 开机安全拉起充电温控守护 v1.1.0
# 纪律：不阻塞开机、等系统就绪、防重复启动、PID 复用不误判、禁用/卸载静默退出
# 可覆盖路径（离线测试）：PROC_ROOT SAMPLE SH_BIN LOG MODDIR_OVERRIDE

MODDIR=${MODDIR_OVERRIDE:-${0%/*}}
PIDF="$MODDIR/daemon.pid"
LOG=${LOG:-/data/adb/mi17u_charge_thermal.log}
PROC_ROOT=${PROC_ROOT:-/proc}
SAMPLE=${SAMPLE:-2}
SH_BIN=${SH_BIN:-/system/bin/sh}
BOOT_WAIT=${BOOT_WAIT:-60}

CTL=${CTL:-/sys/class/xm_power/charger/charger_thermal/wired_ctrl_limit}
RM=${RM:-/sys/class/xm_power/charger/charger_thermal/wired_thermal_remove}
DAEMON="$MODDIR/charge_daemon.sh"

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

# 自身 PID（cmdline 查重时排除，避免把本脚本的文本当成守护）
SELF_PID=$$
SELF_BASE=${0##*/}

# 等系统完全启动（最多 120 秒，超时兜底继续，绝不无限阻塞开机）
i=0
while [ "$i" -lt "$BOOT_WAIT" ]; do
  [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
  [ "$SAMPLE" -gt 0 ] && sleep "$SAMPLE"
  i=$((i+1))
done

# 禁用/卸载标记：不启动
[ -f "$MODDIR/disable" ] && { log "模块已禁用，不启动"; exit 0; }
[ -f "$MODDIR/remove" ]  && { log "模块已卸载，不启动"; exit 0; }

# 启动前复核控制节点（含 v1.1.0 新增的 remove 节点）
[ -w "$CTL" ] || { log "控制节点 $CTL 不可写，跳过启动"; exit 0; }
[ -w "$RM" ]  || { log "控制节点 $RM 不可写，跳过启动"; exit 0; }

# ---- 判定某 PID 是否确属本守护 ----
is_daemon_pid() {
  idp_pid=$1
  [ -z "$idp_pid" ] && return 1
  case "$idp_pid" in ''|*[!0-9]*) return 1 ;; esac
  [ "$idp_pid" = "$SELF_PID" ] && return 1
  [ -r "$PROC_ROOT/$idp_pid/cmdline" ] || return 1
  idp_cmd=$(tr '\0' ' ' < "$PROC_ROOT/$idp_pid/cmdline" 2>/dev/null)
  # 必须含完整守护路径，且是 sh 执行（排除仅路径文本出现在别处的无关命令）
  case "$idp_cmd" in
    *"$DAEMON"*) ;;
    *) return 1 ;;
  esac
  case "$idp_cmd" in
    *"$SELF_BASE"*) return 1 ;;   # 本 service.sh 自身或同名文本，不算守护
  esac
  return 0
}

# 防重复启动：PID 文件 + cmdline 归属双重校验
if [ -f "$PIDF" ]; then
  OLDPID=$(cat "$PIDF" 2>/dev/null | tr -d ' \t\r\n')
  if is_daemon_pid "$OLDPID"; then
    log "守护已在运行 pid=$OLDPID（cmdline 已核对），跳过启动"
    exit 0
  else
    log "PID 文件陈旧或 PID 复用 pid=$OLDPID，清理后继续启动"
    rm -f "$PIDF" 2>/dev/null
  fi
fi

# 兜底：按 cmdline 找残留守护（排除自身）
for p in "$PROC_ROOT"/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  fp=${p#"$PROC_ROOT"/}
  is_daemon_pid "$fp" || continue
  log "发现已运行守护 pid=$fp，跳过启动"
  exit 0
done

# 后台启动守护（nohup 脱离会话），确认存活后再写 PID 文件
log "启动充电温控守护 v1.1.0"
nohup "$SH_BIN" "$DAEMON" >/dev/null 2>&1 &
NPID=$!
# 给一点时间让进程落地
[ "$SAMPLE" -gt 0 ] && sleep 1
# 存活判定：进程目录 / cmdline 归属 / kill -0 三重，任一成立即认为已拉起
# kill -0 不依赖 PROC_ROOT，真机与离线 mock 都可靠
if [ -d "$PROC_ROOT/$NPID" ] || is_daemon_pid "$NPID" || kill -0 "$NPID" 2>/dev/null; then
  echo "$NPID" > "$PIDF" 2>/dev/null
  log "守护已启动 pid=$NPID"
  exit 0
else
  log "守护启动失败 pid=$NPID 未存活，不写 PID 文件"
  exit 1
fi
