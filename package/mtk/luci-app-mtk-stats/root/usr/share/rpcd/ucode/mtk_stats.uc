'use strict';

import { open, readfile, lsdir, stat, readlink } from 'fs';
import { cursor } from 'uci';

function exists(path) {
	return stat(path) != null;
}

function read_trim(path) {
	let data = readfile(path);
	return data != null ? trim(data) : null;
}

function read_int(path, fallback) {
	let s = read_trim(path);
	if (s == null || s == '')
		return fallback;
	let v = int(s);
	return v != null ? v : fallback;
}

function detect_soc() {
	let raw = readfile('/proc/device-tree/compatible');
	let parts = raw ? filter(split(raw, '\0'), x => x != '') : [];
	let model = read_trim('/proc/device-tree/model') || '';
	let joined = lc(join(' ', parts) + ' ' + model);

	let soc_id = 'unknown';
	let soc_name = 'MediaTek Filogic';
	let netsys = 'NETSYS';
	let default_ppe_num = 2;
	let default_ppe_cap = 32768;

	if (index(joined, 'mt7988') >= 0) {
		soc_id = 'mt7988';
		soc_name = 'MediaTek MT7988';
		netsys = 'NETSYS v3';
		default_ppe_num = 3;
		default_ppe_cap = 32768;
	} else if (index(joined, 'mt7987') >= 0) {
		soc_id = 'mt7987';
		soc_name = 'MediaTek MT7987';
		netsys = 'NETSYS v3.1';
		default_ppe_num = 2;
		default_ppe_cap = 32768;
	} else if (index(joined, 'mt7986') >= 0) {
		soc_id = 'mt7986';
		soc_name = 'MediaTek MT7986';
		netsys = 'NETSYS v2';
		default_ppe_num = 2;
		default_ppe_cap = 32768;
	} else if (index(joined, 'mt7981') >= 0) {
		soc_id = 'mt7981';
		soc_name = 'MediaTek MT7981';
		netsys = 'NETSYS v2';
		default_ppe_num = 2;
		default_ppe_cap = 16384;
	}

	return {
		soc_id,
		soc_name,
		board: model || (length(parts) > 0 ? parts[0] : 'Unknown'),
		netsys,
		default_ppe_num,
		default_ppe_cap
	};
}

function detect_cpu_count() {
	let entries = lsdir('/sys/devices/system/cpu') || [];
	let count = 0;
	for (let name in entries) {
		if (match(name, /^cpu[0-9]+$/))
			count++;
	}
	return count > 0 ? count : 1;
}

function is_wed_attached(name) {
	let dir = '/sys/kernel/debug/' + name;
	for (let fname in [ 'txinfo', 'rxinfo' ]) {
		let f = open(dir + '/' + fname, 'r');
		if (!f)
			continue;
		let line;
		while ((line = f.read('line')) != null) {
			let m = match(line, /^WED_RING_(TX|RX_DATA)\([0-9]+\)[ \t]+CNT[ \t]+([0-9a-fA-F]+)/);
			if (m && hex(m[2]) > 0) {
				f.close();
				return true;
			}
		}
		f.close();
	}
	return false;
}

function detect_wed_list() {
	let entries = lsdir('/sys/kernel/debug') || [];
	let list = [];
	for (let name in entries) {
		if (match(name, /^wed[0-9]+$/) && is_wed_attached(name))
			push(list, name);
	}
	return sort(list);
}

function parse_pppq_status() {
	let path = '/sys/kernel/debug/mtketh/qdma_pppq';
	let f = open(path, 'r');
	if (!f)
		return null;

	let configured = 0;
	let active = 0;
	let line;
	while ((line = f.read('line')) != null) {
		let m = match(line, /^qdma_txq[0-9]+:[ \t]*([0-9]+)[ \t]+Mbps[ \t]+([0-9]+)[ \t]+refcnt/);
		if (m) {
			if (int(m[1]) > 0)
				configured++;
			if (int(m[2]) > 0)
				active++;
		}
	}
	f.close();

	let state = 'disabled';
	if (active > 0)
		state = 'active';
	else if (configured > 0)
		state = 'ready';

	return { state, configured, active };
}

function get_uptime_ms() {
	let s = read_trim('/proc/uptime');
	if (!s)
		return 0;
	let f = split(s, /[ \t]+/)[0];
	return int((+f) * 1000);
}

function get_offload_mode(wed_count) {
	let sw = false;
	let hw = false;

	let ctx = cursor();
	if (ctx) {
		ctx.foreach('firewall', 'defaults', (s) => {
			if (s.flow_offloading == '1')
				sw = true;
			if (s.flow_offloading_hw == '1')
				hw = true;
		});
	}

	let hw_mod = exists('/sys/module/nf_flow_table_hw') || exists('/sys/kernel/debug/mtk_ppe/bind');
	let br_nf = exists('/sys/module/br_netfilter') && (
		read_int('/proc/sys/net/bridge/bridge-nf-call-iptables', 0) == 1 ||
		read_int('/proc/sys/net/bridge/bridge-nf-call-ip6tables', 0) == 1
	);

	let mode = 'off';
	if (sw && hw && hw_mod)
		mode = 'hw';
	else if (sw)
		mode = 'sw';

	return {
		mode,
		sw_enabled: sw,
		hw_enabled: sw && hw && hw_mod,
		l2_bridge: sw && hw && hw_mod && br_nf,
		wed_count: wed_count || 0,
		npu_enabled: exists('/proc/npu/cpu-utilization')
	};
}

function parse_ppe_summary(soc) {
	let path = '/sys/kernel/debug/mtk_ppe/summary';
	let cap_from_summary = [];
	if (exists(path)) {
		let f = open(path, 'r');
		if (f) {
			let items = [];
			let line;
			while ((line = f.read('line')) != null) {
				let m = match(line, /ppe=([0-9]+)[ \t]+capacity=([0-9]+)[ \t]+bound=([0-9]+)[ \t]+ipv4=([0-9]+)[ \t]+ipv6=([0-9]+)[ \t]+tcp=([0-9]+)[ \t]+udp=([0-9]+)[ \t]+wdma=([0-9]+)/);
				if (m) {
					push(items, {
						index: int(m[1]),
						capacity: int(m[2]),
						bound: int(m[3]),
						ipv4: int(m[4]),
						ipv6: int(m[5]),
						tcp: int(m[6]),
						udp: int(m[7]),
						wdma: int(m[8])
					});
				} else {
					let mc = match(line, /ppe=([0-9]+)[ \t]+capacity=([0-9]+)/);
					if (mc)
						push(cap_from_summary, { index: int(mc[1]), capacity: int(mc[2]) });
				}
			}
			f.close();
			if (length(items) > 0)
				return { source: 'summary', items };
		}
	}

	/* Fallback: stream /sys/kernel/debug/mtk_ppe/bind (also handles legacy summary without tcp/udp) */
	let items = [];
	if (length(cap_from_summary) > 0) {
		for (let c in cap_from_summary) {
			push(items, {
				index: c.index,
				capacity: c.capacity,
				bound: 0,
				ipv4: 0,
				ipv6: 0,
				tcp: 0,
				udp: 0,
				wdma: 0
			});
		}
	} else {
		for (let i = 0; i < soc.default_ppe_num; i++) {
			push(items, {
				index: i,
				capacity: soc.default_ppe_cap,
				bound: 0,
				ipv4: 0,
				ipv6: 0,
				tcp: 0,
				udp: 0,
				wdma: 0
			});
		}
	}

	let bind_path = '/sys/kernel/debug/mtk_ppe/bind';
	let f = open(bind_path, 'r');
	if (!f)
		return { source: 'none', items };

	let line;
	while ((line = f.read('line')) != null) {
		if (trim(line) == '')
			continue;
		let mp = match(line, /ppe=([0-9]+)/);
		let idx = mp ? int(mp[1]) : 0;
		while (length(items) <= idx) {
			push(items, {
				index: length(items),
				capacity: soc.default_ppe_cap,
				bound: 0,
				ipv4: 0,
				ipv6: 0,
				tcp: 0,
				udp: 0,
				wdma: 0
			});
		}
		let it = items[idx];
		it.bound++;

		let is_bridge = (index(line, 'BRIDGE') >= 0);
		if (index(line, 'IPv6') >= 0 || index(line, '6RD') >= 0 || index(line, '464XLAT 64') >= 0)
			it.ipv6++;
		else if (!is_bridge)
			it.ipv4++;

		if (!is_bridge) {
			let mib1 = match(line, /ib1=([0-9a-fA-F]{8})/);
			if (mib1 && (hex(mib1[1]) & 0x40000000) != 0)
				it.udp++;
			else
				it.tcp++;
		}

		let mib2 = match(line, /ib2=([0-9a-fA-F]{8})/);
		if (mib2) {
			let ib2 = hex(mib2[1]);
			if ((ib2 & 0x80000) != 0)
				it.wdma++;
		}
	}
	f.close();

	return { source: 'bind', items };
}

function parse_gdm_ppe_map() {
	let map = {};
	let raw = readfile('/sys/kernel/debug/mtketh/gdm_ppe_cfg');
	if (!raw)
		return map;
	for (let line in split(raw, '\n')) {
		let m = match(line, /^[ \t]*([0-9]+)[ \t]+([0-9]+)[ \t]*$/);
		if (m)
			map[int(m[1])] = int(m[2]);
	}
	return map;
}

function read_netdev_stats(name) {
	let base = '/sys/class/net/' + name;
	let speed = read_int(base + '/speed', -1);
	return {
		ifindex: read_int(base + '/ifindex', 999),
		name,
		operstate: read_trim(base + '/operstate') || 'unknown',
		speed: speed > 0 ? speed : 0,
		duplex: read_trim(base + '/duplex') || '',
		rx_bytes: read_int(base + '/statistics/rx_bytes', 0),
		tx_bytes: read_int(base + '/statistics/tx_bytes', 0)
	};
}

function collect_interfaces(ppe_map) {
	let names = lsdir('/sys/class/net') || [];
	let gmac_list = [];
	let gmac_set = {};

	for (let name in names) {
		let base = '/sys/class/net/' + name;
		let drv_link = readlink(base + '/device/driver');
		if (!drv_link || !match(drv_link, /\/mtk_soc_eth$/))
			continue;

		gmac_set[name] = true;
		push(gmac_list, read_netdev_stats(name));
	}

	sort(gmac_list, (a, b) => a.ifindex - b.ifindex);

	let list = [];
	for (let i = 0; i < length(gmac_list); i++) {
		let item = gmac_list[i];
		push(list, {
			is_dsa: false,
			gmac: i,
			parent: null,
			ppe: ppe_map[i] != null ? ppe_map[i] : null,
			name: item.name,
			operstate: item.operstate,
			speed: item.speed,
			duplex: item.duplex,
			rx_bytes: item.rx_bytes,
			tx_bytes: item.tx_bytes
		});

		/* Discover physical DSA user ports attached to this GMAC conduit */
		let dsa_children = [];
		for (let cname in names) {
			if (gmac_set[cname])
				continue;
			let cbase = '/sys/class/net/' + cname;
			if (!exists(cbase + '/lower_' + item.name))
				continue;
			/* Exclude bridges/virtual devs; require readable non-empty phys_switch_id or dsa node */
			if (exists(cbase + '/bridge'))
				continue;
			let sw_id = read_trim(cbase + '/phys_switch_id');
			if (!exists(cbase + '/dsa') && (sw_id == null || sw_id == ''))
				continue;
			push(dsa_children, read_netdev_stats(cname));
		}

		sort(dsa_children, (a, b) => a.ifindex - b.ifindex);

		for (let j = 0; j < length(dsa_children); j++) {
			let ch = dsa_children[j];
			push(list, {
				is_dsa: true,
				gmac: i,
				parent: item.name,
				ppe: null,
				name: ch.name,
				operstate: ch.operstate,
				speed: ch.speed,
				duplex: ch.duplex,
				rx_bytes: ch.rx_bytes,
				tx_bytes: ch.tx_bytes
			});
		}
	}

	return list;
}

function collect_rss(cpu_count) {
	let totals = [];
	for (let i = 0; i < cpu_count; i++)
		push(totals, 0);

	let f = open('/proc/interrupts', 'r');
	if (!f)
		return totals;

	let line;
	while ((line = f.read('line')) != null) {
		if (!match(line, /(ethernet|mtk_eth|pdma|wed)/i))
			continue;
		let cols = split(trim(line), /[ \t]+/);
		if (length(cols) < cpu_count + 1)
			continue;
		for (let i = 0; i < cpu_count; i++) {
			let v = int(cols[i + 1]);
			if (v != null)
				totals[i] += v;
		}
	}
	f.close();
	return totals;
}

function parse_tx_full_cnt() {
	let s = read_trim('/sys/kernel/debug/mtketh/tx_full_cnt');
	if (!s)
		return null;
	let m = match(s, /([0-9]+)/);
	return m ? int(m[1]) : 0;
}

function collect_npu() {
	let util_raw = readfile('/proc/npu/cpu-utilization');
	if (util_raw == null)
		return null;

	let cores = [];
	for (let line in split(util_raw, '\n')) {
		let m = match(line, /(Core[0-9M]+)[ \t]*[:=][ \t]*([0-9]+)%?/i);
		if (m)
			push(cores, { name: m[1], pct: int(m[2]) });
	}

	let pd = { tops0: 'unknown', tops1: 'unknown' };
	let pd_raw = readfile('/sys/kernel/debug/pm_genpd/pm_genpd_summary');
	if (pd_raw) {
		for (let line in split(pd_raw, '\n')) {
			if (index(line, 'power_domain_tops0') >= 0) {
				let m = match(line, /power_domain_tops0[ \t]+([^ \t\r\n]+)/);
				if (m) pd.tops0 = m[1];
			} else if (index(line, 'power_domain_tops1') >= 0) {
				let m = match(line, /power_domain_tops1[ \t]+([^ \t\r\n]+)/);
				if (m) pd.tops1 = m[1];
			}
		}
	}

	let tunnels = 0;
	let tnl_raw = readfile('/proc/npu/tnl');
	if (tnl_raw) {
		for (let line in split(tnl_raw, '\n')) {
			if (match(line, /tnl_idx|tunnel/i) && !match(line, /^(index|id|---)/i))
				tunnels++;
		}
	}

	return {
		cores,
		power_domains: pd,
		tunnels
	};
}

function collect_wed_diagnostics(wed_list) {
	let results = [];
	for (let name in wed_list) {
		let dir = '/sys/kernel/debug/' + name;
		let cfg = readfile(dir + '/cfg') || '';
		let txinfo = readfile(dir + '/txinfo') || '';
		let rxinfo = readfile(dir + '/rxinfo') || '';
		let amsdu = readfile(dir + '/amsdu');

		let version = 'v2';
		let mrev = match(cfg, /WED_REV_ID[ \t]+([0-9a-fA-F]+)/);
		if (mrev && substr(mrev[1], 0, 1) == '3')
			version = 'v3';
		else if (mrev && substr(mrev[1], 0, 1) == '1')
			version = 'v1';

		let tx_mib = 0;
		let tx_qcnt = 0;
		let tx_cnt = 0;
		for (let line in split(txinfo, '\n')) {
			let m1 = match(line, /^WED_WDMA_RX_MIB\([0-9]+\)[ \t]+([0-9a-fA-F]+)/);
			if (m1) tx_mib += hex(m1[1]);
			let m2 = match(line, /^WED_RING_TX\([0-9]+\)[ \t]+CNT[ \t]+([0-9a-fA-F]+)/);
			if (m2) tx_cnt += hex(m2[1]);
			let m3 = match(line, /^WED_RING_TX\([0-9]+\)[ \t]+Qcnt[ \t]+([0-9a-fA-F]+)/);
			if (m3) tx_qcnt += hex(m3[1]);
		}

		let rx_mib = 0;
		let has_rx_q2n = false;
		let rx_wdma_tx = 0;
		let rx_qcnt = 0;
		let rx_cnt = 0;
		for (let line in split(rxinfo, '\n')) {
			let m1 = match(line, /^WED_RING_RX_DATA\([0-9]+\)[ \t]+CNT[ \t]+([0-9a-fA-F]+)/);
			if (m1) rx_cnt += hex(m1[1]);
			let m2 = match(line, /^WED_RING_RX_DATA\([0-9]+\)[ \t]+Qcnt[ \t]+([0-9a-fA-F]+)/);
			if (m2) rx_qcnt += hex(m2[1]);
			let m3 = match(line, /^WED_RTQM_Q2N_MIB[ \t]+([0-9a-fA-F]+)/);
			if (m3) {
				has_rx_q2n = true;
				rx_mib += hex(m3[1]);
			}
			let m4 = match(line, /^WED_WDMA_TX_MIB[ \t]+([0-9a-fA-F]+)/);
			if (m4) rx_wdma_tx += hex(m4[1]);
		}
		if (!has_rx_q2n)
			rx_mib = rx_wdma_tx;

		let amsdu_summary = '-';
		if (amsdu) {
			let lines = filter(split(amsdu, '\n'), l => trim(l) != '');
			if (length(lines) > 0)
				amsdu_summary = trim(lines[0]);
		}

		push(results, {
			name,
			version,
			tx_mib,
			rx_mib,
			tx_cnt,
			tx_qcnt,
			rx_cnt,
			rx_qcnt,
			amsdu: amsdu_summary
		});
	}
	return results;
}

function read_netdev_errors(name) {
	let base = '/sys/class/net/' + name;
	let stat = base + '/statistics/';
	return {
		ifindex: read_int(base + '/ifindex', 999),
		name,
		operstate: read_trim(base + '/operstate') || 'unknown',
		rx_packets: read_int(stat + 'rx_packets', 0),
		tx_packets: read_int(stat + 'tx_packets', 0),
		rx_errors: read_int(stat + 'rx_errors', 0),
		tx_errors: read_int(stat + 'tx_errors', 0),
		rx_dropped: read_int(stat + 'rx_dropped', 0),
		tx_dropped: read_int(stat + 'tx_dropped', 0),
		rx_crc_errors: read_int(stat + 'rx_crc_errors', 0),
		rx_fifo_errors: read_int(stat + 'rx_fifo_errors', 0),
		rx_length_errors: read_int(stat + 'rx_length_errors', 0),
		rx_frame_errors: read_int(stat + 'rx_frame_errors', 0),
		tx_aborted_errors: read_int(stat + 'tx_aborted_errors', 0),
		tx_fifo_errors: read_int(stat + 'tx_fifo_errors', 0),
		tx_carrier_errors: read_int(stat + 'tx_carrier_errors', 0)
	};
}

function collect_interface_errors() {
	let names = lsdir('/sys/class/net') || [];
	let gmac_list = [];
	let gmac_set = {};

	for (let name in names) {
		let base = '/sys/class/net/' + name;
		let drv_link = readlink(base + '/device/driver');
		if (!drv_link || !match(drv_link, /\/mtk_soc_eth$/))
			continue;

		gmac_set[name] = true;
		push(gmac_list, read_netdev_errors(name));
	}

	sort(gmac_list, (a, b) => a.ifindex - b.ifindex);

	let list = [];
	for (let i = 0; i < length(gmac_list); i++) {
		let item = gmac_list[i];
		push(list, {
			is_dsa: false,
			parent: null,
			name: item.name,
			operstate: item.operstate,
			rx_packets: item.rx_packets,
			tx_packets: item.tx_packets,
			rx_errors: item.rx_errors,
			tx_errors: item.tx_errors,
			rx_dropped: item.rx_dropped,
			tx_dropped: item.tx_dropped,
			rx_crc_errors: item.rx_crc_errors,
			rx_fifo_errors: item.rx_fifo_errors,
			rx_length_errors: item.rx_length_errors,
			rx_frame_errors: item.rx_frame_errors,
			tx_aborted_errors: item.tx_aborted_errors,
			tx_fifo_errors: item.tx_fifo_errors,
			tx_carrier_errors: item.tx_carrier_errors
		});

		let dsa_children = [];
		for (let cname in names) {
			if (gmac_set[cname])
				continue;
			let cbase = '/sys/class/net/' + cname;
			if (!exists(cbase + '/lower_' + item.name))
				continue;
			if (exists(cbase + '/bridge'))
				continue;
			let sw_id = read_trim(cbase + '/phys_switch_id');
			if (!exists(cbase + '/dsa') && (sw_id == null || sw_id == ''))
				continue;
			push(dsa_children, read_netdev_errors(cname));
		}

		sort(dsa_children, (a, b) => a.ifindex - b.ifindex);

		for (let j = 0; j < length(dsa_children); j++) {
			let ch = dsa_children[j];
			push(list, {
				is_dsa: true,
				parent: item.name,
				name: ch.name,
				operstate: ch.operstate,
				rx_packets: ch.rx_packets,
				tx_packets: ch.tx_packets,
				rx_errors: ch.rx_errors,
				tx_errors: ch.tx_errors,
				rx_dropped: ch.rx_dropped,
				tx_dropped: ch.tx_dropped,
				rx_crc_errors: ch.rx_crc_errors,
				rx_fifo_errors: ch.rx_fifo_errors,
				rx_length_errors: ch.rx_length_errors,
				rx_frame_errors: ch.rx_frame_errors,
				tx_aborted_errors: ch.tx_aborted_errors,
				tx_fifo_errors: ch.tx_fifo_errors,
				tx_carrier_errors: ch.tx_carrier_errors
			});
		}
	}

	return list;
}

function collect_hw_errors(wed_diag) {
	let errors = [];

	let tx_full = parse_tx_full_cnt();
	if (tx_full != null && tx_full > 0) {
		push(errors, {
			module: 'QDMA',
			target: 'Global',
			metric: 'TX Ring Full',
			value: tx_full
		});
	}

	for (let w in (wed_diag || [])) {
		if (w.tx_qcnt > 0) {
			push(errors, {
				module: 'WED',
				target: w.name,
				metric: 'TX Queue Backlog',
				value: w.tx_qcnt + ' / ' + w.tx_cnt
			});
		}
		if (w.rx_qcnt > 0) {
			push(errors, {
				module: 'WED',
				target: w.name,
				metric: 'RX Queue Backlog',
				value: w.rx_qcnt + ' / ' + w.rx_cnt
			});
		}
	}

	return errors;
}

function collect_reset_events() {
	let raw = readfile('/sys/kernel/debug/mtketh/reset_event');
	if (!raw)
		return [];

	let items = [];
	for (let line in split(raw, '\n')) {
		let m = match(line, /^[ \t]*([A-Za-z0-9 ]+)[ \t]*:[ \t]*([0-9]+)[ \t]*$/);
		if (m) {
			push(items, {
				event: trim(m[1]),
				count: int(m[2])
			});
		}
	}
	return items;
}

const CACHED_SOC = detect_soc();
const CACHED_CPU_COUNT = detect_cpu_count();
const CACHED_KERNEL = read_trim('/proc/sys/kernel/osrelease') || 'unknown';
const CACHED_GDM_PPE_MAP = parse_gdm_ppe_map();

const methods = {
	get_caps: {
		call: function() {
			let wed_list = detect_wed_list();
			return {
				soc_id: CACHED_SOC.soc_id,
				soc_name: CACHED_SOC.soc_name,
				board: CACHED_SOC.board,
				netsys: CACHED_SOC.netsys,
				kernel: CACHED_KERNEL,
				cpu_count: CACHED_CPU_COUNT,
				has_ppe_summary: exists('/sys/kernel/debug/mtk_ppe/summary'),
				has_ppe_bind: exists('/sys/kernel/debug/mtk_ppe/bind'),
				wed_list,
				has_pppq: exists('/sys/kernel/debug/mtketh/qdma_pppq'),
				has_hw_lro: exists('/sys/kernel/debug/mtketh/hw_lro_stats'),
				has_xlat464: exists('/sys/kernel/debug/mtk_ppe/464xlat'),
				has_xfi: exists('/sys/kernel/debug/mtketh/xfi_cnt'),
				has_esw: exists('/sys/kernel/debug/mtketh/esw_cnt'),
				has_npu: exists('/proc/npu/cpu-utilization')
			};
		}
	},

	get_overview: {
		call: function() {
			let wed_list = detect_wed_list();
			let ppe = parse_ppe_summary(CACHED_SOC);

			let pppq_status = parse_pppq_status();

			let hwlro_status = exists('/sys/kernel/debug/mtketh/hw_lro_stats') ? 'available' : null;

			let xlat464_status = null;
			if (exists('/sys/kernel/debug/mtk_ppe/464xlat')) {
				let raw = lc(read_trim('/sys/kernel/debug/mtk_ppe/464xlat') || '');
				xlat464_status = (index(raw, 'enabled') >= 0 && index(raw, 'disabled') < 0) ? 'enabled' : 'disabled';
			}

			return {
				uptime_ms: get_uptime_ms(),
				offload: get_offload_mode(length(wed_list)),
				conntrack: {
					count: read_int('/proc/sys/net/netfilter/nf_conntrack_count', 0),
					max: read_int('/proc/sys/net/netfilter/nf_conntrack_max', 0)
				},
				ppe,
				wed: length(wed_list) > 0 ? collect_wed_diagnostics(wed_list) : [],
				interfaces: collect_interfaces(CACHED_GDM_PPE_MAP),
				subsystems: {
					wed_count: length(wed_list),
					pppq: pppq_status,
					hw_lro: hwlro_status,
					xlat464: xlat464_status,
					tx_full_cnt: parse_tx_full_cnt()
				},
				rss: collect_rss(CACHED_CPU_COUNT),
				npu: collect_npu()
			};
		}
	},

	get_diagnostics: {
		call: function() {
			let wed_list = detect_wed_list();
			let wed = collect_wed_diagnostics(wed_list);
			let reset_events = collect_reset_events();
			if (length(wed) > 0) {
				let wed_tx_q = 0;
				let wed_rx_q = 0;
				for (let w in wed) {
					wed_tx_q += w.tx_qcnt;
					wed_rx_q += w.rx_qcnt;
				}
				push(reset_events, { event: 'WED TX Backlog', count: wed_tx_q });
				push(reset_events, { event: 'WED RX Backlog', count: wed_rx_q });
			}
			return {
				wed,
				errors: collect_hw_errors(wed),
				interface_errors: collect_interface_errors(),
				reset_events
			};
		}
	},

	get_settings: {
		call: function() {
			let br_path = '/sys/kernel/debug/mtk_ppe/bind_rate';
			let supported = exists(br_path);
			return {
				soc_id: CACHED_SOC.soc_id,
				cpu_count: CACHED_CPU_COUNT,
				ppe_bind_rate_supported: supported,
				ppe_bind_rate_live: supported ? read_int(br_path, null) : null
			};
		}
	}
};

return { 'luci.mtk_stats': methods };
