#!/system/bin/sh
# ============================================================
# 小米 17 Ultra 充电温控 PID 守护 (mi17u_charge_thermal) v1.1.0
#
# 控制面（mca_charger_thermal 驱动）：
#   wired_ctrl_limit     温控档位 0~16（0=无限制满功率，越大限制越严）
#   wired_thermal_remove 1=移除系统温控(满功率) 0=恢复系统温控
#
# 温度源（v1.1.0）：
#   电池：/sys/class/power_supply/battery/temp
#         量纲因机型而异（0.1°C / 0.01°C / 0.001°C 都见过），
#         按"充电电池温度应落在 10~60°C"自动判定换算系数，统一成内部 0.001°C。
#   CPU ：find_vadc in_temp_*cpu_therm_input（原生 0.001°C，仅展示不参与控制）
#
# 策略：
#   force 模式：T < 46°C 满功率；46~51°C PID 稳在 49°C；>= 51°C 硬保护切系统温控
#   stock 模式：remove=0 + ctrl=0 双写，系统接管；仅硬保护遗留的 auto 标记可在 <44°C 自动回 force
#   传感器异常 / 节点写入失败：一律落保守态 remove=0 + ctrl=0，并按实读值出 state
#   手动(manual 标记) 与 自动(auto_stock 标记) 严格隔离
#
# 可覆盖路径（真机走默认值；离线 harness 用环境变量注入 mock）：
#   BATT_NODE CPU_NODE CTL RM B MODE_F AUTO_F MANUAL_F STATE_F LOG
#   PROC_ROOT SAMPLE SH_BIN TEST_SEQ TEST_TRACE
# ============================================================

MODDIR=${0%/*}

# ---- 可覆盖路径 ----
BATT_NODE=${BATT_NODE:-/sys/class/power_supply/battery/temp}
CPU_NODE=${CPU_NODE:-}
CTL=${CTL:-/sys/class/xm_power/charger/charger_thermal/wired_ctrl_limit}
RM=${RM:-/sys/class/xm_power/charger/charger_thermal/wired_thermal_remove}
B=${B:-/sys/class/power_supply/battery}
MODE_F=${MODE_F:-$MODDIR/mode}
AUTO_F=${AUTO_F:-$MODDIR/auto_stock}
MANUAL_F=${MANUAL_F:-$MODDIR/manual}
STATE_F=${STATE_F:-$MODDIR/state}
LOG=${LOG:-/data/adb/mi17u_charge_thermal.log}
PROC_ROOT=${PROC_ROOT:-/proc}
SAMPLE=${SAMPLE:-2}
TEST_SEQ=${TEST_SEQ:-}
TEST_TRACE=${TEST_TRACE:-}

# ---- PID 参数（温度统一 0.001°C；均可由环境变量覆盖，仅离线测试用）----
SP=${SP:-49000}        # 设定点 49.0°C
T_PID=${T_PID:-46000}  # 46.0°C 起 PID 介入
T_HARD=${T_HARD:-51000}   # 51.0°C 硬保护
T_RESUME=${T_RESUME:-44000} # 44.0°C 滞回恢复
KP=${KP:-4}            # P 增益：T 比 SP 每高 1°C -> 档位 +4
KI=${KI:-5}            # I 增益（约 40 秒积累 +1 档，消除稳态误差）
CTL_MAX=${CTL_MAX:-16} # 档位上限
T_MIN=${T_MIN:-10000}  # 10.0°C 量纲合理性下界
T_MAX=${T_MAX:-60000}  # 60.0°C 量纲合理性上界

# ---- 全局：本轮写入/回读状态 ----
W_ERR=""
READBACK=ok
EFF_VAL=""

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

# 内部 0.001°C -> 摄氏度字符串，如 49000 -> "49.0"
fmt_c() {
  fc_v=${1:-0}
  fc_i=$((fc_v / 1000))
  fc_d=$(((fc_v - fc_i * 1000) / 100))
  [ "$fc_d" -lt 0 ] && fc_d=$((-fc_d))
  printf '%s.%s' "$fc_i" "$fc_d"
}

add_err() {
  if [ -z "$W_ERR" ]; then W_ERR="$1"; else W_ERR="$W_ERR|$1"; fi
}

# ---- 写节点 + 回读：stdout = 实读值；rc 0=ok 1=写失败 2=回读不符 ----
write_node() {
  wn_node=$1
  wn_val=$2
  if ! echo "$wn_val" > "$wn_node" 2>/dev/null; then
    return 1
  fi
  wn_rb=$(cat "$wn_node" 2>/dev/null | tr -d ' \t\r\n')
  printf '%s' "$wn_rb"
  if [ -n "$wn_rb" ] && [ "$wn_rb" != "$wn_val" ]; then
    return 2
  fi
  return 0
}

# ---- 统一节点写入：设置 EFF_VAL（生效值）、W_ERR、READBACK ----
apply_write() {
  aw_node=$1
  aw_val=$2
  aw_lbl=$3
  aw_rb=$(write_node "$aw_node" "$aw_val")
  aw_rc=$?
  aw_eff="$aw_val"
  if [ "$aw_rc" -eq 1 ]; then
    aw_eff=""
    READBACK=fail
    add_err "${aw_lbl}写入失败(目标=$aw_val)"
    log "节点写入失败 node=$aw_node 目标=$aw_val"
  elif [ "$aw_rc" -eq 2 ]; then
    aw_eff="$aw_rb"
    READBACK=mismatch
    add_err "${aw_lbl}回读不符(目标=$aw_val 实读=$aw_rb)"
  elif [ -z "$aw_rb" ]; then
    READBACK=unavailable
    add_err "${aw_lbl}回读不可用(按写入值显示)"
  fi
  EFF_VAL="$aw_eff"
}

# ---- stock 语义：remove=0 + ctrl=0 双写、清积分 ----
apply_stock() {
  INTEGRAL=0
  CTRL_REQ=0
  REMOVE_REQ=0
  apply_write "$RM" 0 remove
  REMOVE=$EFF_VAL
  apply_write "$CTL" 0 ctrl
  CTRL=$EFF_VAL
}

# ---- state（WebUI 读）----
write_state() {
  {
    echo "batt_temp=$T"
    echo "cpu_temp=$CPU"
    echo "voltage_uv=$V"
    echo "current_ua=$I"
    echo "power_uw=$PWR"
    echo "status=$ST"
    echo "charge_type=$CT"
    echo "mode=$MODE_EFF"
    echo "mode_req=$MODE_REQ"
    echo "mode_eff=$MODE_EFF"
    echo "auto=$AUTO_NOW"
    echo "sensor=$SENSOR_TXT"
    echo "sensor_err=$SENSOR_ERR"
    echo "sensor_raw=$SENSOR_RAW"
    echo "temp_scale=$TEMP_SCALE"
    echo "ctrl_req=$CTRL_REQ"
    echo "remove_req=$REMOVE_REQ"
    echo "ctrl=$CTRL"
    echo "remove=$REMOVE"
    echo "readback=$READBACK"
    echo "write_err=$W_ERR"
    echo "sp=$SP"
    echo "integral=$INTEGRAL"
    echo "uptime=$(cut -d' ' -f1 "$PROC_ROOT/uptime" 2>/dev/null | cut -d. -f1)"
  } > "$STATE_F.tmp" 2>/dev/null && mv "$STATE_F.tmp" "$STATE_F" 2>/dev/null
}

trace() {
  [ -z "$TEST_TRACE" ] && return 0
  echo "round=$SEQ_N T=$T sensor=$SENSOR_TXT sensor_err=$SENSOR_ERR scale=$TEMP_SCALE mode_req=$MODE_REQ mode_eff=$MODE_EFF auto=$AUTO_NOW integral=$INTEGRAL ctrl_req=$CTRL_REQ remove_req=$REMOVE_REQ ctrl=$CTRL remove=$REMOVE readback=$READBACK write_err=$W_ERR" >> "$TEST_TRACE" 2>/dev/null
}

# ---- CPU 源：真机 find_vadc，测试可注入 ----
if [ -z "$CPU_NODE" ]; then
  CPU_NODE=$(find /sys/devices/platform/soc -name 'in_temp_*cpu_therm_input' 2>/dev/null | head -1)
fi

# ---- 防系统杀进程：最高 OOM 优先级 ----
echo -1000 > "$PROC_ROOT/self/oom_score_adj" 2>/dev/null

# ---- 电池温度读取：数值校验 + 量纲自动判定 ----
read_batt() {
  rb_rc=1
  rb_raw=$(cat "$BATT_NODE" 2>/dev/null)
  rb_rc=$?
  rb_raw=$(printf '%s' "$rb_raw" | tr -d ' \t\r\n')
  SENSOR_RAW="$rb_raw"
  SENSOR_OK=0
  SENSOR_ERR=""
  TEMP_SCALE=0
  T=0

  if [ "$rb_rc" -ne 0 ] || [ ! -r "$BATT_NODE" ]; then
    SENSOR_ERR="节点读取失败"
    return 1
  fi
  if [ -z "$rb_raw" ]; then
    SENSOR_ERR="读数为空"
    return 1
  fi
  case "$rb_raw" in
    *[!0-9-]* )
      SENSOR_ERR="非数字"
      return 1 ;;
  esac
  case "$rb_raw" in
    -* )
      SENSOR_ERR="负值"
      return 1 ;;
  esac
  if [ "${#rb_raw}" -gt 6 ] || [ "$rb_raw" -gt 100000 ]; then
    SENSOR_ERR="数值超范围"
    return 1
  fi

  # 候选换算系数按 1 / 10 / 100 / 1000 试算，取唯一落在 10~60°C 的
  for rb_scale in 1 10 100 1000; do
    rb_t=$((rb_raw * rb_scale))
    if [ "$rb_t" -ge "$T_MIN" ] && [ "$rb_t" -le "$T_MAX" ]; then
      T=$rb_t
      TEMP_SCALE=$rb_scale
      SENSOR_OK=1
      return 0
    fi
  done
  SENSOR_ERR="量纲不合理(原始=$rb_raw)"
  return 1
}

# ---- 离线序列注入（仅 TEST_SEQ 设置时启用；真机完全不进入）----
inject_seq() {
  SEQ_N=$((SEQ_N + 1))
  sq_line=$(sed -n "${SEQ_N}p" "$TEST_SEQ" 2>/dev/null)
  if [ -z "$sq_line" ]; then
    SEQ_END=1
    return 0
  fi
  sq_tok=${sq_line%%|*}
  sq_cmd=""
  case "$sq_line" in
    *\|*) sq_cmd=${sq_line#*|} ;;
  esac

  case "$sq_tok" in
    EMPTY)   rb_raw="";    SENSOR_RAW="";      SENSOR_ERR="读数为空";    SENSOR_OK=0; T=0; TEMP_SCALE=0 ;;
    NONNUM)  rb_raw="abc"; SENSOR_RAW="abc";   SENSOR_ERR="非数字";      SENSOR_OK=0; T=0; TEMP_SCALE=0 ;;
    NEG)     rb_raw="-12"; SENSOR_RAW="-12";   SENSOR_ERR="负值";        SENSOR_OK=0; T=0; TEMP_SCALE=0 ;;
    MISSING) rb_raw="";    SENSOR_RAW="<unreadable>"; SENSOR_ERR="节点读取失败"; SENSOR_OK=0; T=0; TEMP_SCALE=0 ;;
    *)
      rb_raw=$sq_tok
      SENSOR_RAW=$rb_raw
      SENSOR_ERR=""
      SENSOR_OK=0
      TEMP_SCALE=0
      T=0
      if [ "${#rb_raw}" -le 6 ]; then
        for rb_scale in 1 10 100 1000; do
          rb_t=$((rb_raw * rb_scale))
          if [ "$rb_t" -ge "$T_MIN" ] && [ "$rb_t" -le "$T_MAX" ]; then
            T=$rb_t; TEMP_SCALE=$rb_scale; SENSOR_OK=1; break
          fi
        done
      fi
      [ "$SENSOR_OK" -eq 0 ] && SENSOR_ERR="量纲不合理(原始=$rb_raw)"
      ;;
  esac

  # 模拟 WebUI：manual-* 写一次性标记；其余为直接写 mode
  case "$sq_cmd" in
    manual-force) echo force > "$MODE_F" 2>/dev/null; touch "$MANUAL_F" 2>/dev/null ;;
    manual-stock) echo stock > "$MODE_F" 2>/dev/null; touch "$MANUAL_F" 2>/dev/null ;;
    force)        echo force > "$MODE_F" 2>/dev/null ;;
    stock)        echo stock > "$MODE_F" 2>/dev/null ;;
  esac
}

# ---- 初始生效模式 ----
MODE_EFF=$(cat "$MODE_F" 2>/dev/null)
case "$MODE_EFF" in force|stock) ;; *) MODE_EFF=force ;; esac
MODE_REQ=$MODE_EFF
INTEGRAL=0
SEQ_N=0
SEQ_END=0

log "守护启动 pid=$$ 电池源=$BATT_NODE CPU源=$CPU_NODE 版本=v1.1.0"

# ============================================================
# 主循环
# ============================================================
while true; do
  echo -1000 > "$PROC_ROOT/self/oom_score_adj" 2>/dev/null

  W_ERR=""
  READBACK=ok
  CTRL_REQ=0
  REMOVE_REQ=0
  CTRL=""
  REMOVE=""

  # ---- 1. 温度 ----
  if [ -n "$TEST_SEQ" ]; then
    inject_seq
    [ "$SEQ_END" -eq 1 ] && break
  else
    read_batt
    [ "$SENSOR_OK" -eq 0 ] && log "传感器异常：${SENSOR_ERR} 原始=${SENSOR_RAW}"
  fi
  if [ "$SENSOR_OK" -eq 1 ]; then SENSOR_TXT=ok; else SENSOR_TXT=error; fi

  CPU=$(cat "$CPU_NODE" 2>/dev/null | tr -d ' \t\r\n')
  case "$CPU" in ''|*[!0-9]*) CPU=0 ;; esac

  # ---- 2. 充电数据 ----
  V=$(cat "$B/voltage_now" 2>/dev/null | tr -d ' \t\r\n'); case "$V" in ''|*[!0-9]*) V=0 ;; esac
  I=$(cat "$B/current_now" 2>/dev/null | tr -d ' \t\r\n'); case "$I" in ''|*[!0-9-]*) I=0 ;; esac
  ST=$(cat "$B/status" 2>/dev/null | tr -d ' \t\r\n')
  CT=$(cat "$B/charge_type" 2>/dev/null | tr -d ' \t\r\n')
  IA=${I#-}
  VM=$((V / 1000))
  IM=$((IA / 1000))
  PWR=$((VM * IM))

  # ---- 3. 模式解析：manual 与 auto 严格隔离 ----
  MODE_REQ=$(cat "$MODE_F" 2>/dev/null | tr -d ' \t\r\n')
  case "$MODE_REQ" in force|stock) ;; *) MODE_REQ=$MODE_EFF ;; esac

  IS_MANUAL=0
  if [ -f "$MANUAL_F" ]; then
    IS_MANUAL=1
    rm -f "$MANUAL_F" 2>/dev/null || add_err "manual标记清除失败"
    rm -f "$AUTO_F" 2>/dev/null || add_err "auto标记清除失败(手动)"
    if [ "$MODE_REQ" != "$MODE_EFF" ]; then
      log "手动切换模式 $MODE_EFF -> $MODE_REQ"
    fi
  fi
  MODE_EFF=$MODE_REQ
  if [ -f "$AUTO_F" ]; then AUTO_NOW=1; else AUTO_NOW=0; fi

  # ---- 4. 控制 ----
  if [ "$SENSOR_OK" -ne 1 ]; then
    # 4.1 传感器异常：保守态，不判硬保护、不判自动恢复、不动标记
    apply_stock
    log "传感器异常(${SENSOR_ERR}) 进入保守态 remove=0 ctrl=0"

  elif [ "$MODE_EFF" = "stock" ]; then
    # 4.2 stock：系统接管
    apply_stock
    if [ "$AUTO_NOW" -eq 1 ] && [ "$T" -lt "$T_RESUME" ]; then
      if rm -f "$AUTO_F" 2>/dev/null; then
        AUTO_NOW=0
      else
        add_err "auto标记清除失败(恢复)"
      fi
      if echo force > "$MODE_F" 2>/dev/null; then
        MODE_EFF=force
        MODE_REQ=force
      else
        add_err "mode写入失败(目标=force)"
        log "自动恢复写 mode 失败，保持 stock"
      fi
      log "电池温度 $(fmt_c "$T")°C 已降至 44°C 以下，自动恢复强制快充"
    fi

  elif [ "$T" -ge "$T_HARD" ]; then
    # 4.3 51°C 硬保护
    apply_stock
    if echo stock > "$MODE_F" 2>/dev/null; then
      MODE_EFF=stock
      MODE_REQ=stock
    else
      add_err "mode写入失败(目标=stock)"
    fi
    if touch "$AUTO_F" 2>/dev/null; then
      AUTO_NOW=1
    else
      add_err "auto标记创建失败"
    fi
    log "电池温度 $(fmt_c "$T")°C 达到 51°C 硬上限，切回系统温控"

  elif [ "$T" -lt "$T_PID" ]; then
    # 4.4 46°C 以下：满功率
    apply_write "$RM" 1 remove
    REMOVE=$EFF_VAL
    REMOVE_REQ=1
    apply_write "$CTL" 0 ctrl
    CTRL=$EFF_VAL
    CTRL_REQ=0
    INTEGRAL=0

  else
    # 4.5 PID：先定积分（抗饱和），再用最终积分算输出并限幅
    apply_write "$RM" 1 remove
    REMOVE=$EFF_VAL
    REMOVE_REQ=1

    err=$((T - SP))
    p=$((err * KP / 1000))
    ic=$((INTEGRAL + err))
    out_raw=$((p + ic * KI / 100000))

    # 饱和且误差继续推向饱和方向 -> 本轮积分回退，用上轮积分出输出
    if { [ "$out_raw" -gt "$CTL_MAX" ] && [ "$err" -gt 0 ]; } || \
       { [ "$out_raw" -lt 0 ] && [ "$err" -lt 0 ]; }; then
      :
    else
      INTEGRAL=$ic
    fi

    i=$((INTEGRAL * KI / 100000))
    out=$((p + i))
    [ "$out" -lt 0 ] && out=0
    [ "$out" -gt "$CTL_MAX" ] && out=$CTL_MAX

    apply_write "$CTL" "$out" ctrl
    CTRL=$EFF_VAL
    CTRL_REQ=$out
  fi

  write_state
  trace
  [ "$SAMPLE" -gt 0 ] && sleep "$SAMPLE"
done

exit 0
