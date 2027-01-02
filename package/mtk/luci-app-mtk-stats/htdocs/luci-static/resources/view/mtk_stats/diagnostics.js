'use strict';
'require view';
'require rpc';
'require dom';

var callGetDiagnostics = rpc.declare({
	object: 'luci.mtk_stats',
	method: 'get_diagnostics'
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

function makeBadge(text, variant) {
	var cls = 'mtk-badge';
	if (variant)
		cls += ' mtk-badge-' + variant;
	return E('span', { 'class': cls }, text);
}

function getResetEventDesc(eventName) {
	var map = {
		'FQ Empty': _('QDMA free queue exhausted; indicates severe TX congestion or buffer pool starvation.'),
		'TSO Fail': _('Hardware TCP segmentation offload failure; may indicate TX descriptor or queue anomaly.'),
		'TSO Illegal': _('Illegal TSO descriptor or malformed segmentation parameters detected.'),
		'TSO Align': _('Packet memory alignment mismatch during hardware TSO processing.'),
		'RFIFO OV': _('Frame Engine receive FIFO overflow; indicates hardware-level RX packet drops.'),
		'RFIFO UF': _('Frame Engine receive FIFO underflow; indicates abnormal DMA read timing.'),
		'Force': _('Forced Frame Engine reset triggered manually or by watchdog recovery.'),
		'Warm Cnt': _('Warm resets triggered at runtime for datapath stall recovery; should remain 0.'),
		'Cold Cnt': _('Cold initializations or full resets; 1 is normal after system boot.'),
		'Total Cnt': _('Total abnormal hardware reset count; should remain 0 during stable operation.'),
		'WED TX Backlog': _('WED wireless TX hardware ring backlog; should remain 0, non-zero indicates airtime congestion or SER stall.'),
		'WED RX Backlog': _('WED wireless RX hardware ring backlog; should remain 0, non-zero indicates RX ring congestion or SER stall.')
	};
	return map[eventName] || '-';
}

function formatErrorRate(errors, packets) {
	if (!errors || errors <= 0)
		return '0%';
	if (!packets || packets <= 0)
		return '-';
	var pct = (errors * 100) / packets;
	if (pct < 0.001)
		return '<0.001%';
	if (pct < 0.1)
		return pct.toFixed(3) + '%';
	return pct.toFixed(2) + '%';
}

function buildErrorCountCell(total, delta, detailTitle) {
	var children = [ document.createTextNode(String(total)) ];
	if (delta > 0) {
		children.push(E('span', { 'class': 'mtk-delta-warn' }, '(+' + delta + ')'));
	}
	var attrs = { 'class': 'td mtk-num' };
	if (detailTitle)
		attrs.title = detailTitle;
	return E('div', attrs, children);
}

return view.extend({
	prevIfErrors: null,

	load: function() {
		ensureStylesheet();
		return callGetDiagnostics();
	},

	buildDiagnosticsNodes: function(data, prevMap) {
		var sections = [];
		var errors = (data && Array.isArray(data.errors)) ? data.errors : [];
		var ifErrors = (data && Array.isArray(data.interface_errors)) ? data.interface_errors : [];
		var resets = (data && Array.isArray(data.reset_events)) ? data.reset_events : [];

		/* Hardware Error Counters */
		var errBody;
		if (errors.length === 0) {
			errBody = E('div', { 'class': 'mtk-empty' }, [
				makeBadge(_('No hardware error counters detected.'), 'ok')
			]);
		} else {
			var errRows = [
				E('div', { 'class': 'tr table-titles' }, [
					E('div', { 'class': 'th' }, _('Module')),
					E('div', { 'class': 'th' }, _('Target')),
					E('div', { 'class': 'th' }, _('Metric')),
					E('div', { 'class': 'th mtk-num' }, _('Count'))
				])
			];
			for (var j = 0; j < errors.length; j++) {
				var e = errors[j];
				errRows.push(E('div', { 'class': 'tr' }, [
					E('div', { 'class': 'td' }, makeBadge(e.module, 'warn')),
					E('div', { 'class': 'td mtk-mono' }, e.target),
					E('div', { 'class': 'td mtk-mono' }, e.metric),
					E('div', { 'class': 'td mtk-num mtk-rate' }, String(e.value))
				]));
			}
			errBody = E('div', { 'class': 'table mtk-table' }, errRows);
		}
		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('Hardware Error Counters')),
			errBody
		]));

		/* Interface Cumulative Error Statistics */
		var ifBody;
		if (ifErrors.length === 0) {
			ifBody = E('div', { 'class': 'mtk-empty' }, _('No physical network interfaces found.'));
		} else {
			var ifRows = [
				E('div', { 'class': 'tr table-titles' }, [
					E('div', { 'class': 'th' }, _('Interface')),
					E('div', { 'class': 'th mtk-num' }, _('RX Errors')),
					E('div', { 'class': 'th mtk-num' }, _('TX Errors')),
					E('div', { 'class': 'th mtk-num' }, _('Dropped')),
					E('div', { 'class': 'th mtk-num' }, _('Error Rate')),
					E('div', { 'class': 'th' }, _('Status'))
				])
			];
			for (var m = 0; m < ifErrors.length; m++) {
				var it = ifErrors[m];
				var prev = prevMap ? prevMap[it.name] : null;
				var rxErr = Number(it.rx_errors) || 0;
				var txErr = Number(it.tx_errors) || 0;
				var rxDrop = Number(it.rx_dropped) || 0;
				var txDrop = Number(it.tx_dropped) || 0;
				var rxFifo = Number(it.rx_fifo_errors) || 0;
				var txFifo = Number(it.tx_fifo_errors) || 0;
				var totalErr = rxErr + txErr;
				var totalPkts = (Number(it.rx_packets) || 0) + (Number(it.tx_packets) || 0);
				var dRx = prev ? Math.max(0, rxErr - (Number(prev.rx_errors) || 0)) : 0;
				var dTx = prev ? Math.max(0, txErr - (Number(prev.tx_errors) || 0)) : 0;
				var errPct = totalPkts > 0 ? ((totalErr * 100) / totalPkts) : 0;

				var statusBadge;
				if (dRx > 0 || dTx > 0 || rxFifo > 0 || txFifo > 0 || errPct >= 0.01) {
					statusBadge = makeBadge(_('Warning'), 'warn');
				} else if (totalErr > 0) {
					statusBadge = makeBadge(_('Occasional'), 'info');
				} else {
					statusBadge = makeBadge(_('Normal'), 'ok');
				}

				var nameCell = it.is_dsa
					? E('div', { 'class': 'td mtk-mono' }, [
						E('span', { 'class': 'mtk-dsa-indent' }, [
							E('span', { 'class': 'mtk-dsa-branch' }, '|-'),
							E('span', {}, it.name)
						])
					])
					: E('div', { 'class': 'td mtk-mono mtk-rate' }, it.name);

				var rxDetail = 'CRC: ' + (it.rx_crc_errors || 0) +
					', FIFO: ' + rxFifo +
					', Length: ' + (it.rx_length_errors || 0) +
					', Frame: ' + (it.rx_frame_errors || 0);
				var txDetail = 'Aborted: ' + (it.tx_aborted_errors || 0) +
					', FIFO: ' + txFifo +
					', Carrier: ' + (it.tx_carrier_errors || 0);

				ifRows.push(E('div', { 'class': 'tr' }, [
					nameCell,
					buildErrorCountCell(rxErr, dRx, rxDetail),
					buildErrorCountCell(txErr, dTx, txDetail),
					E('div', { 'class': 'td mtk-num' }, rxDrop + ' / ' + txDrop),
					E('div', { 'class': 'td mtk-num' }, formatErrorRate(totalErr, totalPkts)),
					E('div', { 'class': 'td' }, statusBadge)
				]));
			}
			ifBody = E('div', { 'class': 'mtk-table-scroll' }, [
				E('div', { 'class': 'table mtk-table' }, ifRows)
			]);
		}
		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('Interface Error Statistics')),
			ifBody
		]));

		/* Hardware Reset Events */
		var resetBody;
		if (resets.length === 0) {
			resetBody = E('div', { 'class': 'mtk-empty' }, _('No hardware reset records available.'));
		} else {
			var resetRows = [
				E('div', { 'class': 'tr table-titles' }, [
					E('div', { 'class': 'th', 'style': 'width:18%' }, _('Event')),
					E('div', { 'class': 'th mtk-num', 'style': 'width:12%' }, _('Count')),
					E('div', { 'class': 'th' }, _('Description'))
				])
			];
			for (var k = 0; k < resets.length; k++) {
				var evName = resets[k].event;
				var cnt = Number(resets[k].count) || 0;
				var countNode;
				if (evName === 'Cold Cnt') {
					countNode = makeBadge(String(cnt), (cnt > 1 ? 'warn' : 'info') + ' mtk-badge-num');
				} else {
					countNode = makeBadge(String(cnt), (cnt > 0 ? 'warn' : 'muted') + ' mtk-badge-num');
				}
				resetRows.push(E('div', { 'class': 'tr' }, [
					E('div', { 'class': 'td mtk-mono' }, evName),
					E('div', { 'class': 'td mtk-num' }, countNode),
					E('div', { 'class': 'td' }, getResetEventDesc(evName))
				]));
			}
			resetBody = E('div', { 'class': 'table mtk-table' }, resetRows);
		}
		sections.push(E('div', { 'class': 'mtk-card' }, [
			E('div', { 'class': 'mtk-card-title' }, _('Hardware Reset Events')),
			resetBody
		]));

		return E('div', { 'class': 'mtk-stats-wrap' }, sections);
	},

	snapshotIfErrors: function(data) {
		var map = {};
		var list = (data && Array.isArray(data.interface_errors)) ? data.interface_errors : [];
		for (var i = 0; i < list.length; i++) {
			map[list[i].name] = list[i];
		}
		return map;
	},

	render: function(initialData) {
		var container = E('div', { 'id': 'mtk-stats-diagnostics' });
		dom.content(container, this.buildDiagnosticsNodes(initialData, null));
		this.prevIfErrors = this.snapshotIfErrors(initialData);

		var refreshBtn = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'click': L.bind(function(ev) {
				var btn = ev.currentTarget;
				btn.disabled = true;
				callGetDiagnostics().then(L.bind(function(nextData) {
					dom.content(container, this.buildDiagnosticsNodes(nextData, this.prevIfErrors));
					this.prevIfErrors = this.snapshotIfErrors(nextData);
				}, this)).finally(function() {
					btn.disabled = false;
				});
			}, this)
		}, _('Refresh'));

		return E('div', { 'class': 'cbi-map mtk-stats-wrap' }, [
			E('div', { 'class': 'mtk-header' }, [
				E('h2', {}, _('Hardware Diagnostics')),
				E('div', { 'class': 'mtk-header-meta' }, [ refreshBtn ])
			]),
			container
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
