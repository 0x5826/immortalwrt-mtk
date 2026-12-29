'use strict';
'require view';
'require rpc';
'require poll';
'require dom';

var callGetCaps = rpc.declare({
	object: 'luci.mtk_stats',
	method: 'get_caps'
});

var callGetOverview = rpc.declare({
	object: 'luci.mtk_stats',
	method: 'get_overview'
});

function ensureStylesheet() {
	if (document.getElementById('mtk-stats-css'))
		return;
	var link = document.createElement('link');
	link.id = 'mtk-stats-css';
	link.rel = 'stylesheet';
	link.href = L.resource('mtk_stats/style.css');
	document.head.appendChild(link);
}

function formatBytes(bytes) {
	var v = Number(bytes) || 0;
	var units = ['B', 'KB', 'MB', 'GB', 'TB'];
	var i = 0;
	while (v >= 1024 && i < units.length - 1) {
		v /= 1024;
		i++;
	}
	return (i === 0 ? v.toFixed(0) : v.toFixed(2)) + ' ' + units[i];
}

function formatRate(bytesDelta, msDelta) {
	if (msDelta <= 0 || bytesDelta < 0)
		return '-';
	var bps = (bytesDelta * 8 * 1000) / msDelta;
	if (bps >= 1e9)
		return (bps / 1e9).toFixed(2) + ' Gbps';
	if (bps >= 1e6)
		return (bps / 1e6).toFixed(2) + ' Mbps';
	if (bps >= 1e3)
		return (bps / 1e3).toFixed(1) + ' Kbps';
	return bps.toFixed(0) + ' bps';
}

function formatPps(pktsDelta, msDelta) {
	if (msDelta <= 0 || pktsDelta < 0)
		return '-';
	var pps = (pktsDelta * 1000) / msDelta;
	if (pps >= 1e6)
		return (pps / 1e6).toFixed(2) + ' Mpps';
	if (pps >= 1e3)
		return (pps / 1e3).toFixed(1) + ' kpps';
	return pps.toFixed(0) + ' pps';
}

function formatPackets(pkts) {
	var v = Number(pkts) || 0;
	if (v >= 1e9)
		return (v / 1e9).toFixed(2) + 'G';
	if (v >= 1e6)
		return (v / 1e6).toFixed(2) + 'M';
	if (v >= 1e3)
		return (v / 1e3).toFixed(1) + 'K';
	return String(Math.round(v));
}

function formatPct(num, den) {
	if (!den || den <= 0)
		return '0.0%';
	var pct = (num * 100) / den;
	if (pct > 100) pct = 100;
	return pct.toFixed(pct < 1 ? 2 : 1) + '%';
}

function setProgress(barObj, pct) {
	var clamped = Math.max(0, Math.min(100, Number(pct) || 0));
	barObj.track.title = clamped.toFixed(1) + '%';
	barObj.fill.style.width = clamped.toFixed(2) + '%';
}

function createProgress(green) {
	var fill = E('div', {
		'class': 'mtk-bar-fill' + (green ? ' mtk-bar-fill-green' : ''),
		'style': 'width:0%'
	});
	var track = E('div', { 'class': 'mtk-bar-track' }, [ fill ]);
	return { track: track, fill: fill };
}

function setBadge(el, text, variant) {
	var cls = 'mtk-badge' + (variant ? (' mtk-badge-' + variant) : '');
	if (el.className !== cls)
		el.className = cls;
	if (el.textContent !== text)
		el.textContent = text;
}

function makeBadge(text, variant) {
	var el = E('span', {});
	setBadge(el, text, variant);
	return el;
}

function updateLinkBadge(el, iface) {
	if (iface.operstate === 'down') {
		setBadge(el, _('Disconnected'), 'muted');
		return;
	}
	if (iface.speed > 0) {
		var dup = iface.duplex === 'full' ? _('Full Duplex') : (iface.duplex === 'half' ? _('Half Duplex') : '');
		setBadge(el, iface.speed + 'M' + (dup ? ' ' + dup : ''), 'ok');
		return;
	}
	if (iface.operstate === 'up' || iface.operstate === 'unknown') {
		setBadge(el, _('Connected'), 'ok');
		return;
	}
	setBadge(el, _('Disconnected'), 'muted');
}

function getLayoutKey(data) {
	var ppeLen = (data.ppe && Array.isArray(data.ppe.items)) ? data.ppe.items.length : 0;
	var wedNames = Array.isArray(data.wed) ? data.wed.map(function(x) { return x.name; }).join(',') : '';
	var ifNames = Array.isArray(data.interfaces) ? data.interfaces.map(function(x) { return x.name; }).join(',') : '';
	var rssLen = Array.isArray(data.rss) ? data.rss.length : 0;
	var hasNpu = data.npu ? '1' : '0';
	return ppeLen + '|' + wedNames + '|' + ifNames + '|' + rssLen + '|' + hasNpu;
}

return view.extend({
	prevSnapshot: null,
	caps: null,
	refs: null,
	layoutKey: null,

	load: function() {
		ensureStylesheet();
		return Promise.all([
			callGetCaps(),
			callGetOverview()
		]);
	},

	buildSkeleton: function(caps, data) {
		var refs = {
			ppeRows: {},
			wedRows: {},
			ifRows: {},
			rssRows: []
		};
		var sections = [];

		/* Platform & Engine Card (3x2 aligned grid) */
		refs.engFlowBadge = makeBadge('-', 'muted');
		refs.engL2Badge = makeBadge('-', 'muted');
		refs.engWedBadge = makeBadge('-', 'muted');

		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('Platform and Offload Engine')),
			E('div', { 'class': 'mtk-kv-grid' }, [
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('SoC Model')),
					E('span', { 'class': 'mtk-kv-val' }, caps.soc_name || '-')
				]),
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('Hardware Architecture')),
					E('span', { 'class': 'mtk-kv-val' }, caps.netsys || '-')
				]),
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('Kernel Version')),
					E('span', { 'class': 'mtk-kv-val mtk-mono' }, caps.kernel || '-')
				])
			]),
			E('hr', { 'class': 'mtk-divider' }),
			E('div', { 'class': 'mtk-kv-grid' }, [
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('Flow Offload')),
					E('span', { 'class': 'mtk-kv-val' }, [ refs.engFlowBadge ])
				]),
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('L2 Bridge Offload')),
					E('span', { 'class': 'mtk-kv-val' }, [ refs.engL2Badge ])
				]),
				E('div', { 'class': 'mtk-kv-item' }, [
					E('span', { 'class': 'mtk-kv-label' }, _('WED Wireless Offload')),
					E('span', { 'class': 'mtk-kv-val' }, [ refs.engWedBadge ])
				])
			])
		]));

		/* KPI Grid */
		refs.ctCount = E('span', {}, '0');
		refs.ctMax = E('span', { 'class': 'mtk-kpi-sub' }, '/ 0');
		refs.ctBar = createProgress(false);

		refs.boundCount = E('span', {}, '0');
		refs.capTotal = E('span', { 'class': 'mtk-kpi-sub' }, '/ 0');
		refs.ppeBar = createProgress(false);

		refs.offloadRatio = E('div', { 'class': 'mtk-kpi-value' }, '0.0%');
		refs.offloadBar = createProgress(true);

		sections.push(E('div', { 'class': 'mtk-kpi-grid' }, [
			E('div', { 'class': 'mtk-kpi' }, [
				E('div', { 'class': 'mtk-kpi-label' }, _('Active Connections')),
				E('div', { 'class': 'mtk-kpi-value' }, [ refs.ctCount, refs.ctMax ]),
				refs.ctBar.track
			]),
			E('div', { 'class': 'mtk-kpi' }, [
				E('div', { 'class': 'mtk-kpi-label' }, _('Hardware Bound Flows')),
				E('div', { 'class': 'mtk-kpi-value' }, [ refs.boundCount, refs.capTotal ]),
				refs.ppeBar.track
			]),
			E('div', { 'class': 'mtk-kpi mtk-kpi-green' }, [
				E('div', { 'class': 'mtk-kpi-label' }, _('Hardware Offload Ratio')),
				refs.offloadRatio,
				refs.offloadBar.track
			])
		]));

		/* PPE Table */
		var ppeItems = (data.ppe && Array.isArray(data.ppe.items)) ? data.ppe.items : [];
		var ppeRows = [
			E('div', { 'class': 'tr table-titles' }, [
				E('div', { 'class': 'th', 'style': 'width:12%' }, _('PPE Instance')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:11%' }, _('Bound Flows')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:11%' }, _('Capacity')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:10%' }, _('Utilization')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:10%' }, 'IPv4'),
				E('div', { 'class': 'th mtk-num', 'style': 'width:10%' }, 'IPv6'),
				E('div', { 'class': 'th mtk-num', 'style': 'width:10%' }, 'TCP'),
				E('div', { 'class': 'th mtk-num', 'style': 'width:10%' }, 'UDP'),
				E('div', { 'class': 'th mtk-num', 'style': 'width:16%' }, _('Wireless WDMA'))
			])
		];
		for (var p = 0; p < ppeItems.length; p++) {
			var idx = ppeItems[p].index;
			var rowRef = {
				bound: E('div', { 'class': 'td mtk-num mtk-rate' }, '0'),
				capacity: E('div', { 'class': 'td mtk-num' }, '0'),
				util: E('div', { 'class': 'td mtk-num' }, '0.0%'),
				ipv4: E('div', { 'class': 'td mtk-num' }, '0'),
				ipv6: E('div', { 'class': 'td mtk-num' }, '0'),
				tcp: E('div', { 'class': 'td mtk-num' }, '0'),
				udp: E('div', { 'class': 'td mtk-num' }, '0'),
				wdma: E('div', { 'class': 'td mtk-num' }, '0')
			};
			refs.ppeRows[idx] = rowRef;
			ppeRows.push(E('div', { 'class': 'tr' }, [
				E('div', { 'class': 'td' }, makeBadge('PPE' + idx, 'info')),
				rowRef.bound,
				rowRef.capacity,
				rowRef.util,
				rowRef.ipv4,
				rowRef.ipv6,
				rowRef.tcp,
				rowRef.udp,
				rowRef.wdma
			]));
		}
		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('PPE Hardware Flow Table')),
			E('div', { 'class': 'mtk-table-scroll' }, [
				E('div', { 'class': 'table mtk-table mtk-table-fixed' }, ppeRows)
			])
		]));

		/* WED Wireless Offload (only rendered when WED instances are attached) */
		var wedItems = Array.isArray(data.wed) ? data.wed : [];
		if (wedItems.length > 0) {
			var wedRows = [
				E('div', { 'class': 'tr table-titles' }, [
					E('div', { 'class': 'th', 'style': 'width:14%' }, _('Instance')),
					E('div', { 'class': 'th', 'style': 'width:12%' }, _('Version')),
					E('div', { 'class': 'th mtk-num', 'style': 'width:18%' }, _('TX Offload Rate')),
					E('div', { 'class': 'th mtk-num', 'style': 'width:18%' }, _('RX Offload Rate')),
					E('div', { 'class': 'th mtk-num', 'style': 'width:24%' }, _('Total TX / RX Packets')),
					E('div', { 'class': 'th', 'style': 'width:14%' }, 'AMSDU')
				])
			];
			for (var wi = 0; wi < wedItems.length; wi++) {
				var w = wedItems[wi];
				var wRef = {
					version: E('div', { 'class': 'td mtk-mono' }, w.version || '-'),
					txRate: E('div', { 'class': 'td mtk-num mtk-rate' }, '-'),
					rxRate: E('div', { 'class': 'td mtk-num mtk-rate' }, '-'),
					total: E('div', { 'class': 'td mtk-num mtk-rate' }, '0 / 0'),
					amsdu: E('div', { 'class': 'td' }, '-')
				};
				refs.wedRows[w.name] = wRef;
				wedRows.push(E('div', { 'class': 'tr' }, [
					E('div', { 'class': 'td' }, makeBadge(w.name, 'info')),
					wRef.version,
					wRef.txRate,
					wRef.rxRate,
					wRef.total,
					wRef.amsdu
				]));
			}
			sections.push(E('div', { 'class': 'mtk-card' }, [
				E('div', { 'class': 'mtk-card-title' }, _('WED Wireless Offload')),
				E('div', { 'class': 'mtk-table-scroll' }, [
					E('div', { 'class': 'table mtk-table mtk-table-fixed' }, wedRows)
				])
			]));
		}

		/* GMAC Physical Port Throughput */
		var ifaces = Array.isArray(data.interfaces) ? data.interfaces : [];
		var ifRows = [
			E('div', { 'class': 'tr table-titles' }, [
				E('div', { 'class': 'th', 'style': 'width:17%' }, _('GMAC Port')),
				E('div', { 'class': 'th', 'style': 'width:13%' }, _('Physical Interface')),
				E('div', { 'class': 'th', 'style': 'width:18%' }, _('Link Status')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:15%' }, _('RX Rate')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:15%' }, _('TX Rate')),
				E('div', { 'class': 'th mtk-num', 'style': 'width:22%' }, _('Total RX / TX'))
			])
		];
		for (var m = 0; m < ifaces.length; m++) {
			var inf = ifaces[m];
			var portCell;
			if (inf.is_dsa) {
				portCell = E('span', { 'class': 'mtk-dsa-indent' }, [
					E('span', { 'class': 'mtk-dsa-branch' }, '└─'),
					makeBadge('DSA', '')
				]);
			} else {
				var gmacNodes = [makeBadge('GMAC' + inf.gmac, 'info')];
				if (inf.ppe !== null && inf.ppe !== undefined)
					gmacNodes.push(E('span', { 'class': 'mtk-mono', 'style': 'margin-left:6px;' }, 'PPE' + inf.ppe));
				portCell = gmacNodes;
			}

			var ifRef = {
				linkBadge: makeBadge('-', 'muted'),
				rxRate: E('div', { 'class': 'td mtk-num mtk-rate' }, '-'),
				txRate: E('div', { 'class': 'td mtk-num mtk-rate' }, '-'),
				total: E('div', { 'class': 'td mtk-num' }, '-')
			};
			refs.ifRows[inf.name] = ifRef;
			ifRows.push(E('div', { 'class': 'tr' }, [
				E('div', { 'class': 'td' }, portCell),
				E('div', { 'class': 'td mtk-mono' }, inf.name),
				E('div', { 'class': 'td' }, [ ifRef.linkBadge ]),
				ifRef.rxRate,
				ifRef.txRate,
				ifRef.total
			]));
		}
		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('GMAC Physical Port Throughput')),
			E('div', { 'class': 'mtk-table-scroll' }, [
				E('div', { 'class': 'table mtk-table mtk-table-fixed' }, ifRows)
			])
		]));

		/* Subsystems + RSS Distribution */
		var sub = data.subsystems || {};
		var subNodes = [];
		if (caps.has_pppq) {
			refs.subPppqBadge = makeBadge('-', 'muted');
			subNodes.push(E('div', { 'class': 'mtk-sub-row' }, [
				E('span', {}, _('PPPQ Queue Shaping')),
				refs.subPppqBadge
			]));
		}
		if (caps.has_hw_lro) {
			refs.subHwlroBadge = makeBadge('-', 'muted');
			subNodes.push(E('div', { 'class': 'mtk-sub-row' }, [
				E('span', {}, 'HW-LRO'),
				refs.subHwlroBadge
			]));
		}
		if (caps.has_xlat464) {
			refs.subXlatBadge = makeBadge('-', 'muted');
			subNodes.push(E('div', { 'class': 'mtk-sub-row' }, [
				E('span', {}, _('464XLAT Offload')),
				refs.subXlatBadge
			]));
		}
		if (sub.tx_full_cnt !== null && sub.tx_full_cnt !== undefined) {
			refs.subTxFullBadge = makeBadge('0', 'ok');
			subNodes.push(E('div', { 'class': 'mtk-sub-row' }, [
				E('span', {}, _('TX Ring Full Count')),
				refs.subTxFullBadge
			]));
		}

		var rss = Array.isArray(data.rss) ? data.rss : [];
		var rssNodes = [];
		for (var c = 0; c < rss.length; c++) {
			var rBar = createProgress(false);
			var rRate = E('span', { 'class': 'mtk-num mtk-mono' }, '-');
			refs.rssRows.push({ bar: rBar, rate: rRate });
			rssNodes.push(E('div', { 'class': 'mtk-rss-row' }, [
				E('span', { 'class': 'mtk-mono' }, 'CPU' + c),
				rBar.track,
				rRate
			]));
		}

		sections.push(E('div', { 'class': 'mtk-two-col' }, [
			E('div', { 'class': 'mtk-card' }, [
				E('div', { 'class': 'mtk-card-title' }, _('Hardware Subsystems')),
				E('div', {}, subNodes)
			]),
			E('div', { 'class': 'mtk-card' }, [
				E('div', { 'class': 'mtk-card-title' }, _('RSS Interrupt Distribution')),
				E('div', {}, rssNodes)
			])
		]));

		/* TOPS / NPU */
		if (data.npu) {
			refs.npuPd = E('span', { 'class': 'mtk-kv-val mtk-mono' }, '-');
			refs.npuTunnels = E('span', { 'class': 'mtk-kv-val mtk-mono' }, '0');
			refs.npuCoresWrap = E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:6px;align-items:center;' });
			sections.push(E('div', { 'class': 'mtk-card' }, [
				E('div', { 'class': 'mtk-card-title' }, _('TOPS NPU Tunnel Offload')),
				E('div', { 'class': 'mtk-kv-grid', 'style': 'margin-bottom:10px;' }, [
					E('div', { 'class': 'mtk-kv-item' }, [
						E('span', { 'class': 'mtk-kv-label' }, _('Power Domains')),
						refs.npuPd
					]),
					E('div', { 'class': 'mtk-kv-item' }, [
						E('span', { 'class': 'mtk-kv-label' }, _('Active Tunnels')),
						refs.npuTunnels
					])
				]),
				refs.npuCoresWrap
			]));
		}

		this.refs = refs;
		this.layoutKey = getLayoutKey(data);
		return E('div', { 'class': 'mtk-stats-wrap' }, sections);
	},

	updateInPlace: function(data) {
		var refs = this.refs;
		if (!refs)
			return;

		var prev = this.prevSnapshot;
		var dtMs = (prev && data.uptime_ms > prev.uptime_ms) ? (data.uptime_ms - prev.uptime_ms) : 0;

		var off = data.offload || {};
		if (off.hw_enabled) {
			setBadge(refs.engFlowBadge, _('PPE Hardware Offload'), 'ok');
		} else if (off.sw_enabled) {
			setBadge(refs.engFlowBadge, _('Software Offload Only'), 'warn');
		} else {
			setBadge(refs.engFlowBadge, _('Disabled'), 'muted');
		}
		setBadge(refs.engL2Badge, off.l2_bridge ? _('Enabled') : _('Disabled'), off.l2_bridge ? 'ok' : 'muted');
		setBadge(
			refs.engWedBadge,
			off.wed_count > 0 ? (_('Active') + ' (' + off.wed_count + ')') : _('Not Attached'),
			off.wed_count > 0 ? 'ok' : 'muted'
		);

		var ppeItems = (data.ppe && Array.isArray(data.ppe.items)) ? data.ppe.items : [];
		var totalBound = 0;
		var totalCap = 0;
		for (var i = 0; i < ppeItems.length; i++) {
			var item = ppeItems[i];
			var b = Number(item.bound) || 0;
			var cap = Number(item.capacity) || 0;
			totalBound += b;
			totalCap += cap;

			var r = refs.ppeRows[item.index];
			if (r) {
				r.bound.textContent = String(b);
				r.capacity.textContent = String(cap);
				r.util.textContent = formatPct(b, cap);
				r.ipv4.textContent = String(item.ipv4);
				r.ipv6.textContent = String(item.ipv6);
				r.tcp.textContent = String(item.tcp || 0);
				r.udp.textContent = String(item.udp || 0);
				r.wdma.textContent = String(item.wdma);
			}
		}

		var prevWedMap = {};
		if (prev && Array.isArray(prev.wed)) {
			for (var pk = 0; pk < prev.wed.length; pk++)
				prevWedMap[prev.wed[pk].name] = prev.wed[pk];
		}

		var wedItems = Array.isArray(data.wed) ? data.wed : [];
		for (var wi = 0; wi < wedItems.length; wi++) {
			var w = wedItems[wi];
			var wRef = refs.wedRows[w.name];
			if (!wRef)
				continue;
			var pw = prevWedMap[w.name];
			var txMib = Number(w.tx_mib) || 0;
			var rxMib = Number(w.rx_mib) || 0;
			wRef.version.textContent = w.version || '-';
			wRef.txRate.textContent = (pw && dtMs > 0) ? formatPps(txMib - (Number(pw.tx_mib) || 0), dtMs) : '-';
			wRef.rxRate.textContent = (pw && dtMs > 0) ? formatPps(rxMib - (Number(pw.rx_mib) || 0), dtMs) : '-';
			wRef.total.textContent = formatPackets(txMib) + ' / ' + formatPackets(rxMib);
			wRef.total.title = 'TX: ' + txMib + ' / RX: ' + rxMib;
			wRef.amsdu.textContent = w.amsdu || '-';
		}

		var ctCount = (data.conntrack && data.conntrack.count) || 0;
		var ctMax = (data.conntrack && data.conntrack.max) || 0;
		var ctPct = ctMax > 0 ? (ctCount * 100) / ctMax : 0;
		var ppePct = totalCap > 0 ? (totalBound * 100) / totalCap : 0;
		var offloadRatio = ctCount > 0 ? Math.min(100, (totalBound * 100) / (ctCount * 2)) : 0;

		refs.ctCount.textContent = String(ctCount);
		refs.ctMax.textContent = '/ ' + ctMax;
		setProgress(refs.ctBar, ctPct);

		refs.boundCount.textContent = String(totalBound);
		refs.capTotal.textContent = '/ ' + totalCap;
		setProgress(refs.ppeBar, ppePct);

		refs.offloadRatio.textContent = offloadRatio.toFixed(1) + '%';
		setProgress(refs.offloadBar, offloadRatio);

		var prevIfMap = {};
		if (prev && Array.isArray(prev.interfaces)) {
			for (var k = 0; k < prev.interfaces.length; k++)
				prevIfMap[prev.interfaces[k].name] = prev.interfaces[k];
		}

		var ifaces = Array.isArray(data.interfaces) ? data.interfaces : [];
		for (var m = 0; m < ifaces.length; m++) {
			var inf = ifaces[m];
			var ifRef = refs.ifRows[inf.name];
			if (!ifRef)
				continue;
			var pinf = prevIfMap[inf.name];
			updateLinkBadge(ifRef.linkBadge, inf);
			ifRef.rxRate.textContent = (pinf && dtMs > 0) ? formatRate(inf.rx_bytes - pinf.rx_bytes, dtMs) : '-';
			ifRef.txRate.textContent = (pinf && dtMs > 0) ? formatRate(inf.tx_bytes - pinf.tx_bytes, dtMs) : '-';
			ifRef.total.textContent = formatBytes(inf.rx_bytes) + ' / ' + formatBytes(inf.tx_bytes);
		}

		var sub = data.subsystems || {};
		if (refs.subPppqBadge) {
			var pq = sub.pppq;
			if (pq && typeof pq === 'object') {
				if (pq.state === 'active')
					setBadge(refs.subPppqBadge, _('Enabled') + ' (' + pq.active + ')', 'ok');
				else if (pq.state === 'ready')
					setBadge(refs.subPppqBadge, _('Ready') + ' (' + pq.configured + ' ' + _('queues') + ')', 'info');
				else
					setBadge(refs.subPppqBadge, _('Disabled'), 'muted');
			} else {
				setBadge(refs.subPppqBadge, pq === 'enabled' ? _('Enabled') : _('Disabled'), pq === 'enabled' ? 'ok' : 'muted');
			}
		}
		if (refs.subHwlroBadge)
			setBadge(refs.subHwlroBadge, sub.hw_lro === 'available' ? _('Enabled') : _('Disabled'), sub.hw_lro === 'available' ? 'ok' : 'muted');
		if (refs.subXlatBadge)
			setBadge(refs.subXlatBadge, sub.xlat464 === 'enabled' ? _('Enabled') : _('Disabled'), sub.xlat464 === 'enabled' ? 'ok' : 'muted');
		if (refs.subTxFullBadge && sub.tx_full_cnt !== null && sub.tx_full_cnt !== undefined)
			setBadge(refs.subTxFullBadge, String(sub.tx_full_cnt), sub.tx_full_cnt > 0 ? 'warn' : 'ok');

		var rss = Array.isArray(data.rss) ? data.rss : [];
		var prevRss = (prev && Array.isArray(prev.rss)) ? prev.rss : null;
		var rssRates = [];
		var totalRssRate = 0;
		for (var c = 0; c < rss.length; c++) {
			var rv = -1;
			if (prevRss && prevRss.length === rss.length && dtMs > 0) {
				var dIrq = rss[c] - prevRss[c];
				if (dIrq >= 0) {
					rv = Math.round((dIrq * 1000) / dtMs);
					totalRssRate += rv;
				}
			}
			rssRates.push(rv);
		}
		for (var c2 = 0; c2 < rss.length && c2 < refs.rssRows.length; c2++) {
			var rateVal = rssRates[c2];
			var sharePct = (rateVal >= 0 && totalRssRate > 0) ? (rateVal * 100) / totalRssRate : 0;
			setProgress(refs.rssRows[c2].bar, sharePct);
			refs.rssRows[c2].rate.textContent = rateVal >= 0 ? (rateVal + ' irq/s') : '-';
		}

		if (data.npu && refs.npuPd) {
			var pd = data.npu.power_domains || {};
			refs.npuPd.textContent = 'tops0: ' + (pd.tops0 || '-') + ' / tops1: ' + (pd.tops1 || '-');
			refs.npuTunnels.textContent = String(data.npu.tunnels || 0);
			var cores = Array.isArray(data.npu.cores) ? data.npu.cores : [];
			var nodes = [E('span', { 'class': 'mtk-kv-label', 'style': 'margin-right:4px;' }, _('Core Utilization') + ':')];
			if (cores.length > 0) {
				for (var n = 0; n < cores.length; n++)
					nodes.push(makeBadge(cores[n].name + ' ' + cores[n].pct + '%', cores[n].pct > 70 ? 'warn' : 'info'));
			} else {
				nodes.push(E('span', {}, '-'));
			}
			dom.content(refs.npuCoresWrap, nodes);
		}
	},

	render: function(results) {
		this.caps = results[0] || {};
		var initialData = results[1] || {};
		var container = E('div', { 'id': 'mtk-stats-overview' });

		dom.content(container, this.buildSkeleton(this.caps, initialData));
		this.updateInPlace(initialData);
		this.prevSnapshot = initialData;

		poll.add(L.bind(function() {
			if (document.visibilityState === 'hidden')
				return Promise.resolve();
			return callGetOverview().then(L.bind(function(nextData) {
				if (!nextData)
					return;
				if (getLayoutKey(nextData) !== this.layoutKey)
					dom.content(container, this.buildSkeleton(this.caps, nextData));
				this.updateInPlace(nextData);
				this.prevSnapshot = nextData;
			}, this));
		}, this), 3);

		return E('div', { 'class': 'cbi-map mtk-stats-wrap' }, [
			E('div', { 'class': 'mtk-header' }, [
				E('h2', {}, _('MTK Hardware Status')),
				E('div', { 'class': 'mtk-header-meta' }, [
					E('span', { 'class': 'mtk-badge mtk-badge-ok' }, [
						E('span', { 'class': 'mtk-dot' }),
						_('Auto Refresh 3s')
					])
				])
			]),
			container
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
