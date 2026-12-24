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
		'Total Cnt': _('Total abnormal hardware reset count; should remain 0 during stable operation.')
	};
	return map[eventName] || '-';
}

return view.extend({
	load: function() {
		ensureStylesheet();
		return callGetDiagnostics();
	},

	buildDiagnosticsNodes: function(data) {
		var sections = [];
		var wedList = (data && Array.isArray(data.wed)) ? data.wed : [];
		var errors = (data && Array.isArray(data.errors)) ? data.errors : [];
		var resets = (data && Array.isArray(data.reset_events)) ? data.reset_events : [];

		/* WED Queues */
		if (wedList.length > 0) {
			var wedRows = [
				E('div', { 'class': 'tr table-titles' }, [
					E('div', { 'class': 'th' }, _('Instance')),
					E('div', { 'class': 'th' }, _('Version')),
					E('div', { 'class': 'th mtk-num' }, _('TX Offloaded Packets')),
					E('div', { 'class': 'th mtk-num' }, _('TX Queue Depth')),
					E('div', { 'class': 'th mtk-num' }, _('RX Queue Depth')),
					E('div', { 'class': 'th' }, 'AMSDU')
				])
			];
			for (var i = 0; i < wedList.length; i++) {
				var w = wedList[i];
				wedRows.push(E('div', { 'class': 'tr' }, [
					E('div', { 'class': 'td' }, makeBadge(w.name, 'info')),
					E('div', { 'class': 'td mtk-mono' }, w.version),
					E('div', { 'class': 'td mtk-num mtk-rate' }, String(w.tx_mib)),
					E('div', { 'class': 'td mtk-num' }, w.tx_qcnt + ' / ' + w.tx_cnt),
					E('div', { 'class': 'td mtk-num' }, w.rx_qcnt + ' / ' + w.rx_cnt),
					E('div', { 'class': 'td' }, w.amsdu || '-')
				]));
			}
			sections.push(E('div', { 'class': 'mtk-card' }, [
				E('div', { 'class': 'mtk-card-title' }, _('WED Wireless Offload Queues')),
				E('div', { 'class': 'table mtk-table' }, wedRows)
			]));
		}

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

	render: function(initialData) {
		var container = E('div', { 'id': 'mtk-stats-diagnostics' });
		dom.content(container, this.buildDiagnosticsNodes(initialData));

		var refreshBtn = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'click': L.bind(function(ev) {
				var btn = ev.currentTarget;
				btn.disabled = true;
				callGetDiagnostics().then(L.bind(function(nextData) {
					dom.content(container, this.buildDiagnosticsNodes(nextData));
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
