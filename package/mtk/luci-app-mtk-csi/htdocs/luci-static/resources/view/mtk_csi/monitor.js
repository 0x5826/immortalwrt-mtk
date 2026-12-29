'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

var callGetStatus = rpc.declare({
	object: 'luci.mtk_csi',
	method: 'get_status',
	expect: {}
});

var callToggle = rpc.declare({
	object: 'luci.mtk_csi',
	method: 'toggle',
	params: ['enable'],
	expect: {}
});

var callCalibrate = rpc.declare({
	object: 'luci.mtk_csi',
	method: 'calibrate',
	expect: {}
});

function stateLabel(code) {
	switch (code) {
		case 1: return _('Slight Activity');
		case 2: return _('Moving');
		case 3: return _('Rapid Activity');
		default: return _('No Activity');
	}
}

function stateColor(code) {
	switch (code) {
		case 1: return '#2563eb';
		case 2: return '#d97706';
		case 3: return '#dc2626';
		default: return '#16a34a';
	}
}

function fmtTime(ts) {
	if (!ts) return '-';
	var d = new Date(ts * 1000);
	var p = function(n) { return (n < 10 ? '0' : '') + n; };
	return p(d.getHours()) + ':' + p(d.getMinutes()) + ':' + p(d.getSeconds());
}

function buildTrendSvg(history, d, widthPx) {
	var W = Math.max(Math.round(widthPx || 0), 480);
	var H = 170, padL = 38, padR = 12, padT = 14, padB = 22;
	var plotW = W - padL - padR;
	var plotH = H - padT - padB;
	var thPres = (d && d.motion_th) ? Number(d.motion_th) : 6.0;
	var thWalk = (d && d.active_th) ? Number(d.active_th) : 16.0;
	var thSurge = (d && d.surge_th) ? Number(d.surge_th) : 34.0;

	var maxZ = Math.max(thSurge * 1.15, 24);
	if (history && history.length) {
		for (var i = 0; i < history.length; i++) {
			if (history[i].z > maxZ) maxZ = history[i].z * 1.1;
		}
	}

	var yOf = function(v) {
		var c = Math.max(0, Math.min(maxZ, v));
		return padT + plotH - (c / maxZ) * plotH;
	};

	var svgNS = 'http://www.w3.org/2000/svg';
	var el = function(tag, attrs, text) {
		var n = document.createElementNS(svgNS, tag);
		if (attrs) {
			Object.keys(attrs).forEach(function(k) { n.setAttribute(k, String(attrs[k])); });
		}
		if (text != null) n.textContent = text;
		return n;
	};

	var svg = el('svg', {
		viewBox: '0 0 ' + W + ' ' + H,
		style: 'width:100%;height:170px;display:block;background:#fafafa;border:1px solid #e5e7eb;border-radius:4px;'
	});

	var refs = [
		{ v: thPres, col: '#93c5fd', lbl: thPres.toFixed(1) },
		{ v: thWalk, col: '#fcd34d', lbl: thWalk.toFixed(1) },
		{ v: thSurge, col: '#fca5a5', lbl: thSurge.toFixed(1) }
	];
	refs.forEach(function(r) {
		var y = yOf(r.v);
		svg.appendChild(el('line', {
			x1: padL, y1: y.toFixed(1), x2: W - padR, y2: y.toFixed(1),
			stroke: r.col, 'stroke-width': 1, 'stroke-dasharray': '4,3'
		}));
		svg.appendChild(el('text', {
			x: padL - 5, y: (y + 3).toFixed(1), 'text-anchor': 'end',
			'font-size': 10, fill: '#6b7280'
		}, r.lbl));
	});

	svg.appendChild(el('line', {
		x1: padL, y1: padT + plotH, x2: W - padR, y2: padT + plotH,
		stroke: '#d1d5db', 'stroke-width': 1
	}));

	if (history && history.length > 1) {
		var pts = [];
		var step = plotW / Math.max(history.length - 1, 1);
		for (var j = 0; j < history.length; j++) {
			var x = padL + j * step;
			var y = yOf(history[j].z || 0);
			pts.push(x.toFixed(1) + ',' + y.toFixed(1));
		}
		svg.appendChild(el('polyline', {
			fill: 'none',
			stroke: '#2563eb',
			'stroke-width': 2,
			points: pts.join(' ')
		}));
		var last = history[history.length - 1];
		var lx = padL + (history.length - 1) * step;
		var ly = yOf(last.z || 0);
		svg.appendChild(el('circle', {
			cx: lx.toFixed(1), cy: ly.toFixed(1), r: 3.5,
			fill: stateColor(last.state)
		}));
	} else {
		svg.appendChild(el('text', {
			x: W / 2, y: H / 2, 'text-anchor': 'middle',
			'font-size': 12, fill: '#9ca3af'
		}, _('Waiting for CSI samples')));
	}

	return svg;
}

return view.extend({
	load: function() {
		return callGetStatus();
	},

	render: function(initial) {
		var self = this;

		var badgeEl = E('span', {
			style: 'display:inline-block;padding:3px 10px;border-radius:12px;font-weight:600;color:#fff;background:#6b7280;'
		}, '-');

		var btnToggle = E('button', {
			'class': 'cbi-button cbi-button-apply',
			click: ui.createHandlerFn(this, function() {
				var target = !self._enabled;
				return callToggle(target).then(function(res) {
					if (!res || !res.ok) {
						ui.addNotification(null, E('p', _('Failed to switch sensing state. Check wireless AP interface.')), 'error');
					}
					return callGetStatus().then(function(st) { self.updateView(st); });
				});
			})
		}, _('Enable Sensing'));

		var btnCal = E('button', {
			'class': 'cbi-button cbi-button-action',
			style: 'margin-left:8px;',
			click: ui.createHandlerFn(this, function() {
				return callCalibrate().then(function(res) {
					if (!res || !res.ok) {
						ui.addNotification(null, E('p', _('Sensing daemon is not running.')), 'warning');
					} else {
						ui.addNotification(null, E('p', _('Baseline calibration started. Keep room still for 8 seconds.')), 'info');
					}
					return callGetStatus().then(function(st) { self.updateView(st); });
				});
			})
		}, _('Calibrate Baseline'));

		var stateValEl = E('div', { style: 'font-size:22px;font-weight:700;margin-top:4px;' }, '-');
		var zValEl = E('div', { style: 'font-size:22px;font-weight:700;margin-top:4px;' }, '-');
		var sigValEl = E('div', { style: 'font-size:18px;font-weight:600;margin-top:6px;' }, '-');
		var phyValEl = E('div', { style: 'font-size:18px;font-weight:600;margin-top:6px;' }, '-');
		var subInfoEl = E('div', { style: 'margin-top:8px;color:#6b7280;font-size:12px;' }, '');
		var warnBox = E('div', { style: 'display:none;margin-bottom:12px;padding:10px 12px;border-left:4px solid #dc2626;background:#fef2f2;color:#991b1b;' }, '');
		var chartWrap = E('div', { style: 'margin-top:8px;' });
		var eventsBody = E('tbody');

		var cardStyle = 'flex:1;min-width:160px;padding:12px 14px;border:1px solid #e5e7eb;border-radius:6px;background:#fff;';
		var cards = E('div', { style: 'display:flex;flex-wrap:wrap;gap:12px;margin:12px 0;' }, [
			E('div', { style: cardStyle }, [
				E('div', { style: 'color:#6b7280;font-size:12px;' }, _('Current Activity')),
				stateValEl
			]),
			E('div', { style: cardStyle }, [
				E('div', { style: 'color:#6b7280;font-size:12px;' }, _('Activity Level')),
				zValEl
			]),
			E('div', { style: cardStyle }, [
				E('div', { style: 'color:#6b7280;font-size:12px;' }, _('Signal and Rate')),
				sigValEl
			]),
			E('div', { style: cardStyle }, [
				E('div', { style: 'color:#6b7280;font-size:12px;' }, _('Bandwidth and Antennas')),
				phyValEl
			])
		]);

		this._refs = {
			badgeEl: badgeEl,
			btnToggle: btnToggle,
			btnCal: btnCal,
			stateValEl: stateValEl,
			zValEl: zValEl,
			sigValEl: sigValEl,
			phyValEl: phyValEl,
			subInfoEl: subInfoEl,
			warnBox: warnBox,
			chartWrap: chartWrap,
			eventsBody: eventsBody
		};

		this._liveHistory = (initial && initial.data && initial.data.history) ? initial.data.history.slice(-120) : [];
		this._sseActive = false;
		this.updateView(initial);
		window.requestAnimationFrame(function() {
			if (self._lastState) self.updateView(self._lastState);
		});

		var es = null;
		function startSse() {
			if (es || !window.EventSource || window.location.protocol !== 'http:') return;
			try {
				es = new window.EventSource('http://' + window.location.hostname + ':18091/stream');
				es.onopen = function() { self._sseActive = true; };
				es.onmessage = function(ev) {
					if (!document.body.contains(chartWrap)) {
						es.close();
						es = null;
						return;
					}
					try {
						var d = JSON.parse(ev.data);
						self._liveHistory.push({ ts: d.ts, score: d.score, z: d.z_score, state: d.state });
						if (self._liveHistory.length > 120)
							self._liveHistory.shift();
						d.history = self._liveHistory;
						self.updateView({
							driver_supported: true,
							enabled: true,
							cfg_iface: d.iface,
							service: { status: 'managed' },
							data: d
						});
					} catch (e) {}
				};
				es.onerror = function() {
					self._sseActive = false;
					if (es) { es.close(); es = null; }
				};
			} catch (e) {
				self._sseActive = false;
			}
		}

		if (initial && initial.service && initial.service.status !== 'stopped')
			startSse();

		var inFlight = false;
		var timerId = window.setInterval(function() {
			if (document.hidden || inFlight) return;
			if (!document.body.contains(chartWrap)) {
				window.clearInterval(timerId);
				if (es) { es.close(); es = null; }
				return;
			}
			if (self._sseActive) return;
			inFlight = true;
			callGetStatus().then(function(st) {
				if (st && st.data && st.data.history)
					self._liveHistory = st.data.history.slice(-120);
				self.updateView(st);
				if (st && st.service && st.service.status !== 'stopped' && !es)
					startSse();
			}).catch(function() {}).finally(function() {
				inFlight = false;
			});
		}, 1000);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Wi-Fi Sensing')),
			warnBox,
			E('div', { 'class': 'cbi-section', style: 'padding:12px 14px;display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;' }, [
				E('div', { style: 'display:flex;align-items:center;gap:10px;' }, [
					E('strong', {}, _('Service Status')),
					badgeEl
				]),
				E('div', {}, [btnToggle, btnCal])
			]),
			cards,
			E('div', { 'class': 'cbi-section', style: 'padding:12px 14px;' }, [
				E('h3', { style: 'margin-top:0;' }, _('Activity Curve')),
				chartWrap,
				subInfoEl
			]),
			E('div', { 'class': 'cbi-section', style: 'padding:12px 14px;' }, [
				E('h3', { style: 'margin-top:0;' }, _('Recent Events')),
				E('table', { 'class': 'table' }, [
					E('thead', {}, E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Time')),
						E('th', { 'class': 'th' }, _('Previous State')),
						E('th', { 'class': 'th' }, _('New State')),
						E('th', { 'class': 'th' }, _('Activity Level'))
					])),
					eventsBody
				])
			])
		]);
	},

	updateView: function(st) {
		if (!st || !this._refs) return;
		this._lastState = st;
		var r = this._refs;
		var svc = st.service || {};
		var d = st.data;
		this._enabled = !!st.enabled;

		if (!st.driver_supported) {
			r.warnBox.style.display = 'block';
			r.warnBox.textContent = _('Current mt7915 wireless driver does not expose CSI debugfs interface.');
		} else {
			r.warnBox.style.display = 'none';
		}

		if (svc.status === 'managed') {
			r.badgeEl.textContent = _('Running');
			r.badgeEl.style.background = '#16a34a';
		} else if (svc.status === 'unmanaged') {
			r.badgeEl.textContent = _('Unmanaged');
			r.badgeEl.style.background = '#d97706';
		} else {
			r.badgeEl.textContent = _('Stopped');
			r.badgeEl.style.background = '#6b7280';
		}

		r.btnToggle.textContent = this._enabled ? _('Disable Sensing') : _('Enable Sensing');
		r.btnToggle.className = this._enabled ? 'cbi-button cbi-button-reset' : 'cbi-button cbi-button-apply';
		r.btnCal.disabled = (svc.status === 'stopped');

		if (d) {
			if (d.calibrating) {
				r.stateValEl.textContent = _('Calibrating') + ' ' + (d.cal_progress || 0) + '%';
				r.stateValEl.style.color = '#2563eb';
			} else {
				r.stateValEl.textContent = stateLabel(d.state);
				r.stateValEl.style.color = stateColor(d.state);
			}
			r.zValEl.textContent = (d.z_score != null ? Number(d.z_score).toFixed(2) : '0.00');
			r.sigValEl.textContent = (d.rssi || 0) + ' dBm / ' + Number(d.sample_rate_hz || 0).toFixed(1) + ' Hz';
			r.phyValEl.textContent = (d.bw_mhz || 0) + ' MHz / ' + (d.subcarriers || 0) + ' SC / ' + (d.rx_chains || 0) + ' RX';
			r.subInfoEl.textContent =
				_('Interface') + ': ' + (d.iface || '-') +
				' | ' + _('Target MAC') + ': ' + (d.target_mac || _('All Associated')) +
				' | ' + _('Baseline') + ': ' + Number(d.base_mean || 0).toFixed(2) +
				' (' + (d.calibrated ? _('Calibrated') : _('Default')) + ')' +
				' | ' + _('Frames') + ': ' + (d.total_frames || 0);

			r.chartWrap.innerHTML = '';
			r.chartWrap.appendChild(buildTrendSvg(d.history || [], d, r.chartWrap.clientWidth));

			r.eventsBody.innerHTML = '';
			var evs = d.events || [];
			if (!evs.length) {
				r.eventsBody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: 4, style: 'color:#9ca3af;' }, _('No state transitions recorded'))
				]));
			} else {
				evs.forEach(function(ev) {
					r.eventsBody.appendChild(E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td' }, fmtTime(ev.ts)),
						E('td', { 'class': 'td' }, stateLabel(ev.from)),
						E('td', { 'class': 'td', style: 'font-weight:600;color:' + stateColor(ev.to) + ';' }, stateLabel(ev.to)),
						E('td', { 'class': 'td' }, Number(ev.z || 0).toFixed(2))
					]));
				});
			}
		} else {
			r.stateValEl.textContent = _('Stopped');
			r.stateValEl.style.color = '#6b7280';
			r.zValEl.textContent = '-';
			r.sigValEl.textContent = '-';
			r.phyValEl.textContent = '-';
			r.subInfoEl.textContent = _('Configured Interface') + ': ' + (st.cfg_iface || '-');
			r.chartWrap.innerHTML = '';
			r.chartWrap.appendChild(buildTrendSvg([], null, r.chartWrap.clientWidth));
			r.eventsBody.innerHTML = '';
			r.eventsBody.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', colspan: 4, style: 'color:#9ca3af;' }, _('No state transitions recorded'))
			]));
		}
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
