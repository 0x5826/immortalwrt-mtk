'use strict';
'require view';
'require form';
'require rpc';
'require uci';

var callGetSettings = rpc.declare({
	object: 'luci.mtk_stats',
	method: 'get_settings',
	expect: {}
});

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('mtk_stats'),
			callGetSettings()
		]);
	},

	render: function(data) {
		var rt = data[1] || {};
		var m, s, o;

		m = new form.Map('mtk_stats', _('MTK Hardware Settings'),
			_('Configure runtime MediaTek hardware offload parameters. Changes are applied immediately and persisted across reboots.'));

		s = m.section(form.NamedSection, 'ppe', 'settings', _('PPE Offload Tuning'));
		s.addremove = false;
		s.anonymous = false;

		o = s.option(form.DummyValue, '_live_bind_rate', _('Current Active Threshold'));
		o.cfgvalue = function() {
			if (!rt.ppe_bind_rate_supported)
				return _('Not supported by current kernel');
			if (rt.ppe_bind_rate_live != null)
				return String(rt.ppe_bind_rate_live) + ' pps';
			return _('Unknown');
		};

		o = s.option(form.Value, 'bind_rate', _('PPE Bind Rate Threshold'),
			_('Minimum packet rate per flow required to enter PPE hardware offload (1 to 1000 pps). Lowering to 10-15 helps dual-core MT7981 offload medium-rate concurrent flows sooner; quad-core MT7986/MT7988 can keep 15-30.'));
		o.datatype = 'range(1, 1000)';
		o.placeholder = '30';
		o.default = '30';
		o.rmempty = false;
		if (!rt.ppe_bind_rate_supported)
			o.readonly = true;

		return m.render();
	}
});
