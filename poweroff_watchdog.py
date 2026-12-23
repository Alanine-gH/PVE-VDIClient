#!/usr/bin/env python3
# poweroff_watchdog.py — thin-client poweroff watchdog (PVE-VDIClient)
# 设计 / Design:
#   VM 内无法直接掐断 SPICE 连接(SPICE 通道不经过客户机网卡), 故走反向通道:
#   VM 里 点我关机.sh 只写标记文件(/tmp/vdi-poweroff-request 或 C:\Users\Public\...),
#   本看门狗经 PVE API + qemu-guest-agent 轮询该标记; 发现标记, 或 remote-viewer
#   进程退出(kiosk 链接断开), 即弹出双语读秒窗口, 倒计时结束自动关机瘦客户机。
#   按ESC取消本次关机。全程 best-effort, agent 不可用时静默跳过轮询。
# The guest cannot sever the SPICE link itself (it bypasses the guest NIC), so the
# VM script only drops a flag file and this watchdog (on the thin client, which
# CAN reach the PVE API) polls it via the guest agent. ESC cancels the countdown.

import argparse
import configparser
import json
import subprocess
import sys
import time

import proxmoxer

POLL_INTERVAL = 3          # seconds between flag polls / 轮询间隔
COUNTDOWN_SECONDS = 10     # 读秒时长 / countdown length
MIN_SESSION_SECONDS = 60   # viewer 至少稳定运行这么久, 退出才触发关机(防启动期闪退误关机)
WIN_FLAG = 'C:\\Users\\Public\\vdi-poweroff-request'
LINUX_FLAG = '/tmp/vdi-poweroff-request'
VIEWER_PROC = 'remote-viewer'


def load_config(path):
	config = configparser.ConfigParser(delimiters='=')
	config.read(path, encoding='utf-8-sig')
	if 'Hosts.PVE' not in config:
		raise SystemExit('[watchdog] ini has no [Hosts.PVE] section: ' + path)
	sec = config['Hosts.PVE']
	hostpool = json.loads(sec['hostpool'])
	host, port = next(iter(hostpool.items()))
	return {
		'host': host,
		'port': int(port),
		'user': sec['user'],
		'backend': sec['auth_backend'],
		'token_name': sec['token_name'],
		'token_value': sec['token_value'],
		'verify_ssl': sec.getboolean('tls_verify', fallback=False),
		'auto_vmid': sec.getint('auto_vmid', fallback=None),
	}


def connect(cfg):
	return proxmoxer.ProxmoxAPI(
		cfg['host'], port=cfg['port'],
		user=f"{cfg['user']}@{cfg['backend']}",
		token_name=cfg['token_name'], token_value=cfg['token_value'],
		verify_ssl=cfg['verify_ssl'])


def agent_exec(qemu, is_win, script):
	# run one shell snippet in the guest, return stdout or '' (best effort)
	try:
		if is_win:
			r = qemu.agent('exec').post(command=json.dumps(['cmd', '/c', script]), arg=json.dumps([]))
		else:
			r = qemu.agent('exec').post(command=json.dumps(['sh', '-c', script]), arg=json.dumps([]))
	except Exception:
		return ''
	for _ in range(10):
		try:
			s = qemu.agent('exec-status').post(pid=r['pid'])
			if s.get('exited'):
				return s.get('out-data') or ''
		except Exception:
			return ''
		time.sleep(1)
	return ''


def poll_flag(qemu, is_win):
	if is_win:
		out = agent_exec(qemu, True, f'if exist "{WIN_FLAG}" echo YES')
	else:
		out = agent_exec(qemu, False, f'test -f {LINUX_FLAG} && echo YES')
	return 'YES' in out


def clear_flag(qemu, is_win):
	if is_win:
		agent_exec(qemu, True, f'if exist "{WIN_FLAG}" del /f /q "{WIN_FLAG}"')
	else:
		agent_exec(qemu, False, f'rm -f {LINUX_FLAG}')


def viewer_running():
	try:
		return subprocess.run(['pgrep', '-f', VIEWER_PROC],
							  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
	except Exception:
		return False


def countdown(reason_zh, reason_en):
	# bilingual cancellable countdown; returns True if it ran out (poweroff), False if cancelled
	import tkinter as tk
	remaining = {'n': COUNTDOWN_SECONDS, 'cancelled': False}
	root = tk.Tk()
	root.title('关机倒计时 Poweroff Countdown')
	root.geometry('460x220+60+60')
	root.configure(bg='#1e1e1e')
	root.attributes('-topmost', True)
	root.overrideredirect(True)
	frame = tk.Frame(root, bg='#1e1e1e', highlightbackground='#7EE787', highlightthickness=2)
	frame.pack(fill='both', expand=True, padx=2, pady=2)
	main_lbl = tk.Label(frame, text='', bg='#1e1e1e', fg='#E8E8E8',
						font=('DejaVu Sans', 16, 'bold'), justify='center')
	main_lbl.pack(expand=True)
	hint_lbl = tk.Label(frame, text='按 ESC 取消本次关机 / Press ESC to cancel',
						bg='#1e1e1e', fg='#7EE787', font=('DejaVu Sans', 11))
	hint_lbl.pack(pady=12)

	def render():
		main_lbl.config(text=f'{reason_zh}\n{reason_en}\n\n'
							 f'瘦客户机将在 {remaining["n"]} 秒后关机\n'
							 f'Thin client powers off in {remaining["n"]} s')

	def tick():
		if remaining['cancelled']:
			return
		render()
		root.lift()
		root.attributes('-topmost', True)
		if remaining['n'] <= 0:
			root.destroy()
			return
		remaining['n'] -= 1
		root.after(1000, tick)

	def on_esc(_event):
		remaining['cancelled'] = True
		root.destroy()

	root.bind('<Escape>', on_esc)
	root.focus_force()
	render()
	root.after(800, tick)
	root.mainloop()
	return not remaining['cancelled']


def main():
	parser = argparse.ArgumentParser(description='PVE-VDIClient thin-client poweroff watchdog')
	parser.add_argument('--config_location', required=True)
	args = parser.parse_args()
	cfg = load_config(args.config_location)
	print('[watchdog] started, auto_vmid =', cfg['auto_vmid'], flush=True)

	px = None
	viewer_since = None
	while True:
		qemu = None
		is_win = False
		if cfg['auto_vmid']:
			try:
				if px is None:
					px = connect(cfg)
				node = px.cluster.resources.get(type='vm')
				entry = next((v for v in node if v.get('vmid') == cfg['auto_vmid']), None)
				if entry is not None:
					qemu = px.nodes(entry['node']).qemu(str(cfg['auto_vmid']))
					try:
						osinfo = qemu.agent('get-osinfo').get() or {}
						is_win = 'windows' in str(osinfo.get('name') or '').lower()
					except Exception:
						qemu = None  # agent down this round, keep the watchdog alive
			except Exception:
				px = None
				qemu = None

		if qemu is not None and poll_flag(qemu, is_win):
			clear_flag(qemu, is_win)
			print('[watchdog] flag seen, countdown', flush=True)
			if countdown('收到虚拟机关机请求', 'Shutdown requested from the VM'):
				subprocess.run(['sudo', '/sbin/poweroff'])
				return
			print('[watchdog] countdown cancelled', flush=True)
			time.sleep(POLL_INTERVAL)
			continue

		running = viewer_running()
		now = time.time()
		if running:
			if viewer_since is None:
				viewer_since = now
		else:
			# 只有稳定运行 >= MIN_SESSION_SECONDS 的会话结束才关机, 启动期闪退忽略
			if viewer_since is not None:
				uptime = now - viewer_since
				viewer_since = None
				if uptime >= MIN_SESSION_SECONDS:
					print(f'[watchdog] viewer exited after {uptime:.0f}s, countdown', flush=True)
					if countdown('Kiosk 连接已断开', 'Kiosk session ended'):
						subprocess.run(['sudo', '/sbin/poweroff'])
						return
					print('[watchdog] countdown cancelled', flush=True)
				else:
					print(f'[watchdog] viewer exited after {uptime:.0f}s (< {MIN_SESSION_SECONDS}s), ignored', flush=True)
		time.sleep(POLL_INTERVAL)


if __name__ == '__main__':
	try:
		main()
	except KeyboardInterrupt:
		pass
	except SystemExit as e:
		print('[watchdog]', e, file=sys.stderr, flush=True)
