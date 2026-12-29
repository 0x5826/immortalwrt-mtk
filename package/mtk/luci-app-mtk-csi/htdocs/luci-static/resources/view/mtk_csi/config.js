'use strict';
'require view';
'require form';
'require rpc';
'require uci';

var callGetEnv = rpc.declare({
	object: 'luci.mtk_csi',
	method: 'get_env',
	expect: {}
});

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('mtk_csi'),
			callGetEnv()
		]);
	},

	render: function(results) {
		var env = results[1] || {};
		var ifaces = env.ifaces || [];
		var stations = env.stations || [];

		var m = new form.Map('mtk_csi', _('Wi-Fi Sensing Settings'));
		var s = m.section(form.NamedSection, 'main', 'csi', _('General Settings'));
		s.addremove = false;

		var o = s.option(form.Flag, 'enabled', _('Enable Sensing'));
		o.rmempty = false;

		o = s.option(form.ListValue, 'iface', _('Wireless Interface'));
		if (!ifaces.length) {
			o.value('', _('No active AP interface found'));
		} else {
			ifaces.forEach(function(ifc) {
				var desc = ifc.name + ' - ' + (ifc.band || '') + ' Ch.' + (ifc.channel || 0) + ' ' + (ifc.width || '');
				if (ifc.ssid) desc += ' [' + ifc.ssid + ']';
				o.value(ifc.name, desc);
			});
		}
		o.rmempty = false;

		o = s.option(form.Value, 'target_mac', _('Target Station MAC'),
			_('Bind a stationary Wi-Fi device for best accuracy. Leave empty to monitor all associated stations.'));
		o.datatype = 'macaddr';
		o.optional = true;
		o.value('', _('All Associated'));
		stations.forEach(function(st) {
			var label = st.mac;
			if (st.host) label += ' - ' + st.host;
			if (st.ip) label += ' - ' + st.ip;
			label += ' [' + st.iface + ', ' + st.signal + ' dBm]';
			o.value(st.mac, label);
		});

		o = s.option(form.Value, 'target_ip', _('Active Probe IP'),
			_('Optional IP address of the stationary target device for periodic ICMP keepalive probes.'));
		o.datatype = 'ip4addr';
		o.optional = true;
		stations.forEach(function(st) {
			if (st.ip) {
				var label = st.ip + (st.host ? (' - ' + st.host) : '') + ' [' + st.mac + ']';
				o.value(st.ip, label);
			}
		});

		o = s.option(form.Flag, 'probe_enabled', _('Enable Active Probe'),
			_('Send lightweight ICMP probes to maintain a steady CSI sampling rate when the target device is idle.'));
		o.default = '1';

		o = s.option(form.ListValue, 'sample_hz', _('Sampling Rate'));
		o.value('10', '10 Hz');
		o.value('20', '20 Hz');
		o.value('50', '50 Hz');
		o.default = '20';

		o = s.option(form.ListValue, 'sensitivity', _('Detection Sensitivity'));
		o.value('low', _('Low'));
		o.value('medium', _('Medium'));
		o.value('high', _('High'));
		o.default = 'medium';

		o = s.option(form.Value, 'motion_th', _('Slight Activity Threshold'),
			_('Leave empty to use auto-calibrated threshold.'));
		o.datatype = 'ufloat';
		o.optional = true;
		o.placeholder = _('Auto');

		o = s.option(form.Value, 'active_th', _('Moving Threshold'),
			_('Leave empty to use auto-calibrated threshold.'));
		o.datatype = 'ufloat';
		o.optional = true;
		o.placeholder = _('Auto');

		o = s.option(form.Value, 'surge_th', _('Rapid Activity Threshold'),
			_('Leave empty to use auto-calibrated threshold.'));
		o.datatype = 'ufloat';
		o.optional = true;
		o.placeholder = _('Auto');

		o = s.option(form.Value, 'webhook_url', _('Webhook URL'),
			_('Optional HTTP or HTTPS endpoint to receive JSON POST notifications on walking or sudden motion events.'));
		o.optional = true;

		o = s.option(form.Value, 'webhook_cooldown', _('Webhook Cooldown'),
			_('Minimum interval in seconds between consecutive webhook alerts.'));
		o.datatype = 'range(5,3600)';
		o.default = '30';

		return m.render();
	}
});
