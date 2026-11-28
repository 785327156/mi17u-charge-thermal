#!/system/bin/sh
# uninstall.sh — 卸载时：先停守护，再恢复系统温控，最后清理
# 顺序纪律：不停守护就先还原，守护会立刻写回去
# v1.1.0：kill 前用 cmdline 校验 PID 归属，规避 PID 复用误杀；stock 语义 remove=0 + ctrl=0 双写
# 可覆盖路径（离线测试）：PROC_ROOT SH_BIN

MODDIR=${MODDIR_OVERRIDE:-${0%/*}}
CTL=${CTL:-/sys/class/xm_power/charger/charger_thermal/wired_ctrl_limit}
RM=${RM:-/sys/class/xm_power/charger/charger_thermal/wired_thermal_remove}
DAEMON="$MODDIR/charge_daemon.sh"
PROC_ROOT=${PROC_ROOT:-/proc}

# ---- kill 前确认 PID 确属本守护 ----
is_daemon_pid() {
  idp_pid=$1
  [ -z "$idp_pid" ] && return 1
  case "$idp_pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "$PROC_ROOT/$idp_pid/cmdline" ] || return 1
  idp_cmd=$(tr '\0' ' ' < "$PROC_ROOT/$idp_pid/cmdline" 2>/dev/null)
  case "$idp_cmd" in
    *"$DAEMON"*) return 0 ;;
    *) return 1 ;;
  esac
}

# 1. 停守护（PID 文件 + cmdline 归属校验后 kill）
if [ -f "$MODDIR/daemon.pid" ]; then
  DPID=$(cat "$MODDIR/daemon.pid" 2>/dev/null | tr -d ' \t\r\n')
  if is_daemon_pid "$DPID"; then
    kill "$DPID" 2>/dev/null
  fi
fi
# 兜底：只杀 cmdline 确含守护脚本路径的进程，排除自身
SELF_PID=$$
for p in "$PROC_ROOT"/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  fp=${p#"$PROC_ROOT"/}
  [ "$fp" = "$SELF_PID" ] && continue
  is_daemon_pid "$fp" || continue
  kill "$fp" 2>/dev/null
done
sleep 1

# 2. 恢复系统温控（stock 语义：remove=0 让系统 thermal 接管，ctrl 归零不额外限制）
echo 0 > "$RM" 2>/dev/null
echo 0 > "$CTL" 2>/dev/null

# 3. 清理运行态（含 v1.1.0 新增 manual 标记）
rm -f "$MODDIR/daemon.pid" "$MODDIR/mode" "$MODDIR/auto_stock" "$MODDIR/manual" "$MODDIR/state" 2>/dev/null

echo "mi17u_charge_thermal 已卸载：守护已停、系统温控已恢复(remove=0 ctrl=0)"
exit 0
