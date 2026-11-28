#!/bin/sh
# 产物路径唯一来源；与编译工具同级（tools/）。
# 用法：. tools/paths.sh ; OUTDIR=$(PROJ_OUT 应用名)
# 只改这里即可调整 DSH-Go 根路径，项目脚本不硬编码 /sdcard/Download。
DSH_GO_ROOT="${DSH_GO_ROOT:-/sdcard/Download/DSH-Go}"

PROJ_OUT() {
  _app="$1"
  if [ -z "$_app" ]; then
    echo "PROJ_OUT 需要中文应用名" >&2
    return 1
  fi
  printf '%s/%s' "$DSH_GO_ROOT" "$_app"
}
