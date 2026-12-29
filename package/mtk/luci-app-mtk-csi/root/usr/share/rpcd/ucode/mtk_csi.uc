'use strict';

import { readfile, popen, glob } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';

const DAEMON_BIN = '/usr/sbin/mtk-csi-daemon';
const STATE_PATH = '/tmp/mtk_csi_state.json';

function read_json_file(path) {
	let raw = readfile(path);
	if (!raw) return null;
	try {
		return json(raw);
	} catch (e) {
		return null;
	}
}

function get_managed_pid() {
	let conn = connect();
	if (!conn) return null;
	let res = conn.call('service', 'list', { name: 'mtk-csi' });
	conn.disconnect();
	if (!res || !res['mtk-csi'] || !res['mtk-csi'].instances)
		return null;
	for (let k, inst in res['mtk-csi'].instances) {
		if (inst && inst.running && inst.pid)
			return inst.pid;
	}
	return null;
}

function get_all_pids() {
	let p = popen('pidof ' + DAEMON_BIN, 'r');
	if (!p) return [];
	let out = p.read('all');
	p.close();
	if (!out) return [];
	let pids = [];
	for (let tok in split(trim(out), /[ \t\r\n]+/)) {
		if (match(tok, /^[0-9]+$/))
			push(pids, +tok);
	}
	return pids;
}

function get_service_state() {
	let mpid = get_managed_pid();
	let all = get_all_pids();
	let rogue = null;
	for (let pid in all) {
		if (mpid == null || pid != mpid) {
			rogue = pid;
			break;
		}
	}
	if (mpid != null)
		return { status: 'managed', pid: mpid, rogue_pid: rogue };
	if (rogue != null)
		return { status: 'unmanaged', pid: null, rogue_pid: rogue };
	return { status: 'stopped', pid: null, rogue_pid: null };
}

function has_csi_driver() {
	let files = glob('/sys/kernel/debug/ieee80211/phy*/mt76/csi_stats');
	return (files && length(files) > 0);
}

function parse_arp_and_leases() {
	let info = {};
	let arp = readfile('/proc/net/arp');
	if (arp) {
		for (let line in split(arp, '\n')) {
			let cols = split(trim(line), /[ \t]+/);
			if (length(cols) >= 4 && match(cols[3], /^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$/)) {
				let mac = lc(cols[3]);
				if (mac != '00:00:00:00:00:00')
					info[mac] = { ip: cols[0], host: '' };
			}
		}
	}
	let leases = readfile('/tmp/dhcp.leases');
	if (leases) {
		for (let line in split(leases, '\n')) {
			let cols = split(trim(line), /[ \t]+/);
			if (length(cols) >= 4 && match(cols[1], /^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$/)) {
				let mac = lc(cols[1]);
				if (!info[mac]) info[mac] = { ip: cols[2], host: '' };
				if (!info[mac].ip) info[mac].ip = cols[2];
				if (cols[3] && cols[3] != '*') info[mac].host = cols[3];
			}
		}
	}
	return info;
}

function scan_env() {
	let ifaces = [];
	let p = popen('iw dev', 'r');
	if (p) {
		let txt = p.read('all');
		p.close();
		let cur = null;
		for (let line in split(txt || '', '\n')) {
			let m = match(line, /^[ \t]+Interface[ \t]+([^ \t]+)/);
			if (m) {
				if (cur && cur.type == 'AP') push(ifaces, cur);
				cur = { name: m[1], type: '', ssid: '', channel: 0, freq: 0, width: '', band: '' };
				continue;
			}
			if (!cur) continue;
			let mt = match(line, /^[ \t]+type[ \t]+([^ \t]+)/);
			if (mt) cur.type = mt[1];
			let ms = match(line, /^[ \t]+ssid[ \t]+(.+)$/);
			if (ms) cur.ssid = trim(ms[1]);
			let mc = match(line, /^[ \t]+channel[ \t]+([0-9]+)[ \t]+\(([0-9]+)[ \t]+MHz\)(,[ \t]+width:[ \t]+([0-9]+[ \t]+MHz))?/);
			if (mc) {
				cur.channel = +mc[1];
				cur.freq = +mc[2];
				cur.width = mc[4] || '20 MHz';
				cur.band = (cur.freq >= 5000) ? '5GHz' : '2.4GHz';
			}
		}
		if (cur && cur.type == 'AP') push(ifaces, cur);
	}

	let netinfo = parse_arp_and_leases();
	let stations = [];
	for (let ifc in ifaces) {
		if (!match(ifc.name, /^[a-zA-Z0-9._-]+$/)) continue;
		let sp = popen('iw dev ' + ifc.name + ' station dump', 'r');
		if (!sp) continue;
		let stxt = sp.read('all');
		sp.close();
		let cur = null;
		for (let line in split(stxt || '', '\n')) {
			let ms = match(line, /^Station[ \t]+([0-9a-fA-F:]{17})[ \t]+/);
			if (ms) {
				if (cur) push(stations, cur);
				let mac = lc(ms[1]);
				let ni = netinfo[mac] || { ip: '', host: '' };
				cur = {
					mac: mac,
					iface: ifc.name,
					band: ifc.band,
					ip: ni.ip || '',
					host: ni.host || '',
					signal: 0
				};
				continue;
			}
			if (!cur) continue;
			let mr = match(line, /^[ \t]+signal:[ \t]+(-?[0-9]+)/);
			if (mr) cur.signal = +mr[1];
		}
		if (cur) push(stations, cur);
	}

	return {
		driver_supported: has_csi_driver(),
		ifaces: ifaces,
		stations: stations
	};
}

const methods = {
	get_status: {
		call: function() {
			let u = cursor();
			let enabled = (u.get('mtk_csi', 'main', 'enabled') == '1');
			let cfg_iface = u.get('mtk_csi', 'main', 'iface') || '';
			let svc = get_service_state();
			let state = read_json_file(STATE_PATH);
			return {
				driver_supported: has_csi_driver(),
				enabled: enabled,
				cfg_iface: cfg_iface,
				service: svc,
				data: state
			};
		}
	},

	get_env: {
		call: function() {
			return scan_env();
		}
	},

	toggle: {
		args: { enable: true },
		call: function(req) {
			let want = (req.args && req.args.enable) ? '1' : '0';
			let u = cursor();
			if (!u.get('mtk_csi', 'main'))
				u.set('mtk_csi', 'main', 'csi');

			let iface = u.get('mtk_csi', 'main', 'iface') || '';
			if (want == '1' && !iface) {
				let env = scan_env();
				for (let f in env.ifaces) {
					if (f.band == '5GHz') { iface = f.name; break; }
				}
				if (!iface && length(env.ifaces) > 0)
					iface = env.ifaces[0].name;
				if (!iface)
					return { ok: false, error: 'no_ap_iface' };
				u.set('mtk_csi', 'main', 'iface', iface);
			}

			u.set('mtk_csi', 'main', 'enabled', want);
			u.commit('mtk_csi');

			/* Stop gracefully first so daemon runs SIGTERM csi_disarm() and unlinks state */
			system(['/etc/init.d/mtk-csi', 'stop']);
			let leftover = get_all_pids();
			if (length(leftover) > 0) {
				system(['sleep', '1']);
				leftover = get_all_pids();
				for (let pid in leftover)
					system(['kill', '-9', '' + pid]);
			}
			if (want == '1')
				system(['/etc/init.d/mtk-csi', 'start']);

			return { ok: true, enabled: (want == '1'), iface: iface };
		}
	},

	calibrate: {
		call: function() {
			let svc = get_service_state();
			let pid = svc.pid || svc.rogue_pid;
			if (!pid)
				return { ok: false, error: 'not_running' };
			system(['kill', '-USR1', '' + pid]);
			return { ok: true, pid: pid };
		}
	}
};

return { 'luci.mtk_csi': methods };
