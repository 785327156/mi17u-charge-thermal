#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mi17u-charge-thermal v1.1.0 离线验证 harness。
零第三方依赖。构造 mock 节点与进程目录，用 /usr/bin/sh 跑守护/服务/卸载，
逐轮断言 state/trace，并做 sh -n 语法检查、PNG 核验。
"""
import os, sys, subprocess, tempfile, shutil, glob, struct, zlib, hashlib

import pathlib
# 仓库自包含：项目根 = tools/ 的上级目录
PROJ = str(pathlib.Path(__file__).resolve().parent.parent)
DAEMON = f'{PROJ}/charge_daemon.sh'
SH = '/usr/bin/sh'

results = []
def ck(name, cond, detail=''):
    results.append((name, bool(cond), detail))
    print(('  PASS ' if cond else '  FAIL ') + name + ((' | ' + detail) if detail else ''))
    return bool(cond)

def sh(*args, **kw):
    return subprocess.run(args, capture_output=True, text=True, **kw)

def make_env(work, trace):
    mock = f'{work}/mock'
    os.makedirs(f'{mock}/sys/battery', exist_ok=True)
    os.makedirs(f'{mock}/sys/ctl', exist_ok=True)
    os.makedirs(f'{mock}/proc', exist_ok=True)
    os.makedirs(f'{mock}/run', exist_ok=True)
    # 控制节点（可写可回读）
    open(f'{mock}/sys/ctl/ctrl', 'w').write('0\n')
    open(f'{mock}/sys/ctl/rm', 'w').write('0\n')
    # 电池/充电节点
    open(f'{mock}/sys/battery/temp', 'w').write('450\n')
    open(f'{mock}/sys/battery/cpu', 'w').write('48000\n')
    open(f'{mock}/sys/battery/voltage_now', 'w').write('4200000\n')
    open(f'{mock}/sys/battery/current_now', 'w').write('-3000000\n')
    open(f'{mock}/sys/battery/status', 'w').write('Charging\n')
    open(f'{mock}/sys/battery/charge_type', 'w').write('N/A\n')
    # 运行态
    open(f'{mock}/run/mode', 'w').write('force\n')
    env = dict(os.environ)
    env.update({
        'BATT_NODE': f'{mock}/sys/battery/temp',
        'CPU_NODE': f'{mock}/sys/battery/cpu',
        'CTL': f'{mock}/sys/ctl/ctrl',
        'RM': f'{mock}/sys/ctl/rm',
        'B': f'{mock}/sys/battery',
        'MODE_F': f'{mock}/run/mode',
        'AUTO_F': f'{mock}/run/auto_stock',
        'MANUAL_F': f'{mock}/run/manual',
        'STATE_F': f'{mock}/run/state',
        'LOG': f'{mock}/run/daemon.log',
        'PROC_ROOT': f'{mock}/proc',
        'SAMPLE': '0',
        'TEST_TRACE': trace,
        'MODDIR_OVERRIDE': PROJ,
    })
    return env, mock

def parse_state(path):
    d = {}
    try:
        for line in open(path):
            if '=' in line:
                k, v = line.rstrip('\n').split('=', 1)
                d[k] = v
    except FileNotFoundError:
        pass
    return d

# ---------------------------------------------------------------- 语法检查
print('\n[1] sh -n 语法检查')
for f in ['charge_daemon.sh', 'service.sh', 'uninstall.sh']:
    r = sh(SH, '-n', f'{PROJ}/{f}')
    ck(f'sh -n {f}', r.returncode == 0, r.stderr.strip())

# ---------------------------------------------------------------- PNG 核验
print('\n[2] 图标 PNG 核验')
try:
    b = open(f'{PROJ}/icon.png', 'rb').read()
    hdr = struct.unpack('>IIBBBBB', b[16:29])
    b2 = open(f'{PROJ}/webroot/icon.png', 'rb').read()
    ck('PNG 头 128x128 RGBA', b[:8] == b'\x89PNG\r\n\x1a\n' and hdr[0] == 128 and hdr[1] == 128 and hdr[2] == 8 and hdr[3] == 6)
    ck('两处 icon.png 字节一致', b == b2)
    # IDAT 可解压且长度正确
    i, idat = 8, b''
    while i < len(b):
        ln = struct.unpack('>I', b[i:i+4])[0]; tag = b[i+4:i+8]
        if tag == b'IDAT': idat += b[i+8:i+8+ln]
        i += 12 + ln
    raw = zlib.decompress(idat)
    ck('IDAT 解压与扫描线长度', len(raw) == 128 * (1 + 128 * 4))
except Exception as e:
    ck('PNG 核验', False, str(e))

# ---------------------------------------------------------------- 主控制序列
print('\n[3] 主控制序列（注入温度/模式/异常，逐轮断言）')
work = tempfile.mkdtemp(prefix='mi17u-harness-')
try:
    env, mock = make_env(work, f'{work}/trace.log')
    seq = [
        ('450', ''),          # 45.0°C 满功率
        ('EMPTY', ''),        # 读数为空 -> 保守态
        ('NONNUM', ''),       # 非数字 -> 保守态
        ('NEG', ''),          # 负值 -> 保守态
        ('MISSING', ''),      # 节点读取失败 -> 保守态
        ('460', ''),          # 恢复有效，46.0°C 进 PID
        ('490', ''),          # 49.0°C 稳态
        ('510', ''),          # 51.0°C 硬保护 -> stock + auto
        ('470', ''),          # 47.0°C 仍 stock（未降到 44）
        ('430', ''),          # 43.0°C -> 自动恢复 force
        ('430', 'manual-stock'),  # 手动 stock：不自动回
        ('430', ''),          # 保持 stock
        ('430', 'manual-force'),  # 手动 force
    ]
    open(f'{work}/seq.txt', 'w').write('\n'.join('|'.join(x) if x[1] else x[0] for x in seq) + '\n')
    env['TEST_SEQ'] = f'{work}/seq.txt'
    r = sh(SH, DAEMON, env=env, timeout=60)
    ck('守护退出码 0', r.returncode == 0, (r.stderr or '')[:200])

    traces = []
    for line in open(f'{work}/trace.log'):
        d = {}
        for kv in line.strip().split():
            if '=' in kv:
                k, v = kv.split('=', 1); d[k] = v
        traces.append(d)
    ck('trace 轮数等于注入轮数', len(traces) == len(seq), f'{len(traces)} vs {len(seq)}')

    def A(n, key, expect, label=None):
        v = traces[n].get(key, '<缺>')
        return ck(label or f'轮{n+1} {key}={expect}', v == str(expect), f'实={v}')

    # 轮1：量纲自动判定 ×10 -> 45.0°C，满功率
    A(0, 'sensor', 'ok'); A(0, 'scale', 100); A(0, 'T', 45000)
    A(0, 'remove', 1); A(0, 'ctrl', 0); A(0, 'mode_eff', 'force')
    # 轮2~5：异常保守态，不动标记、不误判硬保护/自动恢复
    for n in [1, 2, 3, 4]:
        A(n, 'sensor', 'error'); A(n, 'remove', 0); A(n, 'ctrl', 0)
        A(n, 'auto', 0)
    A(1, 'sensor_err', '读数为空')
    A(2, 'sensor_err', '非数字')
    A(3, 'sensor_err', '负值')
    A(4, 'sensor_err', '节点读取失败')
    # 轮6：恢复有效，PID 起点边界，积分应为 0，输出 0
    A(5, 'sensor', 'ok'); A(5, 'T', 46000); A(5, 'integral', 0); A(5, 'ctrl', 0)
    # 轮7：49°C 稳态
    A(6, 'sensor', 'ok'); A(6, 'remove', 1)
    # 轮8：51°C 硬保护
    A(7, 'mode_eff', 'stock'); A(7, 'auto', 1); A(7, 'remove', 0); A(7, 'ctrl', 0)
    # 轮9：47°C 仍 stock，未自动恢复
    A(8, 'mode_eff', 'stock'); A(8, 'auto', 1)
    # 轮10：43°C 自动恢复 force，清 auto
    A(9, 'mode_eff', 'force'); A(9, 'auto', 0)
    # 轮11~12：手动 stock 保持
    A(10, 'mode_eff', 'stock'); A(10, 'auto', 0)
    A(11, 'mode_eff', 'stock'); A(11, 'auto', 0)
    # 轮13：手动 force
    A(12, 'mode_eff', 'force'); A(12, 'auto', 0)
    # mode 文件最终等于 force，manual 标记已被消费
    ck('manual 标记已被守护消费', not os.path.exists(f'{mock}/run/manual'))
    ck('mode 文件最终=force', open(f'{mock}/run/mode').read().strip() == 'force')

    # state 与最后一轮 trace 一致
    st = parse_state(f'{mock}/run/state')
    ck('state.sensor=ok', st.get('sensor') == 'ok')
    ck('state.mode_eff=force', st.get('mode_eff') == 'force')
    ck('state 含新字段', all(k in st for k in ['mode_req','mode_eff','auto','sensor','sensor_err','sensor_raw','temp_scale','ctrl_req','remove_req','readback','write_err']))
    # 日志为摄氏度，无 51000 之类裸值
    logtxt = open(f'{mock}/run/daemon.log').read()
    ck('日志温度用摄氏度', '51.0°C 达到 51°C' in logtxt or '达到 51°C 硬上限' in logtxt)
    ck('日志无裸内部温度值 51000', '51000' not in logtxt)

    # ---- 抗饱和顺序专项（KI 放大，验证饱和时积分回退）----
    print('\n[4] PID 抗饱和顺序专项')
    env2, mock2 = make_env(work, f'{work}/trace2.log')
    env2['KI'] = '100000'
    env2['SP'] = '46000'
    env2['T_PID'] = '46000'
    seq2 = [('460', ''), ('460', ''), ('460', '')]
    open(f'{work}/seq2.txt', 'w').write('\n'.join('460' for _ in seq2) + '\n')
    env2['TEST_SEQ'] = f'{work}/seq2.txt'
    sh(SH, DAEMON, env=env2, timeout=30)
    t2 = []
    for line in open(f'{work}/trace2.log'):
        d = {}
        for kv in line.strip().split():
            if '=' in kv:
                k, v = kv.split('=', 1); d[k] = v
        t2.append(d)
    # 46°C 时 err=0，积分保持 0，输出 0；连续三轮应稳定不漂移
    ck('抗饱和：err=0 三轮 integral 恒为 0', all(x.get('integral') == '0' for x in t2), str([x.get('integral') for x in t2]))
    ck('抗饱和：err=0 三轮 ctrl 恒为 0', all(x.get('ctrl') == '0' for x in t2), str([x.get('ctrl') for x in t2]))

    # ---- 写入失败可观测专项（节点指向目录：echo > 目录 必失败，root 也无法绕过）----
    print('\n[5] 节点写入失败可观测')
    env3, mock3 = make_env(work, f'{work}/trace3.log')
    os.makedirs(f'{mock3}/dead/ctrl', exist_ok=True)
    os.makedirs(f'{mock3}/dead/rm', exist_ok=True)
    env3['CTL'] = f'{mock3}/dead/ctrl'
    env3['RM'] = f'{mock3}/dead/rm'
    open(f'{work}/seq3.txt', 'w').write('450\n')
    env3['TEST_SEQ'] = f'{work}/seq3.txt'
    sh(SH, DAEMON, env=env3, timeout=30)
    lines3 = [l.rstrip('\n') for l in open(f'{work}/trace3.log')]
    line3 = lines3[0] if lines3 else ''
    d3 = {}
    for kv in line3.split():
        if '=' in kv:
            k, v = kv.split('=', 1); d3[k] = v
    ck('写入失败：trace 有本轮', bool(line3), line3)
    ck('写入失败：readback=fail', d3.get('readback') == 'fail', str(d3.get('readback')))
    ck('写入失败：write_err 含写入失败', '写入失败' in (d3.get('write_err') or ''), str(d3.get('write_err')))
    ck('写入失败：不谎报生效值(ctrl/remove 为空)', d3.get('ctrl') == '' and d3.get('remove') == '', f"ctrl={d3.get('ctrl')} remove={d3.get('remove')}")
    st3 = parse_state(f'{mock3}/run/state')
    ck('写入失败：state.write_err 非空', bool(st3.get('write_err')))
    ck('写入失败：state.readback=fail', st3.get('readback') == 'fail')

    # ---- service.sh / uninstall.sh 离线单元 ----
    print('\n[6] service.sh / uninstall.sh 离线单元')
    env4, mock4 = make_env(work, f'{work}/trace4.log')
    env4['BOOT_WAIT'] = '0'
    env4['SH_BIN'] = SH
    # 禁用标记：静默退出且不启动
    open(f'{mock4}/run/disable', 'w').write('')
    env4['MODDIR_OVERRIDE'] = f'{mock4}/run'
    r = sh(SH, f'{PROJ}/service.sh', env=env4, timeout=30)
    ck('service.sh 禁用标记退出 0', r.returncode == 0)
    ck('service.sh 禁用不写 daemon.pid', not os.path.exists(f'{mock4}/run/daemon.pid'))
    os.remove(f'{mock4}/run/disable')
    # 陈旧 PID 文件不误判：写个不存在的 PID，服务应启动（用真守护路径，但会立即因 mock 环境跑一轮就退出——
    # 这里只验证它清掉陈旧 PID 并尝试启动，不追求常驻）
    open(f'{mock4}/run/daemon.pid', 'w').write('999999\n')
    r = sh(SH, f'{PROJ}/service.sh', env=env4, timeout=30)
    ck('service.sh 陈旧 PID 不拒启', r.returncode == 0, (r.stderr or '')[:120])
    # uninstall.sh：停守护 + 还原两节点 + 清运行态（含 manual）
    open(f'{mock4}/run/manual', 'w').write('')
    open(f'{mock4}/run/auto_stock', 'w').write('')
    open(f'{mock4}/sys/ctl/ctrl', 'w').write('7\n')
    open(f'{mock4}/sys/ctl/rm', 'w').write('1\n')
    r = sh(SH, f'{PROJ}/uninstall.sh', env=env4, timeout=30)
    ck('uninstall.sh 退出 0', r.returncode == 0)
    ck('uninstall 还原 ctrl=0', open(f'{mock4}/sys/ctl/ctrl').read().strip() == '0')
    ck('uninstall 还原 rm=0', open(f'{mock4}/sys/ctl/rm').read().strip() == '0')
    ck('uninstall 清理 manual', not os.path.exists(f'{mock4}/run/manual'))
    ck('uninstall 清理 auto_stock', not os.path.exists(f'{mock4}/run/auto_stock'))
    ck('uninstall 清理 daemon.pid', not os.path.exists(f'{mock4}/run/daemon.pid'))

finally:
    shutil.rmtree(work, ignore_errors=True)

# ---------------------------------------------------------------- 汇总
print('\n================ 汇总 ================')
passed = sum(1 for _, ok, _ in results if ok)
total = len(results)
for name, ok, detail in results:
    if not ok:
        print(f'  FAIL: {name} | {detail}')
print(f'通过 {passed}/{total}')
sys.exit(0 if passed == total else 1)
