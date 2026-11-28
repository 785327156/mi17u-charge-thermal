#!/bin/sh
# build.sh — 打包 KSU 模块 zip（v1.1.0）
# 依赖：python3（标准库 zipfile），不依赖 zip/unzip/aapt/apktool/java
# 路径来源：加载 ../../tools/paths.sh 后用 PROJ_OUT 取产物目录，不硬编码 /sdcard/Download
set -e

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# 仓库自包含：优先用项目内 tools/；若从旧布局调用则回退到同级 tools/
if [ -d "$SCRIPT_DIR/tools" ]; then
  TOOLS_DIR="$SCRIPT_DIR/tools"
else
  TOOLS_DIR=$(cd "$SCRIPT_DIR/../tools" && pwd)
fi
. "$TOOLS_DIR/paths.sh"

APP_NAME="充电温控PID"
OUTDIR=$(PROJ_OUT "$APP_NAME")
PKG_DIR="$OUTDIR/安装包"
DOC_DIR="$OUTDIR/文档"
DATA_DIR="$OUTDIR/分析数据"
DEP_DIR="$(dirname "$OUTDIR")/工具与归档/编译依赖"
HIS_DIR="$(dirname "$OUTDIR")/工具与归档/历史归档"

mkdir -p "$PKG_DIR" "$DOC_DIR" "$DATA_DIR" "$DEP_DIR" "$HIS_DIR"

TS=$(date '+%Y%m%d-%H%M%S')
API="all"
PKG="$PKG_DIR/mi17u_charge_thermal_v1.1.0_${TS}_${API}.zip"

# 图标由离线脚本生成（若不存在则重建）
[ -f "$SCRIPT_DIR/icon.png" ] || python3 "$TOOLS_DIR/make_icon.py" "$SCRIPT_DIR/icon.png"
cp -f "$SCRIPT_DIR/icon.png" "$SCRIPT_DIR/webroot/icon.png"

python3 - "$SCRIPT_DIR" "$PKG" <<'PY'
import sys, os, zipfile, time
src, pkg = sys.argv[1], sys.argv[2]
# 条目：(zip 内路径, 本地相对路径, 权限)
entries = [
    ('module.prop',          'module.prop',          0o644),
    ('charge_daemon.sh',     'charge_daemon.sh',     0o755),
    ('service.sh',           'service.sh',           0o755),
    ('uninstall.sh',         'uninstall.sh',         0o755),
    ('icon.png',             'icon.png',             0o644),
    ('webroot/index.html',   'webroot/index.html',   0o644),
    ('webroot/config.json',  'webroot/config.json',  0o644),
    ('webroot/icon.png',     'webroot/icon.png',     0o644),
]
with zipfile.ZipFile(pkg, 'w', zipfile.ZIP_DEFLATED) as z:
    for arc, rel, mode in entries:
        p = os.path.join(src, rel)
        zi = zipfile.ZipInfo(arc, date_time=time.localtime()[:6])
        zi.external_attr = (0o100000 | mode) << 16
        zi.compress_type = zipfile.ZIP_DEFLATED
        with open(p, 'rb') as f:
            z.writestr(zi, f.read())
print(f'打包完成: {pkg}')
for arc, rel, mode in entries:
    print(f'  {oct(mode)} {arc}')
PY

# 归档编译依赖（仓库内 tools/ 三件套）
cp -f "$TOOLS_DIR/make_icon.py" "$DEP_DIR/make_icon.py"
cp -f "$TOOLS_DIR/harness.py" "$DEP_DIR/harness.py"
cp -f "$TOOLS_DIR/paths.sh" "$DEP_DIR/paths.sh"

echo "PKG=$PKG"
echo "OUTDIR=$OUTDIR"
